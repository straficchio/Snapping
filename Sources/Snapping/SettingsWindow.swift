import AppKit
import Carbon.HIToolbox
import ServiceManagement

/// Settings window, centered on screen each time it opens.
final class SettingsWindow {
    private let settings = Settings.shared
    private var window: NSWindow?
    /// Called after a shortcut changes so global hot keys can be re-registered.
    var shortcutsChanged: (() -> Void)?
    /// Called when a shortcut recorder starts/stops capturing keys.
    var recordingChanged: ((Bool) -> Void)?
    /// Called when the drag modifier changes.
    var modifierChanged: (() -> Void)?
    /// Called when the managed-window markers toggle changes.
    var marksChanged: (() -> Void)?
    /// Called when the display-set layout restore toggle changes.
    var displayLayoutChanged: (() -> Void)?
    /// Enabled only while adoption is on.
    private weak var adoptToleranceControl: NSPopUpButton?

    func show() {
        if window == nil { window = makeWindow() }
        guard let window else { return }
        NSApp.activate(ignoringOtherApps: true)
        center(window)
        window.makeKeyAndOrderFront(nil)
    }

    /// Renders the settings window (including its title bar) to a PNG.
    func snapshot(to path: String) {
        guard let window else { return }
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        let size = view.bounds.size
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.windowBackgroundColor.setFill()
            rect.fill()
            rep.draw(in: rect)
            return true
        }
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: path))
        snapLog("settings snapshot written to \(path)")
    }

    // MARK: Window

    private func center(_ window: NSWindow) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        let size = window.frame.size
        window.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2,
                                      y: visible.midY - size.height / 2))
    }

    private func makeWindow() -> NSWindow {
        let grid = NSGridView()
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.columnSpacing = 16
        grid.rowSpacing = 12

        // Launch at Login
        let launch = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleLaunch(_:)))
        launch.state = SMAppService.mainApp.status == .enabled ? .on : .off
        addRow(grid, "Launch at Login",
               tooltip: "Start Snapping automatically when you log in.",
               control: launch)

        // Drag modifier
        let modifier = ModifierRecorder()
        modifier.modifier = settings.modifier
        modifier.onChange = { [weak self] modifier in
            self?.settings.modifier = modifier
            self?.modifierChanged?()
        }
        addRow(grid, "Drag Modifier",
               tooltip: "Hold these keys while dragging a window to reveal the snap targets. Click, then press the keys to change them.",
               control: modifier)

        let strictModifier = NSButton(checkboxWithTitle: "", target: self,
                                      action: #selector(toggleStrictModifier(_:)))
        strictModifier.state = settings.strictModifierMatching ? .on : .off
        addRow(grid, "Strict Modifier Matching",
               tooltip: "Trigger snapping only when exactly these keys are held. Off: any combination that includes them triggers.",
               control: strictModifier)

        // Shortcuts
        let snapAll = ShortcutRecorder()
        let bring = ShortcutRecorder()
        snapAll.shortcut = settings.snapAllShortcut
        snapAll.onChange = { [weak self, weak bring] shortcut in
            guard let self else { return }
            self.settings.snapAllShortcut = shortcut
            if let shortcut, shortcut == self.settings.bringToCenterShortcut {
                self.settings.bringToCenterShortcut = nil
                bring?.shortcut = nil
            }
            self.shortcutsChanged?()
        }
        snapAll.onRecordingChanged = { [weak self] recording in self?.recordingChanged?(recording) }
        addRow(grid, "Snap All Windows Shortcut",
               tooltip: "Global shortcut that snaps every open window to its nearest zone.",
               control: snapAll)

        bring.shortcut = settings.bringToCenterShortcut
        bring.onChange = { [weak self, weak snapAll] shortcut in
            guard let self else { return }
            self.settings.bringToCenterShortcut = shortcut
            if let shortcut, shortcut == self.settings.snapAllShortcut {
                self.settings.snapAllShortcut = nil
                snapAll?.shortcut = nil
            }
            self.shortcutsChanged?()
        }
        bring.onRecordingChanged = { [weak self] recording in self?.recordingChanged?(recording) }
        addRow(grid, "Bring to Center Shortcut",
               tooltip: "Global shortcut that centers (or un-centers) the focused window.",
               control: bring)

        // Restore
        let restore = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleRestore(_:)))
        restore.state = settings.restoreOnUnsnap ? .on : .off
        addRow(grid, "Restore Size When Dragging Away",
               tooltip: "Dragging a snapped window away without the modifier returns it to its pre-snap size.",
               control: restore)

        // Display-set layout memory
        let restoreLayouts = NSButton(checkboxWithTitle: "", target: self,
                                      action: #selector(toggleDisplayLayouts(_:)))
        restoreLayouts.state = settings.restoreDisplayLayouts ? .on : .off
        addRow(grid, "Restore Layouts When Displays Return",
               tooltip: "Remember the tiled windows of each display arrangement and Space, and move them back when the same displays return. Same session only; other windows stay free.",
               control: restoreLayouts)

        // Zone map
        let zoneMap = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleZoneMap(_:)))
        zoneMap.state = settings.showZoneMap ? .on : .off
        addRow(grid, "Show Zone Map While Dragging",
               tooltip: "Outline every landing zone on screen while dragging.",
               control: zoneMap)

        // Tiled-window markers
        let marks = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleMarks(_:)))
        marks.state = settings.markTiledWindows ? .on : .off
        addRow(grid, "Mark Managed Windows",
               tooltip: "Show a dot on every tiled window and a 2 pt border set 2 pt clear of the centered one.",
               control: marks)

        // Adopt windows already on a zone
        let adopt = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleAdopt(_:)))
        adopt.state = settings.adoptWindows ? .on : .off
        addRow(grid, "Adopt Windows Already on a Zone",
               tooltip: "When Snapping starts, treat windows that are already sitting on a zone as tiled and align them to it.",
               control: adopt)

        let adoptTolerance = NSPopUpButton()
        for t in [2.0, 4.0, 8.0, 12.0, 20.0] {
            adoptTolerance.addItem(withTitle: "\(Int(t)) pt")
            adoptTolerance.lastItem?.representedObject = t
        }
        adoptTolerance.selectItem(withTitle: "\(Int(settings.adoptTolerance)) pt")
        adoptTolerance.target = self
        adoptTolerance.action = #selector(pickAdoptTolerance(_:))
        adoptTolerance.isEnabled = settings.adoptWindows
        addRow(grid, "Adoption Margin",
               tooltip: "How far a window may be from a zone's edges and still count as already on it.",
               control: adoptTolerance)
        self.adoptToleranceControl = adoptTolerance

        // Free-edge snapping
        let snapEdge = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleSnapEdge(_:)))
        snapEdge.state = settings.snapEdgeToZones ? .on : .off
        addRow(grid, "Snap Free Window Edges to Zones",
               tooltip: "While resizing an unsnapped window, make its edge jump to the nearest landing zone. Off leaves the app's native resize.",
               control: snapEdge)

        // Gap
        let gap = NSPopUpButton()
        for g in [0.0, 4.0, 8.0, 12.0, 16.0, 24.0] {
            gap.addItem(withTitle: "\(Int(g)) pt")
            gap.lastItem?.representedObject = g
        }
        gap.selectItem(withTitle: "\(Int(settings.gap)) pt")
        gap.target = self
        gap.action = #selector(pickGap(_:))
        addRow(grid, "Gap",
               tooltip: "Space between snapped windows and at screen edges.",
               control: gap)

        // Debug logging (off by default)
        let logging = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleLogging(_:)))
        logging.state = settings.debugLogging ? .on : .off
        addRow(grid, "Enable logging",
               tooltip: "Writes actions and window moves to ~/Library/Logs/Snapping.log for troubleshooting. Off by default.",
               control: logging)

        if grid.numberOfColumns > 1 {
            grid.column(at: 0).xPlacement = .trailing
            // Let every control (including the shortcut buttons) fill the
            // control column, so their right edges line up with the widest
            // control (the shortcut buttons and modifier recorder).
            grid.column(at: 1).xPlacement = .fill
        }

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 320),
                              styleMask: [.titled, .closable],
                              backing: .buffered,
                              defer: false)
        window.title = "Snapping Settings"
        window.isReleasedWhenClosed = false
        // A menu-bar app can be activated while its window still belongs to
        // the Space it was last shown on. Follow the active Space instead.
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

        // Version, right-aligned and gray, in the title bar (nudged 2 pt down
        // and 2 pt left from the accessory's default placement).
        let versionLabel = NSTextField(labelWithString: "v\(AppInfo.version)")
        versionLabel.textColor = .secondaryLabelColor
        versionLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        versionLabel.alignment = .right
        versionLabel.sizeToFit()
        let holderWidth = max(versionLabel.frame.width + 12.5, 56)
        let versionHolder = NSView(frame: NSRect(x: 0, y: 0, width: holderWidth, height: 16))
        versionLabel.frame = NSRect(x: 0, y: 4.5, width: holderWidth - 12.5, height: 16)
        versionHolder.addSubview(versionLabel)
        let versionAccessory = NSTitlebarAccessoryViewController()
        versionAccessory.view = versionHolder
        versionAccessory.layoutAttribute = .trailing
        window.addTitlebarAccessoryViewController(versionAccessory)

        window.contentView?.addSubview(grid)
        if let content = window.contentView {
            NSLayoutConstraint.activate([
                grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
                grid.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
                grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
                grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            ])
        }
        // Size the window exactly to the grid plus equal 20 pt margins, so the
        // right-hand gap matches the left-hand gap.
        let fitting = grid.fittingSize
        window.setContentSize(NSSize(width: fitting.width + 40,
                                     height: fitting.height + 40))
        return window
    }

    private func addRow(_ grid: NSGridView, _ label: String, tooltip: String, control: NSView) {
        let field = NSTextField(labelWithString: label)
        field.alignment = .right
        field.toolTip = tooltip
        control.toolTip = tooltip
        grid.addRow(with: [field, control])
    }

    // MARK: Actions

    @objc private func toggleLaunch(_ sender: NSButton) {
        let service = SMAppService.mainApp
        do {
            if sender.state == .on {
                try service.register()
                if service.status == .requiresApproval {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
                }
            } else {
                try service.unregister()
            }
            snapLog("launch at login -> \(sender.state == .on ? "on" : "off")")
        } catch {
            snapLog("launch at login failed: \(error)")
            sender.state = sender.state == .on ? .off : .on
            let alert = NSAlert()
            alert.messageText = "Couldn’t update Login Items"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    @objc private func toggleRestore(_ sender: NSButton) {
        settings.restoreOnUnsnap = sender.state == .on
    }

    @objc private func toggleStrictModifier(_ sender: NSButton) {
        settings.strictModifierMatching = sender.state == .on
    }

    @objc private func toggleZoneMap(_ sender: NSButton) {
        settings.showZoneMap = sender.state == .on
    }

    @objc private func toggleDisplayLayouts(_ sender: NSButton) {
        settings.restoreDisplayLayouts = sender.state == .on
        displayLayoutChanged?()
    }

    @objc private func toggleMarks(_ sender: NSButton) {
        settings.markTiledWindows = sender.state == .on
        marksChanged?()
    }

    @objc private func toggleAdopt(_ sender: NSButton) {
        settings.adoptWindows = sender.state == .on
        adoptToleranceControl?.isEnabled = settings.adoptWindows
    }

    @objc private func pickAdoptTolerance(_ sender: NSPopUpButton) {
        if let value = sender.selectedItem?.representedObject as? Double {
            settings.adoptTolerance = value
        }
    }

    @objc private func toggleSnapEdge(_ sender: NSButton) {
        settings.snapEdgeToZones = sender.state == .on
    }

    @objc private func pickGap(_ sender: NSPopUpButton) {
        if let value = sender.selectedItem?.representedObject as? Double { settings.gap = value }
    }

    @objc private func toggleLogging(_ sender: NSButton) {
        if sender.state == .on {
            settings.debugLogging = true
            snapLog("debug logging enabled (version \(AppInfo.version))")
        } else {
            snapLog("debug logging disabled")
            settings.debugLogging = false
        }
    }
}

/// Button that records a global shortcut: click, then press the key combo.
final class ShortcutRecorder: NSButton {
    var shortcut: Shortcut? {
        didSet { updateTitle() }
    }
    var onChange: ((Shortcut?) -> Void)?
    /// True while capturing keys (used to suspend global hot keys).
    var onRecordingChanged: ((Bool) -> Void)?

    private var monitor: Any?
    private var windowObservers: [NSObjectProtocol] = []
    /// Only one recorder captures keys at a time.
    private static weak var active: ShortcutRecorder?

    /// Stop another recorder (e.g. the modifier recorder) that is capturing.
    static func stopActive() { active?.stopRecording() }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        bezelStyle = .rounded
        font = .systemFont(ofSize: NSFont.systemFontSize)
        target = self
        action = #selector(beginRecording)
        widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        updateTitle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func updateTitle() {
        title = shortcut?.displayText ?? "None"
    }

    @objc private func beginRecording() {
        guard monitor == nil else { return }
        Self.active?.stopRecording()
        ModifierRecorder.stopActive()
        Self.active = self
        // Keys only arrive while the window is key, and losing key status is
        // what ends a recording nobody finished.
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKey()
            for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
                windowObservers.append(NotificationCenter.default.addObserver(
                    forName: name, object: window, queue: .main
                ) { [weak self] _ in self?.stopRecording() })
            }
        }
        // Also covers a window that never became key.
        windowObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.stopRecording() })
        title = "Press keys…"
        onRecordingChanged?(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            self.capture(event)
            return nil   // consume the key while recording
        }
    }

    private func capture(_ event: NSEvent) {
        let code = Int(event.keyCode)
        if code == kVK_Escape {
            stopRecording()
            return
        }
        if code == kVK_Delete || code == kVK_ForwardDelete {
            stopRecording()
            shortcut = nil
            onChange?(nil)
            return
        }
        let modifiers = event.modifierFlags.intersection(Shortcut.supportedModifiers)
        guard Shortcut.isRecordable(keyCode: code, modifiers: modifiers) else {
            NSSound.beep()
            return
        }
        let characters = (event.charactersIgnoringModifiers ?? "").uppercased()
        let display = characters.isEmpty ? "Key\(code)" : String(characters.prefix(1))
        stopRecording()
        let recorded = Shortcut(keyCode: code, modifiers: modifiers.rawValue, display: display)
        shortcut = recorded
        onChange?(recorded)
    }

    private func stopRecording() {
        let wasRecording = monitor != nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers.removeAll()
        if Self.active === self { Self.active = nil }
        updateTitle()
        if wasRecording { onRecordingChanged?(false) }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { stopRecording() }
    }
}

