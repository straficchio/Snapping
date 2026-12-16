import AppKit
import Carbon.HIToolbox
import CoreGraphics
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
    /// Called when the menu-bar drawing style changes.
    var spaceIndicatorChanged: (() -> Void)?
    /// Called when the Space chooser setting changes.
    var spaceChooserChanged: (() -> Void)?
    /// Shortcut recorders, to clear a shortcut that another row takes over.
    private weak var snapAllRecorder: ShortcutRecorder?
    private weak var bringRecorder: ShortcutRecorder?
    private weak var nextSpaceRecorder: ShortcutRecorder?
    private weak var spaceChooserButton: NSButton?

    func show() {
        if window == nil { window = makeWindow() }
        guard let window else { return }
        syncSpaceChooserControls()
        NSApp.activate(ignoringOtherApps: true)
        center(window)
        window.makeKeyAndOrderFront(nil)
    }

    private func syncSpaceChooserControls() {
        spaceChooserButton?.state = settings.spaceChooserEnabled ? .on : .off
        nextSpaceRecorder?.allowsModifierOnly = !settings.spaceChooserEnabled
        if settings.spaceChooserEnabled,
           settings.nextSpaceShortcut?.modifierOnly == true {
            settings.nextSpaceShortcut = nil
            nextSpaceRecorder?.shortcut = nil
        }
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
        addRow(grid, "Launch at login",
               tooltip: "Start Snapping automatically when you log in.",
               control: launch)

        // Menu-bar Space indicator
        let spaceStyle = NSPopUpButton()
        for style in SpaceIndicatorStyle.allCases {
            spaceStyle.addItem(withTitle: style.title)
            spaceStyle.lastItem?.representedObject = style.rawValue
        }
        spaceStyle.selectItem(withTitle: settings.spaceIndicatorStyle.title)
        spaceStyle.target = self
        spaceStyle.action = #selector(pickSpaceIndicator(_:))
        addRow(grid, "Show Spaces in Menu bar",
               tooltip: "What the Menu bar item shows: the Snapping icon, only the current desktop of each display, or every desktop.",
               control: spaceStyle)

        // Drag modifier
        let modifier = ModifierRecorder()
        modifier.modifier = settings.modifier
        modifier.onChange = { [weak self] modifier in
            self?.settings.modifier = modifier
            self?.modifierChanged?()
        }
        modifier.onRecordingChanged = { [weak self] recording in self?.recordingChanged?(recording) }
        addRow(grid, "Drag modifier",
               tooltip: "Hold these keys while dragging a window to reveal the snap targets. Click, then press the keys to change them. Caps Lock can be recorded here; Snapping then remaps it to F18 while Snapping runs.",
               control: modifier)

        let strictModifier = NSButton(checkboxWithTitle: "", target: self,
                                      action: #selector(toggleStrictModifier(_:)))
        strictModifier.state = settings.strictModifierMatching ? .on : .off
        addRow(grid, "Strict modifier matching",
               tooltip: "Trigger snapping only when exactly these keys are held. Off: any combination that includes them triggers.",
               control: strictModifier)

        let constrainTileResize = NSButton(checkboxWithTitle: "", target: self,
                                           action: #selector(toggleConstrainTileResize(_:)))
        constrainTileResize.state = settings.constrainTileResizeWithoutModifier ? .on : .off
        addRow(grid, "Constrain tile resize without modifier",
               tooltip: "Dragging a tiled window's edge without the drag modifier uses the same constrained resize as with it: shared grid lines move and a free edge snaps to the closest zone or tile edge. Off: tiled edges keep the window's native resize.",
               control: constrainTileResize)

        let snapSharedResize = NSButton(checkboxWithTitle: "", target: self,
                                        action: #selector(toggleSnapSharedResize(_:)))
        snapSharedResize.state = settings.snapSharedResizeToZones ? .on : .off
        addRow(grid, "Snap shared tile edges to zones",
               tooltip: "While resizing two tiles that share an edge, snap that edge to the closest zone boundary instead of allowing any position in between. Off: the edge follows the drag, with the 10 pt magnet.",
               control: snapSharedResize)

        // Shortcuts
        let snapAll = ShortcutRecorder()
        let bring = ShortcutRecorder()
        let nextSpace = ShortcutRecorder()
        snapAll.clearsOnOutsideClick = true
        bring.clearsOnOutsideClick = true
        nextSpace.clearsOnOutsideClick = true
        nextSpace.allowsModifierOnly = !settings.spaceChooserEnabled
        self.snapAllRecorder = snapAll
        self.bringRecorder = bring
        self.nextSpaceRecorder = nextSpace

        snapAll.shortcut = settings.snapAllShortcut
        snapAll.onChange = { [weak self, weak snapAll] shortcut in
            guard let self, let snapAll else { return }
            self.settings.snapAllShortcut = shortcut
            self.clearShortcutConflicts(shortcut, except: snapAll)
            self.shortcutsChanged?()
        }
        snapAll.onRecordingChanged = { [weak self] recording in self?.recordingChanged?(recording) }
        addRow(grid, "Snap all windows shortcut",
               tooltip: "Global shortcut that snaps every open window to its nearest zone. Click and press the keys; clicking outside clears it.",
               control: snapAll)

        bring.shortcut = settings.bringToCenterShortcut
        bring.onChange = { [weak self, weak bring] shortcut in
            guard let self, let bring else { return }
            self.settings.bringToCenterShortcut = shortcut
            self.clearShortcutConflicts(shortcut, except: bring)
            self.shortcutsChanged?()
        }
        bring.onRecordingChanged = { [weak self] recording in self?.recordingChanged?(recording) }
        addRow(grid, "Bring to center shortcut",
               tooltip: "Global shortcut that centers (or un-centers) the focused window. Click and press the keys; clicking outside clears it.",
               control: bring)

        nextSpace.shortcut = settings.nextSpaceShortcut
        nextSpace.onChange = { [weak self, weak nextSpace] shortcut in
            guard let self, let nextSpace else { return }
            self.settings.nextSpaceShortcut = shortcut
            self.clearShortcutConflicts(shortcut, except: nextSpace)
            if shortcut == nil, self.settings.spaceChooserEnabled {
                self.settings.spaceChooserEnabled = false
                // Turning the chooser off brings back the modifier-only form.
                self.syncSpaceChooserControls()
                self.spaceChooserChanged?()
            }
            self.shortcutsChanged?()
        }
        nextSpace.onRecordingChanged = { [weak self] recording in self?.recordingChanged?(recording) }
        addRow(grid, "Switch to next space shortcut",
               tooltip: "Cycles to the next space on the display under the mouse, wrapping at the end. Click and press the keys, or tap a modifier such as Caps Lock on its own; the switch happens when it is released, and a hold longer than 500 ms is ignored. Clicking outside clears it and turns the feature off.",
               control: nextSpace)

        let chooser = NSButton(checkboxWithTitle: "", target: self,
                               action: #selector(toggleSpaceChooser(_:)))
        chooser.state = settings.spaceChooserEnabled ? .on : .off
        self.spaceChooserButton = chooser
        addRow(grid, "Use Space chooser",
               tooltip: "Replace the direct next-Space cycle with a task-switcher style chooser. The shortcut must be a modifier plus a key, and the feature needs Screen Recording permission the first time it is enabled.",
               control: chooser)

        // Restore
        let restore = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleRestore(_:)))
        restore.state = settings.restoreOnUnsnap ? .on : .off
        addRow(grid, "Restore size when dragging away",
               tooltip: "Dragging a snapped window away without the modifier returns it to its pre-snap size.",
               control: restore)

        // Display-set layout memory
        let restoreLayouts = NSButton(checkboxWithTitle: "", target: self,
                                      action: #selector(toggleDisplayLayouts(_:)))
        restoreLayouts.state = settings.restoreDisplayLayouts ? .on : .off
        addRow(grid, "Restore tiles when displays return",
               tooltip: "Remember the tiled windows of each display arrangement and space, and move them back when the same displays return. Same session only; other windows stay free.",
               control: restoreLayouts)

        // Window markers
        let marks = NSPopUpButton()
        for style in WindowMarks.allCases {
            marks.addItem(withTitle: style.title)
            marks.lastItem?.representedObject = style.rawValue
        }
        marks.selectItem(withTitle: settings.windowMarks.title)
        marks.target = self
        marks.action = #selector(pickWindowMarks(_:))
        addRow(grid, "Mark managed windows",
               tooltip: "Show a dot on every tiled window and, with tiles and center, a 2 pt border around the centered one. Only tiles omits the centered border; off hides both.",
               control: marks)

        // Adoption
        let adopt = NSPopUpButton()
        let margins = [2.0, 4.0, 8.0, 12.0, 20.0]
        for t in margins {
            adopt.addItem(withTitle: "\(Int(t)) pt")
            adopt.lastItem?.representedObject = t
        }
        adopt.addItem(withTitle: "Never")
        if settings.adoptWindows {
            let matches = margins.firstIndex { $0 == Double(settings.adoptTolerance) }
            adopt.selectItem(at: matches ?? 1)
        } else {
            adopt.selectItem(withTitle: "Never")
        }
        adopt.target = self
        adopt.action = #selector(pickAdoptTolerance(_:))
        addRow(grid, "Adopt windows when in zone within",
               tooltip: "When Snapping starts, treat windows already within this distance of a zone as tiled and align them to it. Never turns adoption off.",
               control: adopt)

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

    /// One shortcut belongs to one action: clear any other row it would take.
    private func clearShortcutConflicts(_ shortcut: Shortcut?, except keep: ShortcutRecorder) {
        guard let shortcut else { return }
        if let recorder = snapAllRecorder, recorder !== keep,
           settings.snapAllShortcut == shortcut {
            settings.snapAllShortcut = nil
            recorder.shortcut = nil
        }
        if let recorder = bringRecorder, recorder !== keep,
           settings.bringToCenterShortcut == shortcut {
            settings.bringToCenterShortcut = nil
            recorder.shortcut = nil
        }
        if let recorder = nextSpaceRecorder, recorder !== keep,
           settings.nextSpaceShortcut == shortcut {
            settings.nextSpaceShortcut = nil
            recorder.shortcut = nil
        }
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

    @objc private func toggleConstrainTileResize(_ sender: NSButton) {
        settings.constrainTileResizeWithoutModifier = sender.state == .on
    }

    @objc private func toggleSnapSharedResize(_ sender: NSButton) {
        settings.snapSharedResizeToZones = sender.state == .on
    }


    @objc private func toggleDisplayLayouts(_ sender: NSButton) {
        settings.restoreDisplayLayouts = sender.state == .on
        displayLayoutChanged?()
    }

    @objc private func toggleSpaceChooser(_ sender: NSButton) {
        if sender.state == .on {
            // A modifier-only shortcut cannot drive the chooser. Clear it so
            // the user can record a modifier + key; the chooser stays enabled
            // with no shortcut until then.
            if settings.nextSpaceShortcut?.modifierOnly == true {
                settings.nextSpaceShortcut = nil
                nextSpaceRecorder?.shortcut = nil
            }
            settings.spaceChooserEnabled = true
            nextSpaceRecorder?.allowsModifierOnly = false
            requestScreenRecording()
        } else {
            settings.spaceChooserEnabled = false
            nextSpaceRecorder?.allowsModifierOnly = true
        }
        spaceChooserChanged?()
    }

    private func requestScreenRecording() {
        guard !CGPreflightScreenCaptureAccess() else { return }
        if CGRequestScreenCaptureAccess() { return }
        let alert = NSAlert()
        alert.messageText = "Screen Recording permission is needed"
        alert.informativeText = "The Space chooser captures snapshots of your Spaces. Turn on Screen Recording for Snapping in System Settings, then use the chooser again."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Not Now")
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(
                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
    }

    @objc private func pickSpaceIndicator(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let style = SpaceIndicatorStyle(rawValue: raw)
        else { return }
        settings.spaceIndicatorStyle = style
        spaceIndicatorChanged?()
    }

    @objc private func pickWindowMarks(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let style = WindowMarks(rawValue: raw)
        else { return }
        settings.windowMarks = style
        marksChanged?()
    }

    @objc private func pickAdoptTolerance(_ sender: NSPopUpButton) {
        if let value = sender.selectedItem?.representedObject as? Double {
            settings.adoptTolerance = value
            settings.adoptWindows = true
        } else {
            settings.adoptWindows = false
        }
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
    /// Clicking outside the recorder while it is waiting for keys clears the
    /// shortcut instead of keeping the old one. Used by the Space shortcuts,
    /// where no shortcut means the action is off.
    var clearsOnOutsideClick = false
    /// A modifier pressed and released on its own is a complete shortcut.
    var allowsModifierOnly = false

    private var monitor: Any?
    private var clickMonitor: Any?
    private var windowObservers: [NSObjectProtocol] = []
    private var capsHeld = false
    private var modifierCandidate = false
    private var modifierCaps = false
    private var pendingModifiers: NSEvent.ModifierFlags = []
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
                ) { [weak self] _ in
                    guard let self else { return }
                    self.stopRecording(clear: self.clearsOnOutsideClick)
                })
            }
        }
        // Also covers a window that never became key.
        windowObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.stopRecording(clear: self.clearsOnOutsideClick)
        })
        title = "Press keys…"
        capsHeld = false
        modifierCandidate = false
        modifierCaps = false
        pendingModifiers = []
        onRecordingChanged?(true)
        let events: NSEvent.EventTypeMask = allowsModifierOnly
            ? [.keyDown, .keyUp, .flagsChanged]
            : [.keyDown, .keyUp]
        monitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            guard let self else { return event }
            if event.type == .flagsChanged {
                self.captureModifierChange(event)
                return nil
            }
            if event.keyCode == kVK_F18 {
                if event.type == .keyDown {
                    self.capsHeld = true
                    if self.allowsModifierOnly {
                        self.modifierCandidate = true
                        self.modifierCaps = true
                    }
                    self.updateRecordingTitle()
                } else {
                    self.capsHeld = false
                    if self.allowsModifierOnly {
                        self.finishModifierTapIfReleased(flags: event.modifierFlags)
                    } else {
                        self.updateRecordingTitle()
                    }
                }
                return nil
            }
            if event.type == .keyDown {
                if self.allowsModifierOnly { self.cancelModifierTap() }
                self.capture(event)
            }
            return nil   // consume keys while recording
        }
        // A click anywhere else ends the recording. Without a recorded key it
        // clears the shortcut (and so disables its action) when requested.
        clickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self, self.monitor != nil else { return event }
            if event.window === self.window,
               self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                return event   // the recorder itself; keep waiting
            }
            self.stopRecording(clear: self.clearsOnOutsideClick)
            return event
        }
    }

    /// Standard modifiers arrive as flagsChanged, not key events. A press and
    /// release with no key is a modifier-only shortcut.
    private func captureModifierChange(_ event: NSEvent) {
        guard allowsModifierOnly else { return }
        let standard = event.modifierFlags.intersection(Shortcut.supportedModifiers)
        if !standard.isEmpty || capsHeld {
            modifierCandidate = true
            pendingModifiers.formUnion(standard)
            updateRecordingTitle()
        } else {
            finishModifierTap()
        }
    }

    private func finishModifierTapIfReleased(flags: NSEvent.ModifierFlags) {
        if flags.intersection(Shortcut.supportedModifiers).isEmpty {
            finishModifierTap()
        } else {
            updateRecordingTitle()
        }
    }

    private func finishModifierTap() {
        guard modifierCandidate else { return }
        let flags = pendingModifiers
        let caps = modifierCaps
        modifierCandidate = false
        modifierCaps = false
        pendingModifiers = []
        guard !flags.isEmpty || caps else {
            updateRecordingTitle()
            return
        }
        let recorded = Shortcut(keyCode: Shortcut.modifierOnlyKeyCode,
                                modifiers: flags.rawValue, display: "",
                                capsLock: caps, modifierOnly: true)
        stopRecording()
        shortcut = recorded
        onChange?(recorded)
    }

    private func cancelModifierTap() {
        modifierCandidate = false
        modifierCaps = false
        pendingModifiers = []
        updateRecordingTitle()
    }

    private func updateRecordingTitle() {
        guard allowsModifierOnly else {
            title = capsHeld ? "⇪ Press keys…" : "Press keys…"
            return
        }
        var prefix = (modifierCaps || capsHeld) ? "⇪" : ""
        prefix += Shortcut.symbols(for: pendingModifiers)
        title = prefix.isEmpty ? "Press keys…" : prefix + " Press keys…"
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
        guard Shortcut.isRecordable(keyCode: code, modifiers: modifiers,
                                    capsLock: capsHeld) else {
            NSSound.beep()
            return
        }
        let display = Shortcut.displayName(for: code,
                                          characters: event.charactersIgnoringModifiers ?? "")
        let capsLock = capsHeld
        stopRecording()
        let recorded = Shortcut(keyCode: code, modifiers: modifiers.rawValue, display: display,
                                capsLock: capsLock)
        shortcut = recorded
        onChange?(recorded)
    }

    private func stopRecording(clear: Bool = false) {
        let wasRecording = monitor != nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers.removeAll()
        if Self.active === self { Self.active = nil }
        capsHeld = false
        modifierCandidate = false
        modifierCaps = false
        pendingModifiers = []
        if clear, wasRecording {
            shortcut = nil
            onChange?(nil)
        }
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
    var onRecordingChanged: ((Bool) -> Void)?

    private var monitor: Any?
    private var windowObservers: [NSObjectProtocol] = []
    /// Only one recorder captures keys at a time.
    private static weak var active: ModifierRecorder?
    private var captured: CGEventFlags = []
    private var sawCaps = false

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
        sawCaps = false
        title = "Press modifier…"
        onRecordingChanged?(true)
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.flagsChanged, .keyDown, .keyUp]
        ) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyUp {
                if event.keyCode == kVK_F18 {
                    if self.captured.isEmpty { self.finishRecording() }
                    else { self.updateRecordingTitle() }
                }
                return nil
            }
            if event.type == .keyDown {
                if event.keyCode == kVK_Escape {
                    self.stopRecording()
                } else if event.keyCode == kVK_F18 {
                    self.sawCaps = true
                    self.updateRecordingTitle()
                }
                return nil   // consume keys while recording
            }
            self.capture(event)
            return nil
        }
    }

    private func updateRecordingTitle() {
        let caps = sawCaps ? "⇪" : ""
        let flags = DragModifier(flags: captured)?.symbols ?? ""
        title = caps.isEmpty && flags.isEmpty ? "Press modifier…" : caps + flags
    }

    private func capture(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection(Shortcut.supportedModifiers)
        let supported = CGEventFlags(rawValue: UInt64(flags.rawValue))
            .intersection(DragModifier.supported)
        if !supported.isEmpty {
            captured.formUnion(supported)
            updateRecordingTitle()
        } else if !captured.isEmpty {
            finishRecording()
        }
    }

    private func finishRecording() {
        guard let recorded = DragModifier(flags: captured, capsLock: sawCaps) else {
            stopRecording()
            return
        }
        stopRecording()
        modifier = recorded
        onChange?(recorded)
    }

    private func stopRecording() {
        let wasRecording = monitor != nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers.removeAll()
        if Self.active === self { Self.active = nil }
        sawCaps = false
        updateTitle()
        if wasRecording { onRecordingChanged?(false) }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { stopRecording() }
    }
}
