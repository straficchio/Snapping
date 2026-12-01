import AppKit

/// A snap target computed during a modifier-drag.
struct SnapCandidate: Equatable {
    enum Kind: Equatable {
        case fillScreen
        case void(Height)           // computed: fills the uncovered space, in three vertical variants
        case grid(side: Side, width: Width, height: Height)
        case split(Side)
        case swap(CGWindowID)      // tiled dropped on tiled: exchange regions
        case takeover(CGWindowID)  // free dropped on tiled: free it, take its region

        enum Side { case left, right, top, bottom }
        enum Width { case third, half, twoThirds }
        enum Height { case top, bottom, full }
    }

    let kind: Kind
    let frame: CGRect                 // where the dragged window will go (gaps applied)
    let neighborID: CGWindowID?       // tiled window whose region we split, if any
    let neighborFrame: CGRect?        // the complementary region for that neighbor
}

/// Zone rules:
///
/// - A fixed grid of 18 targets: widths {1/3, 1/2, 2/3} × {left, right} ×
///   {top half, bottom half, full height}.
/// - Menu bar / top 50 pt → fill screen.
/// - Hovering an already-tiled window's region → split it (quarters etc.).
/// - Void zone: where the fixed grid cannot be used because its zone would land
///   on an occupied tile, an ad-hoc zone fills the uncovered space exactly
///   (offered full height and split top/bottom). Grid options that do fit are
///   preserved, so thirds/quarters stay available inside a void.
///
/// Gap model: the work area is inset by the full gap at screen edges; at every
/// internal seam each window leaves half the gap, so two neighbors end up
/// separated by exactly one gap.
///
/// Selection is a pure function of the cursor position (same point → same
/// zone, no drag history): horizontal bands pick side+width, vertical bands
/// pick height. A full-screen zone-map overlay shows all targets while dragging.
enum Zones {
    /// All 18 grid zones for a work area, in CG coordinates.
    static func gridZones(work: CGRect, gap g: CGFloat) -> [CGRect] {
        var zones: [CGRect] = []
        let widths: [CGFloat] = [1.0 / 3.0, 1.0 / 2.0, 2.0 / 3.0]
        for f in widths {
            for right in [false, true] {
                for height in [SnapCandidate.Kind.Height.full, .top, .bottom] {
                    zones.append(gridFrame(work: work, gap: g, fraction: f, right: right, height: height))
                }
            }
        }
        return zones
    }

    /// One grid zone: `fraction` of the work area's width, on the left or
    /// right, minus half a gap at the internal seams.
    private static func gridFrame(work: CGRect, gap g: CGFloat, fraction f: CGFloat, right: Bool,
                                  height: SnapCandidate.Kind.Height) -> CGRect {
        let w = f * work.width - g / 2
        let x = right ? work.maxX - f * work.width + g / 2 : work.minX
        let hHalf = work.height / 2 - g / 2
        switch height {
        case .full:   return CGRect(x: x, y: work.minY, width: w, height: work.height)
        case .top:    return CGRect(x: x, y: work.minY, width: w, height: hHalf)
        case .bottom: return CGRect(x: x, y: work.maxY - hHalf, width: w, height: hHalf)
        }
    }

