import CoreGraphics

/// Resize arithmetic, kept apart from the event state machine so it can be
/// tested without windows.
enum ResizeGeometry {
    typealias Edge = DragProcessor.Edge

    /// How far `edge` of `primary` may move for a requested `raw` delta.
    /// `neighbors` are the windows across the edge, resized the opposite way.
    /// Zero is always allowed: a window already past a limit never jumps, it
    /// can only move back toward the limit.
    static func clampedDelta(edge: Edge, primary a: CGRect, neighbors: [CGRect],
                             work: CGRect, minSize: CGSize, raw: CGFloat) -> CGFloat {
        let unbounded = CGFloat.greatestFiniteMagnitude
        var lo: CGFloat
        var hi: CGFloat
        switch edge {
        case .right:
            lo = minSize.width - a.width
            hi = min(neighbors.map { $0.width - minSize.width }.min() ?? unbounded, work.maxX - a.maxX)
        case .left:
            hi = a.width - minSize.width
            lo = max(neighbors.map { minSize.width - $0.width }.max() ?? -unbounded, work.minX - a.minX)
        case .top:
            hi = a.height - minSize.height
            lo = max(neighbors.map { minSize.height - $0.height }.max() ?? -unbounded, work.minY - a.minY)
        case .bottom:
            lo = minSize.height - a.height
            hi = min(neighbors.map { $0.height - minSize.height }.min() ?? unbounded, work.maxY - a.maxY)
        }
        lo = min(lo, 0)
        hi = max(hi, 0)
        return min(max(raw, lo), hi)
    }

    /// The grid line a free edge snaps to, if one is within `tolerance` of
    /// where the edge would be. A right or bottom edge only snaps to lines
    /// where zones end, a left or top edge to lines where zones start: the
    /// two lines of a seam are one gap apart and only one of them leaves the
    /// window aligned with the grid.
    static func magnetLine(edge: Edge, proposed: CGFloat, zones: [CGRect], tolerance: CGFloat) -> CGFloat? {
        let lines: [CGFloat]
        switch edge {
        case .right:  lines = zones.map(\.maxX)
        case .left:   lines = zones.map(\.minX)
        case .bottom: lines = zones.map(\.maxY)
        case .top:    lines = zones.map(\.minY)
        }
        guard let nearest = lines.min(by: { abs($0 - proposed) < abs($1 - proposed) }),
              abs(nearest - proposed) <= tolerance else { return nil }
        return nearest
    }

    /// The empty rectangle a free `edge` of `frame` can expand into: the
    /// largest void that starts one gap beyond the edge and spans the whole
    /// edge, so the expanded window cannot end up over a tile beside it.
    static func expansionTarget(edge: Edge, frame: CGRect, voids: [CGRect], gap g: CGFloat) -> CGRect? {
        let tolerance: CGFloat = 2
        return voids.filter { void in
            let adjacent: Bool
            let spans: Bool
            switch edge {
            case .bottom:
                adjacent = abs(void.minY - (frame.maxY + g)) <= tolerance
                spans = void.minX <= frame.minX + tolerance && void.maxX >= frame.maxX - tolerance
            case .top:
                adjacent = abs(void.maxY - (frame.minY - g)) <= tolerance
                spans = void.minX <= frame.minX + tolerance && void.maxX >= frame.maxX - tolerance
            case .left:
                adjacent = abs(void.maxX - (frame.minX - g)) <= tolerance
                spans = void.minY <= frame.minY + tolerance && void.maxY >= frame.maxY - tolerance
            case .right:
                adjacent = abs(void.minX - (frame.maxX + g)) <= tolerance
                spans = void.minY <= frame.minY + tolerance && void.maxY >= frame.maxY - tolerance
            }
            return adjacent && spans
        }.max { $0.width * $0.height < $1.width * $1.height }
    }

    /// True once the pointer has travelled outward across `edge` by more than
    /// `distance`. A click, or a drag inward or along the edge, does not count.
    static func movedOutward(_ edge: Edge, from start: CGPoint, to p: CGPoint, by distance: CGFloat) -> Bool {
        switch edge {
        case .left:   return start.x - p.x > distance
        case .right:  return p.x - start.x > distance
        case .top:    return start.y - p.y > distance
        case .bottom: return p.y - start.y > distance
        }
    }

    /// `frame` with one edge moved to an absolute coordinate, the others fixed.
    static func settingEdge(_ edge: Edge, of frame: CGRect, to value: CGFloat) -> CGRect {
        var r = frame
        switch edge {
        case .left:
            r.size.width = frame.maxX - value
            r.origin.x = value
        case .right:
            r.size.width = value - frame.minX
        case .top:
            r.size.height = frame.maxY - value
            r.origin.y = value
        case .bottom:
            r.size.height = value - frame.minY
        }
        return r
    }

    static func covers(_ frame: CGRect, anyOf others: [CGRect]) -> Bool {
        let probe = frame.insetBy(dx: 1, dy: 1)
        return others.contains { $0.intersects(probe) }
    }

    /// Width or height of a window resized about its center. `limit` is the
    /// room the work area leaves. A window that starts outside either bound
    /// keeps its size until it is dragged back inside.
    static func centeredLength(proposed: CGFloat, start: CGFloat, minimum: CGFloat, limit: CGFloat) -> CGFloat {
        min(max(proposed, min(minimum, start)), max(limit, start))
    }
}
