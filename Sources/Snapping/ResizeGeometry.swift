import CoreGraphics

/// One side of a window frame.
enum Edge: Hashable {
    case left, right, top, bottom
    var isHorizontal: Bool { self == .left || self == .right }
    var opposite: Edge {
        switch self {
        case .left: return .right
        case .right: return .left
        case .top: return .bottom
        case .bottom: return .top
        }
    }
}

/// Resize arithmetic, kept apart from the event state machine so it can be
/// tested without windows.
enum ResizeGeometry {
    /// Edges whose hot zone contains the point: at most one horizontal and one
    /// vertical. A corner press yields both when the pointer is on the
    /// diagonal resize cursor, which follows the rounded corner: about 14 pt
    /// along each edge and the border band around the corner arc. A press
    /// farther inside the window is the normal arrow and yields none.
    static func edgeHits(in frame: CGRect, at p: CGPoint, band: CGFloat) -> [Edge] {
        let horizontal: [(Edge, CGFloat)] = [
            (.left, abs(p.x - frame.minX)),
            (.right, abs(p.x - frame.maxX)),
        ]
        let vertical: [(Edge, CGFloat)] = [
            (.top, abs(p.y - frame.minY)),
            (.bottom, abs(p.y - frame.maxY)),
        ]
        guard let h = horizontal.min(by: { $0.1 < $1.1 }),
              let v = vertical.min(by: { $0.1 < $1.1 }) else { return [] }

        let withinFrame = p.x >= frame.minX - band && p.x <= frame.maxX + band &&
                          p.y >= frame.minY - band && p.y <= frame.maxY + band

        // The system's diagonal cursor reaches about the corner radius along
        // the edge from the corner, and covers the arc border.
        let radius = Geometry.windowCornerRadius
        let cornerExtent = radius
        let arcBand: CGFloat = 6
        let cornerX = h.0 == .left ? frame.minX + radius : frame.maxX - radius
        let cornerY = v.0 == .top ? frame.minY + radius : frame.maxY - radius
        let inQuadrant = (h.0 == .left ? p.x <= frame.minX + radius : p.x >= frame.maxX - radius)
            && (v.0 == .top ? p.y <= frame.minY + radius : p.y >= frame.maxY - radius)
        let nearArc = inQuadrant && abs(hypot(p.x - cornerX, p.y - cornerY) - radius) <= arcBand
        let onCornerBorder = h.1 <= cornerExtent && v.1 <= cornerExtent &&
                             (h.1 <= band || v.1 <= band)

        if withinFrame, nearArc || onCornerBorder {
            return [h.0, v.0]
        }

        var edges: [Edge] = []
        if p.y >= frame.minY - band && p.y <= frame.maxY + band, h.1 <= band {
            edges.append(h.0)
        }
        if p.x >= frame.minX - band && p.x <= frame.maxX + band, v.1 <= band {
            edges.append(v.0)
        }
        return edges
    }

    static func edgeDistance(_ f: CGRect, edge: Edge, p: CGPoint) -> CGFloat {
        switch edge {
        case .left: return abs(p.x - f.minX)
        case .right: return abs(p.x - f.maxX)
        case .top: return abs(p.y - f.minY)
        case .bottom: return abs(p.y - f.maxY)
        }
    }

    static func isCursorOnEmptySide(_ edge: Edge, of frame: CGRect, at p: CGPoint) -> Bool {
        switch edge {
        case .left:   return p.x < frame.minX
        case .right:  return p.x > frame.maxX
        case .top:    return p.y < frame.minY
        case .bottom: return p.y > frame.maxY
        }
    }

    /// The coordinate of one edge of a rectangle.
    static func coordinate(_ frame: CGRect, _ edge: Edge) -> CGFloat {
        switch edge {
        case .left:   return frame.minX
        case .right:  return frame.maxX
        case .top:    return frame.minY
        case .bottom: return frame.maxY
        }
    }

    /// Move the shared grid line by `delta`. The primary window's dragged edge
    /// moves; each neighbor's opposite edge moves with it.
    static func adjustedFrame(_ f: CGRect, edge: Edge, delta: CGFloat, primary: Bool) -> CGRect {
        var r = f
        switch (edge, primary) {
        case (.right, true), (.left, false):
            r.size.width += delta
        case (.left, true), (.right, false):
            r.origin.x += delta
            r.size.width -= delta
        case (.bottom, true), (.top, false):
            r.size.height += delta
        case (.top, true), (.bottom, false):
            r.origin.y += delta
            r.size.height -= delta
        }
        return r
    }

    /// Free-window edge resize: pin the dragged edge to the zone's matching
    /// edge, keep the opposite edge fixed, respect the minimum size.
    static func alignedFrame(_ f: CGRect, edge: Edge, zone: CGRect, minSize: CGSize) -> CGRect {
        var r = f
        switch edge {
        case .right:
            r.size.width = max(zone.maxX, f.minX + minSize.width) - f.minX
        case .left:
            let minX = min(zone.minX, f.maxX - minSize.width)
            r.origin.x = minX
            r.size.width = f.maxX - minX
        case .bottom:
            r.size.height = max(zone.maxY, f.minY + minSize.height) - f.minY
        case .top:
            let minY = min(zone.minY, f.maxY - minSize.height)
            r.origin.y = minY
            r.size.height = f.maxY - minY
        }
        return r
    }

