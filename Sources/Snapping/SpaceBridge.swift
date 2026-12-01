import AppKit
import CoreGraphics
import Darwin

/// Identity of a macOS Space. The private API numbers Spaces within a
/// session; the raw value is only an identifier, never a persistence key.
struct SpaceID: Hashable, Comparable, CustomStringConvertible {
    let raw: UInt64

    static func < (lhs: SpaceID, rhs: SpaceID) -> Bool { lhs.raw < rhs.raw }

    var description: String { "#\(raw)" }
}

/// One Space as reported by the private bridge.
struct SpaceInfo: Equatable {
    let id: SpaceID
    /// Stable UUID of the Space, when the system reports one.
    let uuid: String?
    /// UUID of the display the Space belongs to.
    let displayUUID: String?
    let isCurrent: Bool
    let isFullScreen: Bool
}

/// Read-only access to Spaces and to the Space a window belongs to.
///
/// `isAvailable` is true only for the private bridge: it is what allows
/// filtering remembered windows to the target Space. The fallback identifies
/// the current Space from the visible window set and cannot see other Spaces.
protocol SpaceBridge {
    var isAvailable: Bool { get }
    func currentSpace() -> SpaceID?
    /// The Space that is visible on each display. With separate Spaces this is
    /// one ID per display: windows on any of them are on the visible desktop.
    func activeSpaces() -> Set<SpaceID>
    func spaces() -> [SpaceInfo]
    func space(for windowID: CGWindowID) -> SpaceID?
}

extension SpaceBridge {
    func activeSpaces() -> Set<SpaceID> {
        currentSpace().map { [$0] } ?? []
    }
}

/// Private CoreGraphics Space SPI, loaded with `dlsym` so a symbol that
/// disappears in a future macOS only disables the feature; the app does not
/// fail to launch or link.
final class PrivateSpaceBridge: SpaceBridge {
    private typealias MainConnectionFn = @convention(c) () -> Int32
    private typealias ActiveSpaceFn = @convention(c) (Int32) -> UInt64
    private typealias ManagedDisplaySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias SpacesForWindowsFn = @convention(c) (Int32, UInt32, CFArray) -> Unmanaged<CFArray>?

    /// CGSCopySpacesForWindows mask: every Space, not just the current one.
    private static let allSpacesMask: UInt32 = 0x7

    private let connection: Int32
    private let activeSpace: ActiveSpaceFn
    private let managedDisplaySpaces: ManagedDisplaySpacesFn
    private let spacesForWindows: SpacesForWindowsFn

