import AppKit
import CoreGraphics

/// Task-switcher style Space chooser: hold the shortcut modifier and press the
/// recorded key to switch live through the display's Spaces. Releasing the
/// modifier dismisses the chooser and leaves the selected Space active.
final class SpaceChooserController {
    /// The chooser stays out of the way while a quick tap only switches.
    private static let appearanceDelay: TimeInterval = 0.3

    private let spaceSwitcher: SpaceSwitcher?
    private let overview = SpaceOverview()
    private let windows = WindowSystem()
    private let captureQueue = DispatchQueue(
        label: "app.snapping.space-chooser.capture", qos: .userInitiated)

    private var panel: SpaceChooserPanel?
    private var cards: [UInt64: SpaceChooserCardView] = [:]
    private var spaces: [MenuBarSpace] = []
    private var displayUUID: String?
    private var displayScreen: NSScreen?
    private var captions: [String: [UInt64: NSImage]] = [:]
    private var captureGeneration = 0
    private var selectionGeneration = 0
    private var selectedIndex: Int?
    private var movingWindowID: CGWindowID?
    private var movingPID: pid_t?
    private var showWorkItem: DispatchWorkItem?
    private(set) var isOpen = false

    /// Called after the chooser closed, so a switch made while it was open can
    /// finish what it deferred.
    var onEnd: (() -> Void)?

    init(spaceSwitcher: SpaceSwitcher?) {
        self.spaceSwitcher = spaceSwitcher
    }

    /// A shortcut press starts the chooser (and switches once); later presses
    /// advance. Returns true when the key belonged to the chooser.
    @discardableResult
    func keyDown(repeat: Bool, movingWindow: CGWindowID?, pid: pid_t?) -> Bool {
        if isOpen {
            if let movingWindow {
                movingWindowID = movingWindow
                movingPID = pid
            }
            return advance()
        }
        movingWindowID = movingWindow
        movingPID = pid
        return begin()
    }

    /// The key-up itself does not change the selection; keep consuming it while
    /// the chooser is open.
    func keyUp() -> Bool {
        isOpen
    }

    func end() {
        guard isOpen || panel != nil else { return }
        showWorkItem?.cancel()
        showWorkItem = nil
        raiseMovingWindow()
        isOpen = false
        captureGeneration += 1
        panel?.orderOut(nil)
        panel = nil
        cards.removeAll()
        spaces = []
        selectedIndex = nil
        displayUUID = nil
        displayScreen = nil
        movingWindowID = nil
        movingPID = nil
        onEnd?()
    }

    /// Called when the mouse button of a dragged window is released while the
    /// chooser is still open: keep the dropped window in front.
    func bringMovingWindowForward() {
        raiseMovingWindow()
    }

    private func begin() -> Bool {
        guard let spaceSwitcher,
              let (group, screen) = displayUnderMouse()
        else { return false }
        displayUUID = group.displayUUID
        displayScreen = screen
        spaces = group.spaces
        guard spaceSwitcher.cycle(movingWindow: movingWindowID,
                                  onDisplay: group.displayUUID) else {
            end()
            return false
        }
        // Switch immediately, but leave the strip hidden for a moment. A tap
        // that ends before the delay is just a Space switch, with no flicker.
        isOpen = true
        refreshSelection()
        schedulePanel(for: group, on: screen)
        return true
    }

