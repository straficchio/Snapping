import AppKit

/// Full-screen transparent overlay drawing every snap target as a faint
/// rounded outline while a modifier-drag is active. The active target is
/// highlighted by the separate PreviewHUD panel.
final class ZoneMapOverlay {
    private var panels: [CGDirectDisplayID: NSPanel] = [:]

    private final class MapView: NSView {
        var zones: [CGRect] = []   // CG coordinates, global

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            for zone in zones {
                let ns = Geometry.toNS(zone)
                let local = ns.offsetBy(dx: -windowFrameOrigin.x, dy: -windowFrameOrigin.y)
                let path = CGPath(roundedRect: local, cornerWidth: 10, cornerHeight: 10, transform: nil)
                ctx.addPath(path)
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
                ctx.setLineWidth(1)
                ctx.strokePath()
                ctx.addPath(path)
                ctx.setFillColor(NSColor.white.withAlphaComponent(0.035).cgColor)
                ctx.fillPath()
            }
        }

        var windowFrameOrigin: CGPoint = .zero
    }

    func show(on screen: NSScreen, belowWindowID: CGWindowID, extraZones: [CGRect] = []) {
        let id = Geometry.screenNumber(of: screen)
        let panel: NSPanel
        if let existing = panels[id] {
            panel = existing
        } else {
            panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            panel.isReleasedWhenClosed = false
            let view = MapView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.windowFrameOrigin = screen.frame.origin
            panel.contentView = view
            panels[id] = panel
        }
        guard let view = panel.contentView as? MapView else { return }
        let work = Geometry.toCG(screen.visibleFrame).insetBy(dx: Settings.shared.gap, dy: Settings.shared.gap)
        view.zones = Zones.gridZones(work: work, gap: Settings.shared.gap) + extraZones
        view.needsDisplay = true
        if !panel.isVisible {
            panel.order(.below, relativeTo: Int(belowWindowID))
            if !panel.isVisible { panel.orderFrontRegardless() }
        }
    }

    func hide() {
        for panel in panels.values where panel.isVisible {
            panel.orderOut(nil)
        }
    }
}