    static func candidate(
        at mouse: CGPoint,
        draggedID: CGWindowID,
        draggedTiled: Bool,
        layout: SnapLayout,
        settings: Settings
    ) -> SnapCandidate? {
        guard let screen = Geometry.screen(containing: mouse) else { return nil }
        let screenID = Geometry.screenNumber(of: screen)
        let visible = Geometry.toCG(screen.visibleFrame)
        let g = settings.gap

        // 1. Menu bar / top edge → fill screen.
        if let fill = fillCandidate(at: mouse, visible: visible, settings: settings) {
            return fill
        }

        // 2. Hovering a tiled region: edge band → split it; interior → swap
        //    (dragged window tiled) or takeover (dragged window free).
        for entry in layout.entries(on: screenID).sorted(by: { $0.windowID < $1.windowID }) where entry.windowID != draggedID {
            let f = entry.frame
            guard f.contains(mouse), f.width > 0, f.height > 0 else { continue }
            let distances: [(SnapCandidate.Kind, CGFloat)] = [
                (.split(.left),   (mouse.x - f.minX) / f.width),
                (.split(.right),  (f.maxX - mouse.x) / f.width),
                (.split(.top),    (mouse.y - f.minY) / f.height),
                (.split(.bottom), (f.maxY - mouse.y) / f.height),
            ]
            if let (kind, dist) = distances.min(by: { $0.1 < $1.1 }),
               dist <= settings.splitBandFraction {
                let halfW = (f.width - g) / 2
                let halfH = (f.height - g) / 2
                let child: CGRect
                let complement: CGRect
                let canSplit: Bool
                switch kind {
                case .split(.left):
                    canSplit = halfW >= settings.minWindowWidth
                    child = CGRect(x: f.minX, y: f.minY, width: halfW, height: f.height)
                    complement = CGRect(x: f.minX + halfW + g, y: f.minY, width: halfW, height: f.height)
                case .split(.right):
                    canSplit = halfW >= settings.minWindowWidth
                    child = CGRect(x: f.minX + halfW + g, y: f.minY, width: halfW, height: f.height)
                    complement = CGRect(x: f.minX, y: f.minY, width: halfW, height: f.height)
                case .split(.top):
                    canSplit = halfH >= settings.minWindowHeight
                    child = CGRect(x: f.minX, y: f.minY, width: f.width, height: halfH)
                    complement = CGRect(x: f.minX, y: f.minY + halfH + g, width: f.width, height: halfH)
                case .split(.bottom):
                    canSplit = halfH >= settings.minWindowHeight
                    child = CGRect(x: f.minX, y: f.minY + halfH + g, width: f.width, height: halfH)
                    complement = CGRect(x: f.minX, y: f.minY, width: f.width, height: halfH)
                default:
                    continue
                }
                if canSplit {
                    return SnapCandidate(kind: kind, frame: child, neighborID: entry.windowID, neighborFrame: complement)
                }
            }
            // Interior of a tiled region (or too small to split further).
            let kind: SnapCandidate.Kind = draggedTiled ? .swap(entry.windowID) : .takeover(entry.windowID)
            return SnapCandidate(kind: kind, frame: f, neighborID: entry.windowID, neighborFrame: nil)
        }

        // 2b. The grid, unless its zone would land on an occupied tile. The
        //     dragged window does not occupy its old place any more: a zone
        //     there is available (its own tile may well be where it lands).
        let gridCand = gridCandidate(at: mouse, visible: visible, settings: settings)
        if let gridCand, !overlapsTiled(gridCand.frame, screenID: screenID,
                                        layout: layout, excluding: draggedID) {
            return gridCand
        }

        // 2c. Ad-hoc void zone: exactly fills the uncovered space beside a
        //     tiled window when the fixed grid cannot be used there.
        return voidCandidate(at: mouse, screenID: screenID, layout: layout,
                             visible: visible, excluding: draggedID,
                             settings: settings)
    }

    private static func overlapsTiled(_ frame: CGRect, screenID: CGDirectDisplayID,
                                      layout: SnapLayout,
                                      excluding draggedID: CGWindowID?) -> Bool {
        let probe = frame.insetBy(dx: 1, dy: 1)
        return layout.entries(on: screenID).contains {
            $0.windowID != draggedID && $0.frame.intersects(probe)
        }
    }

    /// Fill-screen + grid only (no tiled-window interactions) — used while
    /// edge-resizing a free window, where the zone only guides the edge.
    static func zoneOnly(at mouse: CGPoint, settings: Settings) -> SnapCandidate? {
        guard let screen = Geometry.screen(containing: mouse) else { return nil }
        let visible = Geometry.toCG(screen.visibleFrame)
        if let fill = fillCandidate(at: mouse, visible: visible, settings: settings) {
            return fill
        }
        return gridCandidate(at: mouse, visible: visible, settings: settings)
    }

    private static func fillCandidate(at mouse: CGPoint, visible: CGRect, settings: Settings) -> SnapCandidate? {
        guard mouse.y < visible.minY + settings.topEdgeBand else { return nil }
        let frame = visible.insetBy(dx: settings.gap, dy: settings.gap)
        return SnapCandidate(kind: .fillScreen, frame: frame, neighborID: nil, neighborFrame: nil)
    }

