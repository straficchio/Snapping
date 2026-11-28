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
                let origin = window?.frame.origin ?? .zero
                let local = ns.offsetBy(dx: -origin.x, dy: -origin.y)
                // CGPath requires a finite rect and a radius that fits inside it.
                guard local.width > 0, local.height > 0,
                      local.width.isFinite, local.height.isFinite,
                      local.minX.isFinite, local.minY.isFinite else { continue }
                let radius = min(10, local.width / 2, local.height / 2)
                let path = CGPath(roundedRect: local, cornerWidth: radius, cornerHeight: radius, transform: nil)
                ctx.addPath(path)
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
                ctx.setLineWidth(1)
                ctx.strokePath()
                ctx.addPath(path)
                ctx.setFillColor(NSColor.white.withAlphaComponent(0.035).cgColor)
                ctx.fillPath()
            }
        }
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
            view.autoresizingMask = [.width, .height]
            panel.contentView = view
            panels[id] = panel
        }
        // The display may have moved or changed size since the panel was made.
        if panel.frame != screen.frame {
            panel.setFrame(screen.frame, display: false)
        }
        guard let view = panel.contentView as? MapView else { return }
        let work = Geometry.toCG(screen.visibleFrame).insetBy(dx: Settings.shared.gap, dy: Settings.shared.gap)
        let newZones = Zones.gridZones(work: work, gap: Settings.shared.gap) + extraZones
        if view.zones != newZones {
            view.zones = newZones
            view.needsDisplay = true
        }
        if !panel.isVisible {
            panel.order(.below, relativeTo: Int(belowWindowID))
            if !panel.isVisible { panel.orderFrontRegardless() }
        }
    }

    func hide() {
        for panel in panels.values {
            if panel.isVisible { panel.orderOut(nil) }
        }
        panels.removeAll()
    }
}
