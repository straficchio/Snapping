import AppKit

/// A 2 pt outline, set 2 pt clear of a centered window, following the
/// system's rounded window corners. Drawn with four thin click-through panels per window: a
/// window-sized transparent panel would make WindowServer compose it on every
/// cursor move, the same cost the tiny dot panels avoid.
final class CenteredBorder {
    private static let lineWidth: CGFloat = 2
    /// Clear space between the window edge and the outline.
    private static let gap: CGFloat = 2
    /// Room for the gap, the stroke and antialiasing.
    private static let margin: CGFloat = gap + lineWidth + 1

    /// Width of the outline.
    static var outlineWidth: CGFloat { lineWidth }
    /// Distance from the window edge to the stroke's centreline.
    static var outlineOffset: CGFloat { gap + lineWidth / 2 }

    private final class BorderView: NSView {
        /// The window frame in AppKit coordinates, global.
        var windowFrame: CGRect = .zero

        override func draw(_ dirtyRect: NSRect) {
            let width = CenteredBorder.lineWidth
            let offset = CenteredBorder.gap + width / 2
            let radius = Geometry.windowCornerRadius + offset
            guard windowFrame.width > 2 * radius, windowFrame.height > 2 * radius else { return }
            let origin = window?.frame.origin ?? .zero
            // The path is the stroke's centreline: 2 pt clear of the frame,
            // so a 2 pt gap shows between the window and the outline.
            let path = windowFrame.insetBy(dx: -offset, dy: -offset)
                .offsetBy(dx: -origin.x, dy: -origin.y)
            let outline = NSBezierPath(roundedRect: path, xRadius: radius, yRadius: radius)
            NSColor.windowBackgroundColor.setStroke()
            outline.lineWidth = width
            outline.stroke()
        }
    }

    private var panels: [CGWindowID: [NSPanel]] = [:]

    /// The four strips that cover the outline of `frame` (CG coordinates):
    /// top and bottom include the corner arcs, left and right the straight
    /// edges between them. They overlap slightly at the joins.
    static func segmentFrames(for frame: CGRect) -> [CGRect] {
        let m = margin
        let r = Geometry.windowCornerRadius
        let height = max(frame.height - 2 * r + 2 * m, 0)
        return [
            CGRect(x: frame.minX - m, y: frame.minY - m,
                   width: frame.width + 2 * m, height: r + 2 * m),
            CGRect(x: frame.minX - m, y: frame.maxY - r - m,
                   width: frame.width + 2 * m, height: r + 2 * m),
            CGRect(x: frame.minX - m, y: frame.minY + r - m,
                   width: 2 * m, height: height),
            CGRect(x: frame.maxX - m, y: frame.minY + r - m,
                   width: 2 * m, height: height),
        ]
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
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
        let view = BorderView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        view.autoresizingMask = [.width, .height]
        panel.contentView = view
        return panel
    }

    /// Show an outline for each centered window; others are hidden.
    func show(_ windows: [(id: CGWindowID, frame: CGRect)]) {
        let live = Set(windows.map(\.id))
        for (id, panels) in self.panels where !live.contains(id) {
            panels.forEach { $0.orderOut(nil) }
            self.panels.removeValue(forKey: id)
        }
        for item in windows {
            let panels: [NSPanel]
            if let existing = self.panels[item.id] {
                panels = existing
            } else {
                panels = (0..<4).map { _ in makePanel() }
                self.panels[item.id] = panels
            }
            let nsFrame = Geometry.toNS(item.frame)
            for (panel, cgSegment) in zip(panels, Self.segmentFrames(for: item.frame)) {
                let segment = Geometry.toNS(cgSegment)
                if panel.frame != segment {
                    panel.setFrame(segment, display: true)
                }
                if let view = panel.contentView as? BorderView,
                   view.windowFrame != nsFrame {
                    view.windowFrame = nsFrame
                    view.needsDisplay = true
                }
                if !panel.isVisible { panel.orderFrontRegardless() }
            }
        }
    }

    func hide() {
        for panels in self.panels.values {
            for panel in panels where panel.isVisible {
                panel.orderOut(nil)
            }
        }
        self.panels.removeAll()
    }
}