    /// The void zone: the uncovered rectangle beside a tiled window, clipped to
    /// the work area, offered in three vertical variants — top half, bottom
    /// half, full height. Where the grid can't be used beside a wide tile, this
    /// fills the gap exactly.
    private static func voidCandidate(at mouse: CGPoint, screenID: CGDirectDisplayID,
                                      layout: SnapLayout, visible: CGRect,
                                      excluding draggedID: CGWindowID?,
                                      settings: Settings) -> SnapCandidate? {
        let rects = voids(screenID: screenID, layout: layout, visible: visible,
                          excluding: draggedID, settings: settings)
        // Pick the largest void containing the cursor.
        guard let full = rects.filter({ $0.contains(mouse) })
            .max(by: { $0.width * $0.height < $1.width * $1.height }) else { return nil }
        let g = settings.gap
        let work = visible.insetBy(dx: g, dy: g)
        let target = centerThirdPart(of: full, work: work, gap: g) ?? full
        let fy = (mouse.y - full.minY) / full.height
        let height: SnapCandidate.Kind.Height = fy < 0.35 ? .top : fy > 0.65 ? .bottom : .full
        return SnapCandidate(kind: .void(height),
                             frame: voidFrame(target, height: height, gap: g),
                             neighborID: nil, neighborFrame: nil)
    }

    /// The three variants of every void, for the zone-map overlay. A wide
    /// remainder is shown as the centre third, matching what the cursor picks.
    static func voidZones(screenID: CGDirectDisplayID, layout: SnapLayout,
                          visible: CGRect, excluding draggedID: CGWindowID? = nil,
                          settings: Settings) -> [CGRect] {
        let g = settings.gap
        let work = visible.insetBy(dx: g, dy: g)
        return voids(screenID: screenID, layout: layout, visible: visible,
                     excluding: draggedID, settings: settings)
            .flatMap { rect in
                let target = centerThirdPart(of: rect, work: work, gap: g) ?? rect
                return [SnapCandidate.Kind.Height.full, .top, .bottom]
                    .map { voidFrame(target, height: $0, gap: g) }
            }
    }

    /// Raw uncovered rectangles beside tiled windows (no height variants):
    /// those that border at least one tiled window along a seam, staying
    /// within that window's extent along the seam. Cached by the layout.
    /// `excluding` is the window being dragged: it no longer occupies its
    /// registered frame, so it must not block a zone.
    static func voids(screenID: CGDirectDisplayID, layout: SnapLayout,
                      visible: CGRect, excluding draggedID: CGWindowID? = nil,
                      settings: Settings) -> [CGRect] {
        layout.voids(on: screenID, gap: settings.gap, visible: visible,
                     excluding: draggedID) {
            searchVoidRects(screenID: screenID, layout: layout, visible: visible,
                            excluding: draggedID, settings: settings)
        }
    }

    /// The middle third column of the work area, with the grid's gap model.
    private static func centerThird(work: CGRect, gap g: CGFloat) -> CGRect {
        CGRect(x: work.minX + work.width / 3 + g / 2,
               y: work.minY,
               width: work.width / 3 - g,
               height: work.height)
    }

    /// A two-thirds remainder beside a one-third tile is the centre third plus
    /// the outer third, and the outer third is already a grid zone. Narrow the
    /// void to the centre third so the gap next to a side tile can be filled
    /// instead of the wide 2/3 swallowing it.
    private static func centerThirdPart(of void: CGRect, work: CGRect,
                                        gap g: CGFloat) -> CGRect? {
        let center = centerThird(work: work, gap: g)
        let twoThirdsWidth = 2 * work.width / 3 - g / 2
        guard abs(void.width - twoThirdsWidth) <= 2 else { return nil }
        let clipped = void.intersection(center)
        guard abs(clipped.width - center.width) <= 2 else { return nil }
        return clipped
    }

    private static func voidFrame(_ full: CGRect, height: SnapCandidate.Kind.Height,
                                  gap g: CGFloat) -> CGRect {
        var frame = full
        let h = max(full.height / 2 - g / 2, 1)
        switch height {
        case .full:
            break
        case .top:
            frame.size.height = h
        case .bottom:
            frame.origin.y = full.maxY - h
            frame.size.height = h
        }
        return frame
    }

