import AppKit
import ColorSync
import CoreGraphics
import Darwin
import SkyLightBridge

/// Switches the Space on the display under the mouse through SkyLight's
/// bridged window-management operations: show the destination, make it
/// current, hide the other Spaces. These are the same three requests the Dock
/// sends, and macOS 27 accepts them from an app (the plain SLSShowSpaces and
/// SLSHideSpaces calls are refused outside the Dock).
final class SpaceSwitcher {
    private typealias MainConnectionFn = @convention(c) () -> Int32
    private typealias CopyManagedDisplaysFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias SetCurrentSpaceFn = @convention(c) (Int32, CFString, UInt64) -> Int32

    private let connection: Int32
    private let copyManagedDisplays: CopyManagedDisplaysFn
    private let bridged: Bool
    /// Pre-macOS 27 fallback. The direct call works on older releases; on 27
    /// it is used only if the bridged operations are unavailable, and logs it.
    private let setCurrentSpace: SetCurrentSpaceFn?

    init?() {
        let bridged = SkyLightBridgeLoad()
        if !bridged {
            snapLog("Space switching: bridged SkyLight operations missing; "
                    + "using the direct CoreGraphics switch")
        }
        guard let handle = dlopen(
            "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",
            RTLD_LAZY
        ) else { return nil }
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            guard let pointer = dlsym(handle, name) else { return nil }
            return unsafeBitCast(pointer, to: type)
        }
        guard let mainConnection = symbol("CGSMainConnectionID", as: MainConnectionFn.self),
              let copyManagedDisplays = symbol("CGSCopyManagedDisplaySpaces",
                                                as: CopyManagedDisplaysFn.self)
        else { return nil }
        let setCurrentSpace = symbol("CGSManagedDisplaySetCurrentSpace",
                                     as: SetCurrentSpaceFn.self)
        let connection = mainConnection()
        guard connection != 0, bridged || setCurrentSpace != nil else { return nil }
        self.connection = connection
        self.copyManagedDisplays = copyManagedDisplays
        self.bridged = bridged
        self.setCurrentSpace = setCurrentSpace
    }

    /// One entry in the display's Mission Control order. Desktops are type 0;
    /// full-screen and tiled Spaces are not part of the desktop cycle.
    struct SpaceSlot: Equatable {
        let id: UInt64
        let isDesktop: Bool
    }

    /// Called once the display accepted the switch: the destination Space and
    /// the window carried across, if any. The Dock may still be on the old
    /// desktop, because it only updates its own model for switches it performs;
    /// the app uses this to hand it a window from the new Space.
    var onLanded: ((UInt64, CGWindowID?) -> Void)?

    /// Move to the next desktop on the display under the pointer, wrapping and
    /// skipping full-screen/tile Spaces, including the one that is current.
    @discardableResult
    func cycle(movingWindow: CGWindowID? = nil,
               onDisplay displayUUID: String? = nil) -> Bool {
        let display = displayUUID.flatMap(display(withUUID:)) ?? displayUnderMouse()
        guard let display else {
            snapLog("space cycle: no managed display to switch")
            return false
        }
        guard let next = Self.nextDesktopSlot(after: display.currentIndex,
                                              slots: display.slots) else {
            snapLog("space cycle: no desktop to switch to")
            return false
        }
        return switchSpace(display, to: display.slots[next].id,
                           movingWindow: movingWindow)
    }

    /// Switch a display directly to a known normal desktop. Used by the Space
    /// chooser when the mouse selects or clicks a card.
    @discardableResult
    func switchTo(_ destination: UInt64, onDisplay displayUUID: String,
                  movingWindow: CGWindowID? = nil) -> Bool {
        guard let display = display(withUUID: displayUUID) else { return false }
        return switchSpace(display, to: destination, movingWindow: movingWindow)
    }

    private func switchSpace(_ display: (uuid: String, slots: [SpaceSlot],
                                         current: UInt64?, currentIndex: Int?),
                             to destination: UInt64,
                             movingWindow: CGWindowID?) -> Bool {
        guard bridged else {
            let result = setCurrentSpace?(connection, display.uuid as CFString, destination) ?? -1
            snapLog("space switch: \(display.current ?? 0) -> \(destination) on \(display.uuid) "
                    + "(direct \(result))")
            if result == 0 { onLanded?(destination, movingWindow) }
            return result == 0
        }
        var others = display.slots
            .filter { $0.isDesktop && $0.id != destination }
            .map(\.id)
        // Leaving a full-screen/tile Space requires hiding that Space itself;
        // its ID is not in the desktop list. A full-screen Space that is not
        // current must not be added, or the hide operation is refused.
        let currentIsDesktop = display.current.map { current in
            display.slots.contains { $0.id == current && $0.isDesktop }
        } ?? false
        if let current = display.current, !currentIsDesktop {
            others.append(current)
        }

        let shown = withSpaceList([destination]) {
            SkyLightBridgeShowSpaces($0, $1)
        }
        let madeCurrent = display.uuid.withCString {
            SkyLightBridgeSetCurrentSpace($0, destination)
        }
        let moved: Bool
        if let movingWindow {
            var window = UInt64(movingWindow)
            moved = withUnsafePointer(to: &window) {
                SkyLightBridgeMoveWindowsToSpace($0, 1, destination)
            }
        } else {
            moved = true
        }
        let hidden = withSpaceList(others) {
            SkyLightBridgeHideSpaces($0, $1)
        }
        snapLog("space switch: \(display.current ?? 0) -> \(destination) on \(display.uuid) "
                + "(show \(shown), current \(madeCurrent), move \(moved), hide \(hidden))")
        let landed = shown && madeCurrent && hidden
        if landed { onLanded?(destination, movingWindow) }
        return landed
    }

    /// Index in `slots` of the next desktop after `current`, wrapping. A
    /// full-screen/tile current Space is skipped, as are full-screen/tile
    /// Spaces between desktops. A nil or unknown current starts at the first.
    static func nextDesktopSlot(after current: Int?, slots: [SpaceSlot]) -> Int? {
        guard !slots.isEmpty else { return nil }
        let start = current.flatMap { (0..<slots.count).contains($0) ? $0 : nil } ?? -1
        for offset in 1...slots.count {
            let index = ((start + offset) % slots.count + slots.count) % slots.count
            if slots[index].isDesktop { return index }
        }
        return nil
    }

    private func withSpaceList(_ spaces: [UInt64],
                               _ body: (UnsafePointer<UInt64>?, Int) -> Bool) -> Bool {
        spaces.withUnsafeBufferPointer {
            body($0.baseAddress, $0.count)
        }
    }

    /// The Spaces of the display under the pointer, in CGS order, with each
    /// one's desktop status and the current Space's position.
    private func displayUnderMouse() -> (uuid: String, slots: [SpaceSlot],
                                         current: UInt64?, currentIndex: Int?)? {
        let point = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) })
                ?? NSScreen.main ?? NSScreen.screens.first
        else { return nil }
        let displayID = Geometry.screenNumber(of: screen)
        guard let ref = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue(),
              let uuid = CFUUIDCreateString(nil, ref) as String?
        else { return nil }
        return display(withUUID: uuid)
    }

    /// The Spaces of a managed display, in CGS order.
    private func display(withUUID uuid: String)
        -> (uuid: String, slots: [SpaceSlot], current: UInt64?, currentIndex: Int?)? {
        guard let displays = copyManagedDisplays(connection)?.takeRetainedValue()
                as? [[String: Any]],
              let display = displays.first(where: {
                  ($0["Display Identifier"] as? String) == uuid
              }),
              let rawSpaces = display["Spaces"] as? [[String: Any]]
        else { return nil }

        let slots = rawSpaces.compactMap { space -> SpaceSlot? in
            guard let id = (space["id64"] as? NSNumber
                            ?? space["ManagedSpaceID"] as? NSNumber)?.uint64Value
            else { return nil }
            let type = (space["type"] as? NSNumber)?.intValue ?? 0
            return SpaceSlot(id: id, isDesktop: type == 0)
        }
        guard slots.contains(where: \.isDesktop) else { return nil }
        let current = (display["Current Space"] as? [String: Any])
            .flatMap { ($0["id64"] as? NSNumber ?? $0["ManagedSpaceID"] as? NSNumber) }
            .map(\.uint64Value)
        let currentIndex = current.flatMap { value in
            slots.firstIndex(where: { $0.id == value })
        }
        return (uuid, slots, current, currentIndex)
    }
}