    init?() {
        guard let handle = dlopen(
            "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",
            RTLD_LAZY
        ) else { return nil }
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            guard let pointer = dlsym(handle, name) else { return nil }
            return unsafeBitCast(pointer, to: type)
        }
        guard let mainConnection = symbol("CGSMainConnectionID", as: MainConnectionFn.self),
              let activeSpace = symbol("CGSGetActiveSpace", as: ActiveSpaceFn.self),
              let managedDisplaySpaces = symbol("CGSCopyManagedDisplaySpaces",
                                                as: ManagedDisplaySpacesFn.self),
              let spacesForWindows = symbol("CGSCopySpacesForWindows",
                                            as: SpacesForWindowsFn.self)
        else { return nil }
        let connection = mainConnection()
        guard connection != 0 else { return nil }
        self.connection = connection
        self.activeSpace = activeSpace
        self.managedDisplaySpaces = managedDisplaySpaces
        self.spacesForWindows = spacesForWindows
    }

    var isAvailable: Bool { true }

    func currentSpace() -> SpaceID? {
        let raw = activeSpace(connection)
        return raw == 0 ? nil : SpaceID(raw: raw)
    }

    func activeSpaces() -> Set<SpaceID> {
        guard let displays = managedDisplaySpaces(connection)?.takeRetainedValue()
                as? [[String: Any]] else {
            return currentSpace().map { [$0] } ?? []
        }
        var result: Set<SpaceID> = []
        for display in displays {
            guard let current = display["Current Space"] as? [String: Any] else { continue }
            let number = current["id64"] as? NSNumber
                ?? current["ManagedSpaceID"] as? NSNumber
            if let id = number?.uint64Value { result.insert(SpaceID(raw: id)) }
        }
        if result.isEmpty, let current = currentSpace() { result.insert(current) }
        return result
    }

    func spaces() -> [SpaceInfo] {
        guard let raw = managedDisplaySpaces(connection)?.takeRetainedValue()
                as? [[String: Any]] else { return [] }
        let current = currentSpace()
        var result: [SpaceInfo] = []
        for display in raw {
            let displayUUID = display["Display Identifier"] as? String
            for space in display["Spaces"] as? [[String: Any]] ?? [] {
                let number = space["id64"] as? NSNumber
                    ?? space["ManagedSpaceID"] as? NSNumber
                guard let id = number?.uint64Value else { continue }
                let type = (space["type"] as? NSNumber)?.intValue ?? 0
                let uuid = (space["uuid"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                result.append(SpaceInfo(id: SpaceID(raw: id), uuid: uuid,
                                        displayUUID: displayUUID,
                                        isCurrent: current?.raw == id,
                                        isFullScreen: type == 4))
            }
        }
        return result
    }

    func space(for windowID: CGWindowID) -> SpaceID? {
        let ids = [NSNumber(value: windowID)] as CFArray
        guard let spaces = spacesForWindows(connection, Self.allSpacesMask, ids)?
                .takeRetainedValue() as? [NSNumber],
              let first = spaces.first
        else { return nil }
        return SpaceID(raw: first.uint64Value)
    }
}

/// Fallback for when the private bridge is unavailable: a Space is identified
/// by the set of normal windows visible on it. Same-session only, and blind to
/// Spaces that are not active, so only the current Space can be remembered.
final class FingerprintSpaceBridge: SpaceBridge {
    private struct Fingerprint {
        let id: SpaceID
        var windows: Set<CGWindowID>
    }

    /// The windows visible right now. A closure so the bridge does not need a
    /// reference to the window system.
    private let windowIDs: () -> Set<CGWindowID>
    private var fingerprints: [Fingerprint] = []
    private var lastCurrent: SpaceID?
    private var nextRaw: UInt64 = 1

    /// Two readings belong to the same Space when their window sets overlap
    /// this much. One window opening or closing among several stays above it.
    static let matchThreshold = 0.5

    init(windowIDs: @escaping () -> Set<CGWindowID>) {
        self.windowIDs = windowIDs
    }

    var isAvailable: Bool { false }

    func currentSpace() -> SpaceID? {
        let ids = windowIDs()
        // An empty Space has no fingerprint. Do not attribute it to the last
        // Space visited: that would overwrite that Space's remembered layout.
        guard !ids.isEmpty else {
            lastCurrent = nil
            return nil
        }
        var best: (index: Int, score: Double)?
        for (index, fingerprint) in fingerprints.enumerated() {
            let score = Self.similarity(fingerprint.windows, ids)
            guard score >= Self.matchThreshold else { continue }
            if best == nil || score > best!.score {
                best = (index, score)
            }
        }
        if let best {
            fingerprints[best.index].windows = ids
            lastCurrent = fingerprints[best.index].id
            return lastCurrent
        }
        let id = SpaceID(raw: nextRaw)
        nextRaw += 1
        fingerprints.append(Fingerprint(id: id, windows: ids))
        lastCurrent = id
        return id
    }

    func spaces() -> [SpaceInfo] {
        guard let lastCurrent,
              let fingerprint = fingerprints.first(where: { $0.id == lastCurrent })
        else { return [] }
        return [SpaceInfo(id: fingerprint.id, uuid: nil, displayUUID: nil,
                          isCurrent: true, isFullScreen: false)]
    }

    func space(for windowID: CGWindowID) -> SpaceID? {
        guard let lastCurrent,
              let fingerprint = fingerprints.first(where: { $0.id == lastCurrent }),
              fingerprint.windows.contains(windowID)
        else { return nil }
        return lastCurrent
    }

    /// Jaccard similarity of two window sets.
    static func similarity(_ a: Set<CGWindowID>, _ b: Set<CGWindowID>) -> Double {
        let union = a.union(b)
        guard !union.isEmpty else { return 0 }
        return Double(a.intersection(b).count) / Double(union.count)
    }
}