    /// A tiled window as the geometry sees it.
    struct Tile: Equatable {
        let id: CGWindowID
        let frame: CGRect
    }

    /// Tiles across `edge` of `frame`: about one gap away and alongside it.
    /// Apps can clamp applied frames by a few points, so the seam is accepted
    /// with a tolerance. `minOverlap` asks for more than a touching corner;
    /// `includeCornerTouches` does the opposite and also follows a tile that
    /// meets `frame` exactly at a corner (the overlap along the seam is then
    /// about minus one gap), which a corner drag needs to keep the whole cross
    /// together.
    static func neighbors(across edge: Edge, of f: CGRect, among tiles: [Tile],
                          gap g: CGFloat, minOverlap: CGFloat = 0,
                          includeCornerTouches: Bool = false) -> [CGWindowID] {
        let tol = max(4, g / 2 + 2)
        return tiles.filter { tile in
            let o = tile.frame
            let seam: CGFloat
            let overlap: CGFloat
            switch edge {
            case .right:
                seam = o.minX - f.maxX
                overlap = min(o.maxY, f.maxY) - max(o.minY, f.minY)
            case .left:
                seam = f.minX - o.maxX
                overlap = min(o.maxY, f.maxY) - max(o.minY, f.minY)
            case .top:
                seam = f.minY - o.maxY
                overlap = min(o.maxX, f.maxX) - max(o.minX, f.minX)
            case .bottom:
                seam = o.minY - f.maxY
                overlap = min(o.maxX, f.maxX) - max(o.minX, f.minX)
            }
            let alongside = overlap > 0 && overlap >= minOverlap
            let atCorner = includeCornerTouches && overlap > -g - 0.5
            return (alongside || atCorner) && seam >= -2 && seam <= g + tol
        }.map(\.id)
    }

    /// Every tile on the grid line that `edge` of the primary lies on. A line
    /// can be longer than the primary's edge (a T junction): moving only the
    /// tiles that face the primary would leave the others overlapped or apart.
    /// `far` are across the line and resize the opposite way; `allies` are on
    /// the primary's side and resize like it. `others` excludes the primary.
    /// A corner drag passes `includeCornerTouches`: two lines move at once, and
    /// a 2 × 2 grid has its two lines crossing where four tiles meet.
    static func lineGroup(edge: Edge, primary: CGRect, others: [Tile],
                          gap: CGFloat,
                          includeCornerTouches: Bool = false) -> (allies: [CGWindowID], far: [CGWindowID]) {
        let frames = Dictionary(others.map { ($0.id, $0.frame) }, uniquingKeysWith: { first, _ in first })
        var allies: [CGWindowID] = []
        var far = neighbors(across: edge, of: primary, among: others, gap: gap,
                            includeCornerTouches: includeCornerTouches)
        var seen = Set(far)
        var queue = far.map { (id: $0, isNear: false) }
        var head = 0
        while head < queue.count {
            let (id, isNear) = queue[head]
            head += 1
            guard let frame = frames[id] else { continue }
            let pool = others.filter { !seen.contains($0.id) }
            let found = neighbors(across: isNear ? edge : edge.opposite, of: frame, among: pool,
                                  gap: gap, minOverlap: 1,
                                  includeCornerTouches: includeCornerTouches)
            for other in found {
                seen.insert(other)
                if isNear { far.append(other) } else { allies.append(other) }
                queue.append((other, !isNear))
            }
        }
        return (allies, far)
    }

