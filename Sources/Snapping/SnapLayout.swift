import AppKit

/// Where a snapped window sits in the layout.
enum Placement {
    case tiled      // participates in splits, swaps, constrained resize
    case centered   // free size, centered; edge-drag resizes about the center
}

/// One snapped window: where it is now, and where it was before snapping.
struct SnapEntry {
    let pid: pid_t
    let windowID: CGWindowID
    var frame: CGRect            // current region (CG coordinates, gaps applied)
    let originalFrame: CGRect    // pre-snap frame, restored when dragged away
    let screenID: CGDirectDisplayID
    var placement: Placement = .tiled
    /// State to undo a centering on a second modifier-double-click: the frame
    /// and whether the window was tiled before being centered.
    var centeredFrom: CGRect? = nil
    var centeredFromTiled: Bool = false
}

/// Registry of tiled/centered windows — the heart of the snap engine.
/// Regions are what split candidates operate on, and neighbors are resized
/// when a region is split or a shared edge is dragged.
final class SnapLayout {
    private(set) var entries: [CGWindowID: SnapEntry] = [:]

    func isTiled(_ id: CGWindowID) -> Bool {
        entries[id]?.placement == .tiled
    }

    func register(_ entry: SnapEntry) {
        entries[entry.windowID] = entry
    }

    func updateFrame(_ id: CGWindowID, frame: CGRect) {
        entries[id]?.frame = frame
    }

    func remove(_ id: CGWindowID) {
        entries.removeValue(forKey: id)
    }

    /// Tiled entries only — centered windows do not participate in the grid.
    func entries(on screenID: CGDirectDisplayID) -> [SnapEntry] {
        entries.values.filter { $0.screenID == screenID && $0.placement == .tiled }
    }

    /// Drop windows that no longer exist on screen (closed, minimized,
    /// moved to another Space). Called once per drag start.
    func prune(liveIDs: Set<CGWindowID>) {
        for id in entries.keys where !liveIDs.contains(id) {
            entries.removeValue(forKey: id)
        }
    }
}