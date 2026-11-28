import AppKit

/// Custom menu row for "Snapping Active": checkbox-style state, title, and a
/// right-aligned gray hint (modifier symbols + mouse glyph) that mimics the
/// system key-equivalent slot, which cannot render an image.
final class SnappingActiveMenuItemView: NSView {
    var checked: Bool = true { didSet { needsDisplay = true } }
    var modifierSymbols: String = "⌘" { didSet { needsDisplay = true } }
    var onToggle: (() -> Void)?

    override var isFlipped: Bool { true }
    // Width of the standard menu row: wide enough for the longest title and
    // the shortcut column, so the hint aligns with the other key equivalents.
    override var intrinsicContentSize: NSSize { NSSize(width: 380, height: 22) }

    override func draw(_ dirtyRect: NSRect) {
        let highlighted = enclosingMenuItem?.isHighlighted ?? false
        let titleColor: NSColor = highlighted ? .alternateSelectedControlTextColor : .labelColor
        let hintColor: NSColor = highlighted ? .alternateSelectedControlTextColor : .tertiaryLabelColor
        let mouseColor: NSColor = highlighted ? .alternateSelectedControlTextColor : .secondaryLabelColor

        if checked, let check = symbol("checkmark", pointSize: 12, weight: .semibold, color: titleColor) {
            let size = check.size
            check.draw(in: NSRect(x: 9, y: (bounds.height - size.height) / 2,
                                  width: size.width, height: size.height))
        }

        let title = "Snapping Active" as NSString
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.menuFont(ofSize: 0),
            .foregroundColor: titleColor,
        ]
        let titleSize = title.size(withAttributes: titleAttrs)
        title.draw(at: NSPoint(x: 28, y: (bounds.height - titleSize.height) / 2),
                   withAttributes: titleAttrs)

        var x = bounds.width - 15
        if let mouse = symbol("computermouse.fill", pointSize: 13, weight: .regular, color: mouseColor)
            ?? symbol("computermouse", pointSize: 13, weight: .regular, color: mouseColor) {
            let size = mouse.size
            x -= size.width
            mouse.draw(in: NSRect(x: x, y: (bounds.height - size.height) / 2,
                                  width: size.width, height: size.height))
            x -= 2
        }
        let hintAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.menuFont(ofSize: 0),
            .foregroundColor: hintColor,
        ]
        let hint = modifierSymbols as NSString
        let hintSize = hint.size(withAttributes: hintAttrs)
        x -= hintSize.width
        hint.draw(at: NSPoint(x: x, y: (bounds.height - hintSize.height) / 2),
                  withAttributes: hintAttrs)
    }

    private func symbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight,
                        color: NSColor) -> NSImage? {
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return image.withSymbolConfiguration(config) ?? image
    }

    override func mouseUp(with event: NSEvent) {
        onToggle?()
        enclosingMenuItem?.menu?.cancelTracking()
    }
}
