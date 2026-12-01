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
    var screenID: CGDirectDisplayID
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
    /// Called for every change to the registry, so the display-layout memory
    /// can record the tiled windows. The receiver coalesces the calls: during
    /// a drag they arrive once per mouse event.
    var onChange: (() -> Void)?

    private(set) var entries: [CGWindowID: SnapEntry] = [:] {
        didSet {
            voidCache.removeAll()
            onChange?()
        }
    }

    /// Void rectangles per screen. The search is costly and runs on drag
    /// events, while its inputs (the entries, the gap, the screen's visible
    /// frame, and the window left out) rarely change between two of them.
    private var voidCache: [CGDirectDisplayID: (gap: CGFloat, visible: CGRect,
                                                excluding: CGWindowID?, rects: [CGRect])] = [:]

    func voids(on screenID: CGDirectDisplayID, gap: CGFloat, visible: CGRect,
               excluding draggedID: CGWindowID? = nil,
               compute: () -> [CGRect]) -> [CGRect] {
        if let cached = voidCache[screenID], cached.gap == gap, cached.visible == visible,
           cached.excluding == draggedID {
            return cached.rects
        }
        let rects = compute()
        voidCache[screenID] = (gap, visible, draggedID, rects)
        return rects
    }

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

    /// Replace the whole registry, e.g. with the layout of a Space that was
    /// left and is entered again.
    func replaceAll(_ newEntries: [CGWindowID: SnapEntry]) {
        entries = newEntries
    }

    /// Entries worth restoring on a Space being entered again: the window must
    /// still be there and still where the tile was. The frames are brought up
    /// to date with the window server. A window that moved materially while
    /// the Space was away is no longer that tile and is left out.
    static func restorable(_ saved: [CGWindowID: SnapEntry],
                           liveFrames: [CGWindowID: CGRect],
                           tolerance: CGFloat = 2) -> [CGWindowID: SnapEntry] {
        var restored: [CGWindowID: SnapEntry] = [:]
        for (id, entry) in saved {
            guard let live = liveFrames[id] else { continue }
            guard abs(live.minX - entry.frame.minX) <= tolerance,
                  abs(live.minY - entry.frame.minY) <= tolerance,
                  abs(live.width - entry.frame.width) <= tolerance,
                  abs(live.height - entry.frame.height) <= tolerance else { continue }
            var updated = entry
            updated.frame = live
            restored[id] = updated
        }
        return restored
    }

    /// Re-resolve which display each tile is on. Displays come and go, and a
    /// window can end up on another one without being moved by us.
    func resolveScreens() {
        for (id, var entry) in entries {
            guard let screen = Geometry.screen(
                containing: CGPoint(x: entry.frame.midX, y: entry.frame.midY)) else { continue }
            entry.screenID = Geometry.screenNumber(of: screen)
            entries[id] = entry
        }
    }

    /// Take each tile's frame from the window server again. When a display
    /// disappears the system moves its windows; the registry has to follow.
    func refreshFrames(_ frame: (CGWindowID) -> CGRect?) {
        for (id, var entry) in entries {
            guard let live = frame(id), live.width > 0, live.height > 0 else { continue }
            entry.frame = live
            entries[id] = entry
        }
    }
}