    private func schedulePanel(for group: MenuBarSpaceGroup, on screen: NSScreen) {
        showWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.isOpen, self.panel == nil,
                  self.displayUUID == group.displayUUID else { return }
            self.showWorkItem = nil
            self.showPanel(for: group, on: screen)
            self.refreshSelection()
            self.startCapture(for: group)
        }
        showWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.appearanceDelay,
                                      execute: item)
    }

    private func advance() -> Bool {
        guard isOpen, let spaceSwitcher, let displayUUID, !spaces.isEmpty else {
            return false
        }
        let next = ((selectedIndex ?? -1) + 1) % spaces.count
        selectedIndex = next
        applySelection()
        _ = spaceSwitcher.cycle(movingWindow: movingWindowID,
                                onDisplay: displayUUID)
        raiseMovingWindow()
        scheduleSelectionRefresh()
        return true
    }

    /// Move the chooser selection. Mouse selection also switches the live
    /// Space; the click only needs to dismiss the chooser.
    private func select(index: Int, live: Bool, force: Bool = false) {
        guard spaces.indices.contains(index) else { return }
        let changed = selectedIndex != index
        selectedIndex = index
        applySelection()
        selectionGeneration += 1
        // A click must commit even when the cached selection already names
        // this card, but a card that is genuinely current needs no switch.
        if live, changed || force, !spaces[index].isCurrent,
           let spaceSwitcher, let displayUUID {
            _ = spaceSwitcher.switchTo(spaces[index].id, onDisplay: displayUUID,
                                       movingWindow: movingWindowID)
            raiseMovingWindow()
        }
        scheduleSelectionRefresh()
    }

    private func commit(index: Int) {
        select(index: index, live: true, force: true)
        end()
    }

    private func raiseMovingWindow() {
        guard let windowID = movingWindowID, let pid = movingPID else { return }
        for delay: TimeInterval in [0.08, 0.35] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.windows.bringToFront(pid: pid, windowID: windowID)
            }
        }
    }

    private func scheduleSelectionRefresh() {
        selectionGeneration += 1
        let generation = selectionGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.selectionGeneration == generation else { return }
            self.refreshSelection()
        }
    }

    private func applySelection() {
        guard let selectedIndex, spaces.indices.contains(selectedIndex) else {
            for card in cards.values { card.selected = false }
            return
        }
        let selected = spaces[selectedIndex].id
        for (id, card) in cards { card.selected = id == selected }
    }

    private func displayUnderMouse() -> (MenuBarSpaceGroup, NSScreen)? {
        let point = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) })
                ?? NSScreen.main ?? NSScreen.screens.first,
              let uuid = screenUUID(screen),
              let groups = overview?.groups(),
              let group = groups.first(where: { $0.displayUUID == uuid }),
              !group.spaces.isEmpty
        else { return nil }
        return (group, screen)
    }

    private func screenUUID(_ screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[
            NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { return nil }
        let id = CGDirectDisplayID(number.uint32Value)
        guard let ref = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue()
        else { return nil }
        return CFUUIDCreateString(nil, ref) as String?
    }

    private func refreshSelection() {
        guard let displayUUID, let groups = overview?.groups(),
              let group = groups.first(where: { $0.displayUUID == displayUUID })
        else { return }
        spaces = group.spaces
        if let current = group.spaces.firstIndex(where: \.isCurrent) {
            selectedIndex = current
        }
        applySelection()
    }

    // MARK: Panel

    private func showPanel(for group: MenuBarSpaceGroup, on screen: NSScreen) {
        let count = max(group.spaces.count, 1)
        let available = screen.frame.width - 80
        let spacing: CGFloat = 12
        let outer = SpaceChooserCardView.outerPadding
        let cardWidth = min(190, max(86,
            (available - CGFloat(count - 1) * spacing - 36
                - CGFloat(count) * outer * 2) / CGFloat(count)))
        let cardHeight = cardWidth * 0.66 + 28
        let viewWidth = cardWidth + outer * 2
        let viewHeight = cardHeight + outer * 2
        let panelSize = NSSize(
            width: CGFloat(count) * viewWidth
                + CGFloat(count - 1) * spacing + 36,
            height: viewHeight + 36)

        let panel = SpaceChooserPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.borderless], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.sharingType = .none
        panel.ignoresMouseEvents = false
        panel.acceptsMouseMovedEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let blur = NSVisualEffectView(frame: NSRect(origin: .zero, size: panelSize))
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 22
        blur.layer?.masksToBounds = true

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        blur.addSubview(stack)

        cards.removeAll()
        let cache = captions[group.displayUUID ?? ""] ?? [:]
        for (index, space) in group.spaces.enumerated() {
            let card = SpaceChooserCardView(
                image: cache[space.id], number: space.number)
            card.translatesAutoresizingMaskIntoConstraints = false
            card.widthAnchor.constraint(equalToConstant: viewWidth).isActive = true
            card.heightAnchor.constraint(equalToConstant: viewHeight).isActive = true
            card.onHover = { [weak self] in self?.select(index: index, live: true) }
            card.onClick = { [weak self] in self?.commit(index: index) }
            cards[space.id] = card
            stack.addArrangedSubview(card)
        }

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: blur.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: blur.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: blur.leadingAnchor,
                                           constant: 18),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: blur.trailingAnchor,
                                            constant: -18),
        ])
        panel.contentView = blur
        let origin = NSPoint(
            x: screen.frame.midX - panelSize.width / 2,
            y: screen.frame.midY - panelSize.height / 2)
        panel.setFrameOrigin(origin)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
    }

    private func startCapture(for group: MenuBarSpaceGroup) {
        captureGeneration += 1
        let generation = captureGeneration
        let uuid = group.displayUUID ?? ""
        let spaces = group.spaces
        captureQueue.async { [weak self] in
            for space in spaces {
                let cgImage = SpaceCapture.thumbnail(for: space.id)
                DispatchQueue.main.async {
                    guard let self, self.isOpen,
                          self.captureGeneration == generation,
                          let cgImage else { return }
                    let image = NSImage(
                        cgImage: cgImage,
                        size: NSSize(width: cgImage.width, height: cgImage.height))
                    self.captions[uuid, default: [:]][space.id] = image
                    self.cards[space.id]?.image = image
                }
            }
        }
    }
}