/// Button that records the drag modifier: click, then press the modifier
/// keys. Any non-empty combination of ⌘⌃⌥⇧ can be captured; the keys may be
/// pressed together or one after the other, and the recording ends when they
/// are all released.
final class ModifierRecorder: NSButton {
    var modifier: DragModifier = .defaultValue {
        didSet { updateTitle() }
    }
    var onChange: ((DragModifier) -> Void)?

    private var monitor: Any?
    private var windowObservers: [NSObjectProtocol] = []
    /// Only one recorder captures keys at a time.
    private static weak var active: ModifierRecorder?
    private var captured: CGEventFlags = []

    /// Stop another recorder (e.g. a shortcut recorder) that is capturing.
    static func stopActive() { active?.stopRecording() }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        bezelStyle = .rounded
        font = .systemFont(ofSize: NSFont.systemFontSize)
        target = self
        action = #selector(beginRecording)
        widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        updateTitle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func updateTitle() {
        title = modifier.symbols
    }

    @objc private func beginRecording() {
        guard monitor == nil else { return }
        ShortcutRecorder.stopActive()
        Self.active?.stopRecording()
        Self.active = self
        // Modifiers only arrive while the window is key, and losing key status
        // is what ends a recording nobody finished.
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKey()
            for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
                windowObservers.append(NotificationCenter.default.addObserver(
                    forName: name, object: window, queue: .main
                ) { [weak self] _ in self?.stopRecording() })
            }
        }
        // Also covers a window that never became key.
        windowObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.stopRecording() })
        captured = []
        title = "Press modifier…"
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                if event.keyCode == kVK_Escape { self.stopRecording() }
                return nil   // consume keys while recording
            }
            self.capture(event)
            return nil
        }
    }

    private func capture(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection(Shortcut.supportedModifiers)
        let supported = CGEventFlags(rawValue: UInt64(flags.rawValue))
            .intersection(DragModifier.supported)
        if !supported.isEmpty {
            captured.formUnion(supported)
            title = DragModifier(flags: captured)?.symbols ?? "Press modifier…"
        } else if !captured.isEmpty {
            finishRecording()
        }
    }

    private func finishRecording() {
        guard let recorded = DragModifier(flags: captured) else {
            stopRecording()
            return
        }
        stopRecording()
        modifier = recorded
        onChange?(recorded)
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers.removeAll()
        if Self.active === self { Self.active = nil }
        updateTitle()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { stopRecording() }
    }
}
