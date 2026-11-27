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

    /// Width or height of a window resized about its center. `limit` is the
    /// room the work area leaves. A window that starts outside either bound
    /// keeps its size until it is dragged back inside.
    static func centeredLength(proposed: CGFloat, start: CGFloat, minimum: CGFloat, limit: CGFloat) -> CGFloat {
        min(max(proposed, min(minimum, start)), max(limit, start))
    }
}