private final class SpaceChooserPanel: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class SpaceChooserCardView: NSView {
    static let outerPadding: CGFloat = 3

    var image: NSImage? {
        didSet { needsDisplay = true }
    }
    var selected = false {
        didSet { needsDisplay = true }
    }
    var onHover: (() -> Void)?
    var onClick: (() -> Void)?
    private let number: Int
    private var trackingArea: NSTrackingArea?

    init(image: NSImage?, number: Int) {
        self.image = image
        self.number = number
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // Only real movement selects a card. A strip that appears under a
    // stationary pointer must not steal the selection from the live Space.
    override func mouseMoved(with event: NSEvent) { onHover?() }
    override func mouseUp(with event: NSEvent) { onClick?() }

    private var contentRect: NSRect {
        bounds.insetBy(dx: Self.outerPadding, dy: Self.outerPadding)
    }

    private var imageRect: NSRect {
        let content = contentRect
        return NSRect(x: content.minX + 4, y: content.minY + 22,
                      width: content.width - 8, height: content.height - 28)
    }

    override func draw(_ dirtyRect: NSRect) {
        let content = contentRect
        NSColor(calibratedWhite: 0.10, alpha: 0.92).setFill()
        NSBezierPath(roundedRect: content, xRadius: 10, yRadius: 10).fill()

        if let image {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: imageRect, xRadius: 7, yRadius: 7).addClip()
            let scale = max(imageRect.width / image.size.width,
                            imageRect.height / image.size.height)
            let drawRect = NSRect(
                x: imageRect.midX - image.size.width * scale / 2,
                y: imageRect.midY - image.size.height * scale / 2,
                width: image.size.width * scale,
                height: image.size.height * scale)
            image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            NSColor(calibratedWhite: 0.16, alpha: 1).setFill()
            NSBezierPath(roundedRect: imageRect, xRadius: 7, yRadius: 7).fill()
            let text = "No snapshot" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: (bounds.width - size.width) / 2,
                                  y: imageRect.midY - 7),
                      withAttributes: attributes)
        }

        let label = "Desktop \(number)" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let size = label.size(withAttributes: attributes)
        label.draw(at: NSPoint(x: content.midX - size.width / 2,
                               y: content.minY + 6),
                   withAttributes: attributes)

        let bezel = NSBezierPath(roundedRect: content.insetBy(dx: 0.5, dy: 0.5),
                                 xRadius: 9, yRadius: 9)
        NSColor(calibratedWhite: 0.28, alpha: 0.8).setStroke()
        bezel.lineWidth = 1
        bezel.stroke()

        if selected {
            let lineWidth: CGFloat = 6
            let highlight = NSBezierPath(roundedRect: content,
                                         xRadius: 9, yRadius: 9)
            NSColor.controlAccentColor.setStroke()
            highlight.lineWidth = lineWidth
            highlight.stroke()
        }
    }
}
