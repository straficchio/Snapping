import AppKit

/// A small dot at the top-left corner of every tiled window, so that what the
/// registry considers tiled is visible at a glance. One transparent,
/// click-through panel per display; the dot sits in the clear area left by the
/// window's rounded corner.
final class TilingIndicator {
    /// Radius of the dot in points.
    static let dotRadius: CGFloat = 2
    /// How far the dot's centre sits from the window's corner. Small enough
    /// that the dot sits outside the rounded frame, in the clear corner.
    static let cornerInset: CGFloat = 2

    /// The point a dot is centred on for a window frame (CG coordinates).
    static func dotCenter(for frame: CGRect) -> CGPoint {
        CGPoint(x: frame.minX + cornerInset, y: frame.minY + cornerInset)
    }

    private var panels: [CGDirectDisplayID: NSPanel] = [:]

    private final class MarkView: NSView {
        /// Dots in CG coordinates, global.
        var centers: [CGPoint] = []

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            let origin = window?.frame.origin ?? .zero
            let radius = TilingIndicator.dotRadius
            // Same colour as the window frame, so the dot reads as part of it
            // rather than an accent badge.
            ctx.setFillColor(NSColor.windowBackgroundColor.withAlphaComponent(0.95).cgColor)
            for center in centers {
                let square = CGRect(x: center.x - radius, y: center.y - radius,
                                    width: radius * 2, height: radius * 2)
                let local = Geometry.toNS(square).offsetBy(dx: -origin.x, dy: -origin.y)
                guard local.width > 0, local.height > 0,
                      local.minX.isFinite, local.minY.isFinite else { continue }
                ctx.fillEllipse(in: local)
            }
        }
    }

    func show(_ centers: [CGPoint]) {
        let screens = NSScreen.screens
        let liveIDs = Set(screens.map(Geometry.screenNumber(of:)))
        for id in panels.keys where !liveIDs.contains(id) {
            panels[id]?.orderOut(nil)
            panels.removeValue(forKey: id)
        }
        guard !centers.isEmpty else {
            hide()
            return
        }
        for screen in screens {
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
                let view = MarkView(frame: NSRect(origin: .zero, size: screen.frame.size))
                view.autoresizingMask = [.width, .height]
                panel.contentView = view
                panels[id] = panel
            }
            if panel.frame != screen.frame {
                panel.setFrame(screen.frame, display: false)
            }
            guard let view = panel.contentView as? MarkView else { continue }
            view.centers = centers
            view.needsDisplay = true
            if !panel.isVisible { panel.orderFrontRegardless() }
        }
    }

    func hide() {
        for panel in panels.values where panel.isVisible {
            panel.orderOut(nil)
        }
    }
}