    /// The search behind `voids`: a maximal-rectangle search over uncovered strips.
    private static func searchVoidRects(screenID: CGDirectDisplayID, layout: SnapLayout,
                                        visible: CGRect, excluding draggedID: CGWindowID?,
                                        settings: Settings) -> [CGRect] {
        let g = settings.gap
        let work = visible.insetBy(dx: g, dy: g)
        guard work.width > 0, work.height > 0 else { return [] }
        let windows = layout.entries(on: screenID)
            .filter { $0.windowID != draggedID }
        guard !windows.isEmpty else { return [] }
        let minW = max(settings.minWindowWidth, work.width * 0.08)
        let minH = max(settings.minWindowHeight, work.height * 0.08)

        // Candidate edges: work bounds plus every window edge, offset by a full
        // gap — committed tile frames already carry their half-gap, so the void
        // must leave the other half to make a complete gap between windows.
        var xs: Set<CGFloat> = [work.minX, work.maxX]
        var ys: Set<CGFloat> = [work.minY, work.maxY]
        // Along a seam a void ends level with the tile, so the tile's own
        // edges are candidates too.
        for e in windows {
            xs.insert(e.frame.minX - g); xs.insert(e.frame.maxX + g)
            ys.insert(e.frame.minY - g); ys.insert(e.frame.maxY + g)
            xs.insert(e.frame.minX); xs.insert(e.frame.maxX)
            ys.insert(e.frame.minY); ys.insert(e.frame.maxY)
        }
        let xEdges = xs.filter { $0 >= work.minX - 0.5 && $0 <= work.maxX + 0.5 }.sorted()
        let yEdges = ys.filter { $0 >= work.minY - 0.5 && $0 <= work.maxY + 0.5 }.sorted()

        // A void keeps the full gap from every tile.
        let clearance = max(g - 0.5, 0)
        func overlapped(_ r: CGRect) -> Bool {
            windows.contains { $0.frame.insetBy(dx: -clearance, dy: -clearance).intersects(r) }
        }
        // The rect must be a filler *alongside* a window: it shares a seam with
        // the window and stays within that window's extent along the seam.
        // This rejects accidental full-width bands above/below groups of tiles.
        func fillsGapBeside(_ r: CGRect) -> Bool {
            windows.contains { e in
                let f = e.frame
                let tol: CGFloat = 2
                let vSeam = abs(r.maxX - (f.minX - g)) <= tol || abs(r.minX - (f.maxX + g)) <= tol
                let vInside = r.minY >= f.minY - tol && r.maxY <= f.maxY + tol
                let hSeam = abs(r.maxY - (f.minY - g)) <= tol || abs(r.minY - (f.maxY + g)) <= tol
                let hInside = r.minX >= f.minX - tol && r.maxX <= f.maxX + tol
                return (vSeam && vInside) || (hSeam && hInside)
            }
        }

        var rects: [CGRect] = []
        for i in 0..<(xEdges.count - 1) {
            for j in (i + 1)..<xEdges.count {
                let x0 = xEdges[i], x1 = xEdges[j]
                guard x1 - x0 >= minW else { continue }
                for k in 0..<(yEdges.count - 1) {
                    for l in (k + 1)..<yEdges.count {
                        let y0 = yEdges[k], y1 = yEdges[l]
                        guard y1 - y0 >= minH else { continue }
                        let r = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
                        guard !overlapped(r), fillsGapBeside(r) else { continue }
                        rects.append(r)
                    }
                }
            }
        }
        // Keep only maximal voids so overlapping sub-rectangles are not duplicated.
        return rects.filter { r in !rects.contains { $0 != r && $0.contains(r) } }
    }

    private static func gridCandidate(at mouse: CGPoint, visible: CGRect, settings: Settings) -> SnapCandidate? {
        // Same point always maps to the same zone, regardless of grab point or
        // drag history. Horizontal: distance from the nearer side edge picks
        // the width (0–24% → 1/3, 24–36% → 1/2, 36–50% → 2/3), mirrored.
        // Vertical: top 35% → top half, bottom 35% → bottom half, else full.
        let g = settings.gap
        let work = visible.insetBy(dx: g, dy: g)
        guard work.width > 0, work.height > 0 else { return nil }
        let fx = (mouse.x - work.minX) / work.width
        let fy = (mouse.y - work.minY) / work.height

        let d = min(fx, 1 - fx)
        let width: SnapCandidate.Kind.Width = d < 0.24 ? .third : d < 0.36 ? .half : .twoThirds
        let side: SnapCandidate.Kind.Side = fx < 0.5 ? .left : .right
        let height: SnapCandidate.Kind.Height = fy < 0.35 ? .top : fy > 0.65 ? .bottom : .full

        let f: CGFloat = width == .third ? 1 / 3 : width == .half ? 1 / 2 : 2 / 3
        let frame = gridFrame(work: work, gap: g, fraction: f, right: side == .right, height: height)
        return SnapCandidate(kind: .grid(side: side, width: width, height: height),
                             frame: frame, neighborID: nil, neighborFrame: nil)
    }
}
