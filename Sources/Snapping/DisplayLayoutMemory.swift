import CoreGraphics
import Foundation

/// One remembered window: where it was in one Space of one display set.
/// The frame is display-local, see `DisplaySet.localFrame`.
struct TileRecord: Equatable {
    let windowID: CGWindowID
    let pid: pid_t
    let display: DisplayIdentity
    let frame: CGRect
}

struct SpaceLayout: Equatable {
    var tiles: [TileRecord]

    var isEmpty: Bool { tiles.isEmpty }
}

struct DisplaySetLayouts: Equatable {
    var spaces: [SpaceID: SpaceLayout] = [:]
    /// Spaces whose layout has not been restored since their display set
    /// appeared. A Space is pending when it is not the active one.
    var pending: Set<SpaceID> = []
}

/// In-memory layout memory for every (display set, Space) seen in this app
/// session. Nothing is written to disk: the plan explicitly does not restore
/// across relaunches.
final class DisplayLayoutMemory {
    struct BeginResult {
        let space: SpaceID?
        /// The layout of the active Space, when it has one.
        let layout: SpaceLayout?
        let pending: Set<SpaceID>
        let generation: Int
    }

    private(set) var currentSet: DisplaySetKey?
    private(set) var currentSpace: SpaceID?
    /// Incremented on every display-set change; an asynchronous restore that
    /// captures an older generation must not run.
    private(set) var generation = 0

    private var sets: [DisplaySetKey: DisplaySetLayouts] = [:]
    /// Remembered window sets, used to recognize a Space whose numeric ID was
    /// renumbered by Mission Control.
    private var fingerprints: [DisplaySetKey: [SpaceID: Set<CGWindowID>]] = [:]
    /// Space UUIDs, the first and strongest renumbering clue.
    private var uuids: [DisplaySetKey: [SpaceID: String]] = [:]

    var pendingSpaces: Set<SpaceID> {
        guard let set = currentSet else { return [] }
        return sets[set]?.pending ?? []
    }

    func layout(space: SpaceID) -> SpaceLayout? {
        guard let set = currentSet else { return nil }
        return sets[set]?.spaces[space]
    }

    /// Start remembering under a new display set. The active Space's layout is
    /// returned for an immediate restore; every other Space that has one is
    /// marked pending.
    func begin(set: DisplaySetKey, space rawSpace: SpaceID?,
               windowIDs: Set<CGWindowID> = [], uuid: String? = nil) -> BeginResult {
        currentSet = set
        generation += 1
        var layouts = sets[set] ?? DisplaySetLayouts()
        let space = rawSpace.map {
            reconcile(set: set, space: $0, windowIDs: windowIDs, uuid: uuid, layouts: &layouts)
        }
        currentSpace = space
        let layout = space.flatMap { layouts.spaces[$0] }
        layouts.pending = Set(layouts.spaces.compactMap { id, saved in
            id != space && !saved.isEmpty ? id : nil
        })
        sets[set] = layouts
        return BeginResult(space: space, layout: layout, pending: layouts.pending,
                           generation: generation)
    }

    /// The active Space changed within the current display set. Reconciles a
    /// renumbered Space ID and makes it current.
    @discardableResult
    func activate(space raw: SpaceID, windowIDs: Set<CGWindowID> = [],
                  uuid: String? = nil) -> SpaceID {
        guard let set = currentSet else {
            currentSpace = raw
            return raw
        }
        var layouts = sets[set] ?? DisplaySetLayouts()
        let resolved = reconcile(set: set, space: raw, windowIDs: windowIDs,
                                 uuid: uuid, layouts: &layouts)
        currentSpace = resolved
        sets[set] = layouts
        return resolved
    }

    /// Forget which Space is active, for a fallback that cannot identify an
    /// empty Space. Recording resumes when a Space is identified again.
    func clearCurrentSpace() {
        currentSpace = nil
    }

    /// Record the current tiled windows for the active (display set, Space).
    /// Replaces the previous layout: closing a window leaves its tile out.
    /// `windowIDs` is the set of windows visible on the Space, including free
    /// ones: the fingerprint fallback must compare like with like.
    func record(_ tiles: [TileRecord], windowIDs: Set<CGWindowID>? = nil) {
        guard let set = currentSet, let space = currentSpace else { return }
        var layouts = sets[set] ?? DisplaySetLayouts()
        layouts.spaces[space] = SpaceLayout(tiles: tiles.sorted { $0.windowID < $1.windowID })
        sets[set] = layouts
        fingerprints[set, default: [:]][space] = windowIDs ?? Set(tiles.map(\.windowID))
    }

