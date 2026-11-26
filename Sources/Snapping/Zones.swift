import AppKit

/// A snap target computed during a modifier-drag.
struct SnapCandidate: Equatable {
    enum Kind: Equatable {
        case fillScreen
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
/// - A grid of 18 targets: widths {1/3, 1/2, 2/3} × {left, right} ×
///   {top half, bottom half, full height}.
/// - Menu bar / top 50 pt → fill screen.
/// - Hovering an already-tiled window's region → split it (quarters etc.).
///
/// Gap model: the work area is inset by the full gap at screen edges; at every
/// internal grid line each window leaves *half* the gap, so two neighbors end
/// up separated by exactly one gap.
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
            let w = f * work.width - g / 2
            let hHalf = work.height / 2 - g / 2
            for side in [0, 1] {
                let x = side == 0 ? work.minX : work.maxX - f * work.width + g / 2
                zones.append(CGRect(x: x, y: work.minY, width: w, height: work.height))
                zones.append(CGRect(x: x, y: work.minY, width: w, height: hHalf))
                zones.append(CGRect(x: x, y: work.maxY - hHalf, width: w, height: hHalf))
            }
        }
        return zones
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
        for entry in layout.entries(on: screenID) where entry.windowID != draggedID {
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
                switch kind {
                case .split(.left):
                    child = CGRect(x: f.minX, y: f.minY, width: halfW, height: f.height)
                    complement = CGRect(x: f.minX + halfW + g, y: f.minY, width: halfW, height: f.height)
                case .split(.right):
                    child = CGRect(x: f.minX + halfW + g, y: f.minY, width: halfW, height: f.height)
                    complement = CGRect(x: f.minX, y: f.minY, width: halfW, height: f.height)
                case .split(.top):
                    child = CGRect(x: f.minX, y: f.minY, width: f.width, height: halfH)
                    complement = CGRect(x: f.minX, y: f.minY + halfH + g, width: f.width, height: halfH)
                case .split(.bottom):
                    child = CGRect(x: f.minX, y: f.minY + halfH + g, width: f.width, height: halfH)
                    complement = CGRect(x: f.minX, y: f.minY, width: f.width, height: halfH)
                default:
                    continue
                }
                return SnapCandidate(kind: kind, frame: child, neighborID: entry.windowID, neighborFrame: complement)
            }
            // Interior of a tiled region.
            let kind: SnapCandidate.Kind = draggedTiled ? .swap(entry.windowID) : .takeover(entry.windowID)
            return SnapCandidate(kind: kind, frame: f, neighborID: entry.windowID, neighborFrame: nil)
        }

        // 3. The 18-zone grid, selected purely by cursor position.
        return gridCandidate(at: mouse, visible: visible, settings: settings)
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
        guard settings.topFillEnabled, mouse.y < visible.minY + settings.topEdgeBand else { return nil }
        let frame = visible.insetBy(dx: settings.gap, dy: settings.gap)
        return SnapCandidate(kind: .fillScreen, frame: frame, neighborID: nil, neighborFrame: nil)
    }

    private static func gridCandidate(at mouse: CGPoint, visible: CGRect, settings: Settings) -> SnapCandidate? {
        // Same point always maps to the same zone, regardless of grab point or
        // drag history. Horizontal: distance from the nearer side edge picks
        // the width (0–24% → 1/3, 24–36% → 1/2, 36–50% → 2/3), mirrored.
        // Vertical: top 35% → top half, bottom 35% → bottom half, else full.
        guard settings.sideTileEnabled else { return nil }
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
        let w = f * work.width - g / 2
        let x = side == .left ? work.minX : work.maxX - f * work.width + g / 2
        let frame: CGRect
        switch height {
        case .full:
            frame = CGRect(x: x, y: work.minY, width: w, height: work.height)
        case .top:
            frame = CGRect(x: x, y: work.minY, width: w, height: work.height / 2 - g / 2)
        case .bottom:
            let h = work.height / 2 - g / 2
            frame = CGRect(x: x, y: work.maxY - h, width: w, height: h)
        }
        return SnapCandidate(kind: .grid(side: side, width: width, height: height),
                             frame: frame, neighborID: nil, neighborFrame: nil)
    }
}