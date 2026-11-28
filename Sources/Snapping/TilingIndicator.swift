import AppKit

/// A small dot at the top-left corner of every tiled window, so that what the
/// registry considers tiled is visible at a glance. One tiny click-through
/// panel per dot, sized to the dot: a screen-sized transparent overlay would
/// make the WindowServer composite the whole screen whenever the cursor moves.
final class TilingIndicator {
    /// Radius of the dot in points.
    static let dotRadius: CGFloat = 2
    /// How far the dot's centre sits from the window's corner. Small enough
    /// that the dot sits outside the rounded frame, in the clear corner.
    static let cornerInset: CGFloat = 2
    /// Panel size: the dot's diameter plus a point of clear space around it.
    private static let panelSize = dotRadius * 2 + 2

    /// The point a dot is centred on for a window frame (CG coordinates).
    static func dotCenter(for frame: CGRect) -> CGPoint {
        CGPoint(x: frame.minX + cornerInset, y: frame.minY + cornerInset)
    }

    private var panels: [CGWindowID: NSPanel] = [:]

    private final class MarkView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let inset = (bounds.width - TilingIndicator.dotRadius * 2) / 2
            let dot = bounds.insetBy(dx: inset, dy: inset)
            NSColor.windowBackgroundColor.withAlphaComponent(0.95).setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
    }

    private func makePanel() -> NSPanel {
        let size = Self.panelSize
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: size, height: size),
                            styleMask: [.borderless, .nonactivatingPanel],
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
        panel.contentView = MarkView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        return panel
    }

    /// Show a dot for each mark; any other dot is hidden and released.
    func show(_ marks: [(id: CGWindowID, center: CGPoint)]) {
        let live = Set(marks.map(\.id))
        for (id, panel) in panels where !live.contains(id) {
            if panel.isVisible { panel.orderOut(nil) }
            panels.removeValue(forKey: id)
        }
        guard !marks.isEmpty else { return }
        let half = Self.panelSize / 2
        for mark in marks {
            let panel: NSPanel
            if let existing = panels[mark.id] {
                panel = existing
            } else {
                panel = makePanel()
                panels[mark.id] = panel
            }
            let point = Geometry.toNS(CGRect(origin: mark.center, size: .zero))
            let frame = NSRect(x: point.minX - half, y: point.minY - half,
                               width: Self.panelSize, height: Self.panelSize)
            if panel.frame != frame {
                panel.setFrame(frame, display: true)
            }
            if !panel.isVisible { panel.orderFrontRegardless() }
        }
    }

    func hide() {
        for panel in panels.values where panel.isVisible {
            panel.orderOut(nil)
        }
        panels.removeAll()
    }
}