    /// Merge a post-restore or post-Space-entry registry with the remembered
    /// layout. A window that still exists but was skipped (minimized,
    /// unresponsive, past the restore budget, or momentarily off-screen while
    /// a display switched) keeps its remembered tile, so one partial restore
    /// cannot erase it from memory.
    static func mergedTiles(_ tiles: [TileRecord], with saved: SpaceLayout?,
                            liveWindowIDs: Set<CGWindowID>) -> [TileRecord] {
        guard let saved else { return tiles }
        var byID = Dictionary(uniqueKeysWithValues: tiles.map { ($0.windowID, $0) })
        for tile in saved.tiles where liveWindowIDs.contains(tile.windowID) {
            if byID[tile.windowID] == nil { byID[tile.windowID] = tile }
        }
        return Array(byID.values)
    }

    /// Remove and return the layout of a pending Space. Nil when the Space is
    /// not pending: a layout is restored once per display-set appearance.
    func consumePending(space: SpaceID) -> SpaceLayout? {
        guard let set = currentSet, var layouts = sets[set],
              layouts.pending.remove(space) != nil
        else { return nil }
        sets[set] = layouts
        return layouts.spaces[space]
    }

    // MARK: Space reconciliation

    /// Space IDs are renumbered when Spaces are added, removed or reordered.
    /// Reconcile in this order: known ID, Space UUID, window-set overlap.
    /// A matched old layout is moved to the new ID so later lookups are direct.
    private func reconcile(set: DisplaySetKey, space raw: SpaceID,
                           windowIDs: Set<CGWindowID>, uuid: String?,
                           layouts: inout DisplaySetLayouts) -> SpaceID {
        if layouts.spaces[raw] != nil || layouts.pending.contains(raw) {
            if let uuid { uuids[set, default: [:]][raw] = uuid }
            return raw
        }

        var match: SpaceID?
        if let uuid, !uuid.isEmpty,
           let old = uuids[set]?.first(where: { $0.value == uuid })?.key,
           old != raw, layouts.spaces[old] != nil {
            match = old
        }
        if match == nil {
            match = bestFingerprintMatch(set: set, excluding: raw, windowIDs: windowIDs)
        }
        guard let old = match else {
            if let uuid { uuids[set, default: [:]][raw] = uuid }
            return raw
        }

        if let saved = layouts.spaces.removeValue(forKey: old) {
            layouts.spaces[raw] = saved
        }
        if layouts.pending.remove(old) != nil {
            layouts.pending.insert(raw)
        }
        if let fingerprint = fingerprints[set]?.removeValue(forKey: old) {
            fingerprints[set]?[raw] = fingerprint
        }
        if let oldUUID = uuids[set]?.removeValue(forKey: old) {
            uuids[set]?[raw] = oldUUID
        }
        if let uuid { uuids[set, default: [:]][raw] = uuid }
        return raw
    }

    private func bestFingerprintMatch(set: DisplaySetKey, excluding raw: SpaceID,
                                      windowIDs: Set<CGWindowID>) -> SpaceID? {
        guard !windowIDs.isEmpty, let known = fingerprints[set] else { return nil }
        var best: (id: SpaceID, score: Double)?
        for (id, windows) in known where id != raw {
            let score = FingerprintSpaceBridge.similarity(windows, windowIDs)
            guard score >= FingerprintSpaceBridge.matchThreshold else { continue }
            if best == nil || score > best!.score
                || (score == best!.score && id < best!.id) {
                best = (id, score)
            }
        }
        return best?.id
    }
}

/// One window move planned by a restore.
struct RestoreMove: Equatable {
    let windowID: CGWindowID
    let pid: pid_t
    let displayID: CGDirectDisplayID
    /// Global CG frame, clamped into the display's current visible area.
    let frame: CGRect
}

/// The pure part of a restore: which remembered windows may move, and where
/// to. The caller does the Accessibility writes and registers the results.
enum LayoutRestore {
    /// Filter a remembered layout down to windows that still exist with the
    /// same owner, are on the visible desktop (when the bridge can tell) and
    /// belong to a display that is still in the set. Missing, minimized and
    /// unmapped windows are skipped; their tiles stay empty.
    ///
    /// `visibleSpaces` holds one Space per display: with separate Spaces the
    /// external display's Space is not the main display's `CGSGetActiveSpace`.
    static func moves(for layout: SpaceLayout,
                      displays: [DisplayGeometry],
                      live: [CGWindowID: pid_t],
                      visibleSpaces: Set<SpaceID>?,
                      spaceOf: (CGWindowID) -> SpaceID?) -> [RestoreMove] {
        var moves: [RestoreMove] = []
        for tile in layout.tiles.sorted(by: { $0.windowID < $1.windowID }) {
            guard live[tile.windowID] == tile.pid else { continue }
            if let visibleSpaces {
                guard let space = spaceOf(tile.windowID),
                      visibleSpaces.contains(space) else { continue }
            }
            guard let display = DisplaySet.geometry(for: tile.display, in: displays) else { continue }
            let local = DisplaySet.clamped(tile.frame, to: display.visible.size)
            guard local.width > 0, local.height > 0 else { continue }
            moves.append(RestoreMove(windowID: tile.windowID, pid: tile.pid,
                                     displayID: display.displayID,
                                     frame: DisplaySet.globalFrame(local, in: display.visible)))
        }
        return moves
    }
}
