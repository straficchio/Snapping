import AppKit

/// Translucent rounded preview of the snap target: a non-activating
/// floating panel, ordered *below* the window being dragged, animated
/// between candidates.
final class PreviewHUD {
    private let panel: NSPanel
    private let effectView: NSVisualEffectView

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false

        effectView = NSVisualEffectView(frame: panel.contentView?.bounds ?? .zero)
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 12
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 1
        effectView.layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        effectView.autoresizingMask = [.width, .height]
        panel.contentView?.addSubview(effectView)
    }

    var isVisible: Bool { panel.isVisible }

    /// Show or move the HUD to a target frame (CG coordinates).
    func show(frame: CGRect, belowWindowID: CGWindowID, animated: Bool) {
        let nsFrame = Geometry.toNS(frame)
        if !panel.isVisible {
            panel.setFrame(nsFrame, display: true)
            // Keep the dragged window visible above its own preview,
            // Keep the dragged window visible above its own preview.
            panel.order(.below, relativeTo: Int(belowWindowID))
            if !panel.isVisible { panel.orderFrontRegardless() }
            return
        }
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.allowsImplicitAnimation = true
                panel.animator().setFrame(nsFrame, display: true)
            }
        } else {
            panel.setFrame(nsFrame, display: true)
        }
    }

    func hide() {
        panel.orderOut(nil)
    }
}