    /// How far `edge` of `primary` may move for a requested `raw` delta.
    /// `allies` resize with the primary, `neighbors` are across the edge and
    /// resize the opposite way. Zero is always allowed: a window already past
    /// a limit never jumps, it can only move back toward the limit.
    static func clampedDelta(edge: Edge, primary a: CGRect, allies: [CGRect] = [], neighbors: [CGRect],
                             work: CGRect, minSize: CGSize, raw: CGFloat) -> CGFloat {
        let unbounded = CGFloat.greatestFiniteMagnitude
        let near = [a] + allies
        var lo: CGFloat
        var hi: CGFloat
        switch edge {
        case .right:
            lo = near.map { minSize.width - $0.width }.max() ?? 0
            hi = min(neighbors.map { $0.width - minSize.width }.min() ?? unbounded, work.maxX - a.maxX)
        case .left:
            hi = near.map { $0.width - minSize.width }.min() ?? 0
            lo = max(neighbors.map { minSize.width - $0.width }.max() ?? -unbounded, work.minX - a.minX)
        case .top:
            hi = near.map { $0.height - minSize.height }.min() ?? 0
            lo = max(neighbors.map { minSize.height - $0.height }.max() ?? -unbounded, work.minY - a.minY)
        case .bottom:
            lo = near.map { minSize.height - $0.height }.max() ?? 0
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

    /// The frame whose `edge` snaps to the candidate closest to `proposed`,
    /// skipping candidates whose frame would overlap one of `others`.
    /// The frame's other three edges stay fixed.
    static func snapResizeFrame(edge: Edge, frame: CGRect, proposed: CGFloat,
                                candidates: [CGFloat], others: [CGRect]) -> CGRect? {
        snapResizeFrame(edges: [edge], frame: frame,
                        proposed: [edge: proposed],
                        candidates: [edge: candidates], others: others)
    }

    /// The same for a corner: both edges snap to their closest candidates at
    /// once. Combinations are tried by total distance and the first one that
    /// overlaps no other tile wins.
    static func snapResizeFrame(edges: [Edge], frame: CGRect,
                                proposed: [Edge: CGFloat],
                                candidates: [Edge: [CGFloat]],
                                others: [CGRect]) -> CGRect? {
        let ordered: [[CGFloat]] = edges.map { edge in
            let p = proposed[edge] ?? coordinate(frame, edge)
            let list = candidates[edge] ?? []
            return (list.isEmpty ? [p] : list).sorted {
                abs($0 - p) < abs($1 - p)
            }
        }
        var best: (frame: CGRect, distance: CGFloat)?
        func search(_ index: Int, _ current: CGRect, _ distance: CGFloat) {
            if let best, distance >= best.distance { return }
            if index == edges.count {
                if !covers(current, anyOf: others) { best = (current, distance) }
                return
            }
            let edge = edges[index]
            let p = proposed[edge] ?? coordinate(frame, edge)
            for candidate in ordered[index] {
                search(index + 1,
                       settingEdge(edge, of: current, to: candidate),
                       distance + abs(candidate - p))
            }
        }
        search(0, frame, 0)
        return best?.frame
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

    /// Move a frame inside `bounds`, keeping its size. An app that refuses a
    /// size it was given keeps the origin chosen for that size, which can
    /// leave the window over an edge; a frame larger than the bounds is
    /// aligned to their origin instead.
    static func clampPosition(of frame: CGRect, into bounds: CGRect) -> CGRect {
        var r = frame
        if r.width <= bounds.width {
            r.origin.x = min(max(r.minX, bounds.minX), bounds.maxX - r.width)
        } else {
            r.origin.x = bounds.minX
        }
        if r.height <= bounds.height {
            r.origin.y = min(max(r.minY, bounds.minY), bounds.maxY - r.height)
        } else {
            r.origin.y = bounds.minY
        }
        return r
    }

    /// A window resized about its fixed center: each dragged edge moves by
    /// `drag` and the opposite edge mirrors it.
    static func centerResized(start startFrame: CGRect, edges: [Edge], drag: CGVector,
                              work: CGRect, minSize: CGSize) -> CGRect {
        let c = CGPoint(x: startFrame.midX, y: startFrame.midY)
        var size = startFrame.size
        for edge in edges {
            let d = edge.isHorizontal ? drag.dx : drag.dy
            if edge.isHorizontal {
                let proposed = edge == .right ? startFrame.width + 2 * d : startFrame.width - 2 * d
                let limit = 2 * min(c.x - work.minX, work.maxX - c.x)
                size.width = centeredLength(proposed: proposed, start: startFrame.width,
                                            minimum: minSize.width, limit: limit)
            } else {
                let proposed = edge == .bottom ? startFrame.height + 2 * d : startFrame.height - 2 * d
                let limit = 2 * min(c.y - work.minY, work.maxY - c.y)
                size.height = centeredLength(proposed: proposed, start: startFrame.height,
                                             minimum: minSize.height, limit: limit)
            }
        }
        return CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height)
    }

    /// For an edge double-click: where the boundary beside `edge` is now
    /// (`seam`, half a gap beyond the window edge) and the nearest stock
    /// division of the work area (`line`): thirds and half across, half down.
    static func stockLine(edge: Edge, live: CGRect, work: CGRect, gap g: CGFloat) -> (seam: CGFloat, line: CGFloat) {
        let seam: CGFloat
        switch edge {
        case .right:  seam = live.maxX + g / 2
        case .left:   seam = live.minX - g / 2
        case .bottom: seam = live.maxY + g / 2
        case .top:    seam = live.minY - g / 2
        }
        let origin = edge.isHorizontal ? work.minX : work.minY
        let span = edge.isHorizontal ? work.width : work.height
        let fractions: [CGFloat] = edge.isHorizontal ? [1.0 / 3.0, 0.5, 2.0 / 3.0] : [0.5]
        let line = fractions.map { origin + $0 * span }
            .min(by: { abs($0 - seam) < abs($1 - seam) }) ?? seam
        return (seam, line)
    }

    /// Width or height of a window resized about its center. `limit` is the
    /// room the work area leaves. A window that starts outside either bound
    /// keeps its size until it is dragged back inside.
    static func centeredLength(proposed: CGFloat, start: CGFloat, minimum: CGFloat, limit: CGFloat) -> CGFloat {
        min(max(proposed, min(minimum, start)), max(limit, start))
    }
}
