import AppKit
import ApplicationServices

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let processor = DragProcessor()
    private let settings = Settings.shared
    private let settingsWindow = SettingsWindow()
    private let capsLockRemap = CapsLockRemap.shared
    /// Private API Space cycling; nil when the symbols are unavailable.
    private lazy var spaceSwitcher: SpaceSwitcher? = {
        let switcher = SpaceSwitcher()
        switcher?.onLanded = { [weak self] destination, movingWindow in
            DispatchQueue.main.async {
                self?.processor.spaceSwitchLanded(destination: destination,
                                                  movingWindow: movingWindow)
            }
        }
        if switcher == nil { snapLog("Space cycling unavailable: private symbols missing") }
        return switcher
    }()
    private lazy var spaceChooser: SpaceChooserController = {
        let chooser = SpaceChooserController(spaceSwitcher: spaceSwitcher)
        chooser.onEnd = { [weak self] in self?.processor.tryDockSync() }
        return chooser
    }()
    /// Invisible window used to hand a switch to the Dock; nil if unavailable.
    private lazy var spaceKeeper: SpaceKeeper? = {
        let keeper = SpaceKeeper()
        if let keeper {
            snapLog("dock sync: keeper window #\(keeper.windowID)")
        } else {
            snapLog("dock sync: keeper unavailable; switches stay with the system")
        }
        return keeper
    }()
    private lazy var spaceOverview: SpaceOverview? = {
        let overview = SpaceOverview()
        if overview == nil { snapLog("menu Space indicator unavailable: private symbols missing") }
        return overview
    }()
    private var spaceIndicatorTimer: Timer?
    private var lastSpaceGroups: [MenuBarSpaceGroup]?
    private var lastSpaceIsDark: Bool?
    private var lastSpaceStyle: SpaceIndicatorStyle?

    /// Attributed-title items that share one right-aligned shortcut tab.
    private var attributedShortcutItems: [(item: NSMenuItem, title: String, hint: NSAttributedString)] = []
    /// Keys are handled while the status menu tracks its own event loop.
    private var menuKeyMonitor: Any?

    // Menu key equivalents and global hot keys can both fire for the same
    // press while our app is active; collapse them.
    private var lastSnapAll: TimeInterval = 0
    private var lastBringToCenter: TimeInterval = 0
    private var lastSpaceSwitch: TimeInterval = 0
    /// Recorders currently capturing keys; hot keys stay off meanwhile.
    private var recordingCount = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        showSpaceIcon()
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        // Create the keeper window now, so its number is stable, and let the
        // processor ask it to repair the Dock after a switch.
        _ = spaceKeeper
        processor.dockRepair = { [weak self] space in
            self?.spaceKeeper?.repair(space.raw) ?? false
        }

        settingsWindow.shortcutsChanged = { [weak self] in
            self?.registerHotKeys()
            self?.syncCapsLock()
        }
        settingsWindow.modifierChanged = { [weak self] in
            self?.checkSystemTilingConflicts()
            self?.syncCapsLock()
        }
        processor.capsShortcutHandler = { [weak self] keyCode, flags in
            self?.handleCapsShortcut(keyCode: keyCode, flags: flags) ?? false
        }
        processor.modifierOnlySpaceHandler = { [weak self] windowID in
            self?.switchSpace(movingWindow: windowID)
        }
        processor.spaceChooserKeyDown = { [weak self] repeated, windowID, pid in
            self?.spaceChooser.keyDown(repeat: repeated, movingWindow: windowID,
                                       pid: pid) ?? false
        }
        processor.spaceChooserKeyUp = { [weak self] in
            self?.spaceChooser.keyUp() ?? false
        }
        processor.spaceChooserEnd = { [weak self] in self?.spaceChooser.end() }
        processor.spaceChooserDragEnd = { [weak self] in
            self?.spaceChooser.bringMovingWindowForward()
        }
        processor.spaceChooserIsOpen = { [weak self] in self?.spaceChooser.isOpen ?? false }
        settingsWindow.marksChanged = { [weak self] in self?.processor.refreshWindowMarks() }
        settingsWindow.displayLayoutChanged = { [weak self] in
            self?.processor.displayLayoutSettingChanged()
        }
        settingsWindow.spaceIndicatorChanged = { [weak self] in
            self?.updateSpaceIndicator()
        }
        settingsWindow.spaceChooserChanged = { [weak self] in
            guard let self else { return }
            if !self.settings.spaceChooserEnabled { self.spaceChooser.end() }
            self.processor.spaceChooserSettingsChanged()
            self.registerHotKeys()
        }
        settingsWindow.recordingChanged = { [weak self] recording in
            guard let self else { return }
            let wasRecording = recordingCount > 0
            if recording {
                recordingCount += 1
            } else {
                // An unbalanced stop must not take the count below zero.
                guard recordingCount > 0 else {
                    snapLog("recorder stopped without a start; hot keys unchanged")
                    return
                }
                recordingCount -= 1
            }
            self.processor.isRecordingModifier = recordingCount > 0
            if recordingCount > 0 {
                HotKeyCenter.shared.unregister(id: 1)
                HotKeyCenter.shared.unregister(id: 2)
                HotKeyCenter.shared.unregister(id: 3)
                if !wasRecording { self.beginCapsRecording() }
            } else if wasRecording {
                self.syncCapsLock()
                // Re-register after capture (also picks up the new shortcut).
                // Deferred so the recorder can finish its own callback.
                DispatchQueue.main.async { self.registerHotKeys() }
            }
        }

        promptForAccessibilityIfNeeded()
        snapLog("launch, AXIsProcessTrusted=\(AXIsProcessTrusted()), snapping=\(settings.snappingEnabled)")

        if settings.snappingEnabled {
            if processor.start() {
                snapLog("event tap running")
            } else {
                snapLog("event tap failed to start (Accessibility permission missing?)")
            }
        }
        syncCapsLock()
        registerHotKeys()
        updateSpaceIndicator()
        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.updateSpaceIndicator()
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        spaceIndicatorTimer = timer

        // Windows that are already on a zone should already count as tiled.
        // Deferred a moment so login has settled and the window list is complete.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.processor.adoptWindowsOnZones()
        }

        if CommandLine.arguments.contains("--settings") {
            DispatchQueue.main.async { [weak self] in self?.openSettings() }
            if let index = CommandLine.arguments.firstIndex(of: "--snapshot"),
               index + 1 < CommandLine.arguments.count {
                let path = CommandLine.arguments[index + 1]
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                    self?.settingsWindow.snapshot(to: path)
                }
            }
        }
        if CommandLine.arguments.contains("--snap-all") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.processor.snapAllWindows()
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.checkSystemTilingConflicts()
        }

        // If permission is granted while we're running, (re)start the tap.
        // If it is revoked, stop the tap: left active it can block all input.
        var wasTrusted = AXIsProcessTrusted()
        var startFailed = false
        var enableFailed = false
        let permissionTimer = Timer(timeInterval: 2.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let trusted = AXIsProcessTrusted()
            defer { wasTrusted = trusted }
            guard trusted else {
                enableFailed = false
                if self.processor.isRunning {
                    snapLog("Accessibility permission lost, stopping event tap")
                    self.processor.stop()
                    self.syncCapsLock()
                }
                return
            }
            guard self.settings.snappingEnabled else {
                enableFailed = false
                return
            }
            if !self.processor.isRunning || !wasTrusted {
                enableFailed = false
                let started = self.processor.start()
                if started {
                    snapLog("Accessibility granted, (re)starting event tap")
                    self.syncCapsLock()
                    if !wasTrusted {
                        DispatchQueue.main.async { self.processor.adoptWindowsOnZones() }
                    }
                } else if !startFailed {
                    snapLog("event tap failed to start")
                }
                startFailed = !started
            } else if self.processor.isTapEnabled {
                if enableFailed { snapLog("event tap is enabled again") }
                enableFailed = false
            } else {
                // Switch it back on; if that has no effect, build a new one.
                self.processor.resumeTap()
                if !self.processor.isTapEnabled { _ = self.processor.start() }
                if self.processor.isTapEnabled {
                    snapLog("event tap was disabled, enabled again")
                    enableFailed = false
                } else if !enableFailed {
                    snapLog("event tap is disabled and cannot be enabled")
                    enableFailed = true
                }
            }
        }
        // Common modes: the tap keeps running while a menu or an alert is open,
        // so this check has to as well.
        permissionTimer.tolerance = 1.0
        RunLoop.main.add(permissionTimer, forMode: .common)

        // React immediately when Accessibility trust changes in System Settings.
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"),
            object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            if !AXIsProcessTrusted(), self.processor.isRunning {
                snapLog("Accessibility permission revoked, stopping event tap")
                self.processor.stop()
                self.syncCapsLock()
            } else if AXIsProcessTrusted(), self.settings.snappingEnabled, !self.processor.isRunning {
                if self.processor.start() {
                    snapLog("Accessibility granted, starting event tap")
                    self.syncCapsLock()
                    DispatchQueue.main.async { self.processor.adoptWindowsOnZones() }
                }
            }
        }

        // Displays come and go, mirror, or change resolution: zones, screen
        // IDs and overlays are all per display and must follow.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.processor.screensChanged()
            self?.updateSpaceIndicator()
        }

        // Each Space has its own layout. When one becomes active, forget the
        // windows of the Space that was left and adopt this Space's windows.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.processor.activeSpaceChanged()
            self?.updateSpaceIndicator()
            // The Space being left keeps the window that was focused in it.
            self?.processor.noteFocusedWindow()
        }

        // App switches (e.g. ⌘Tab) can cover or uncover tiled/centered windows.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.processor.refreshWindowMarks()
            self?.processor.noteFocusedWindow()
        }
    }

    /// Keep the menu-bar drawing in step with the Spaces, the chosen style and
    /// the menu-bar appearance. The active-Space notification handles switches;
    /// the timer catches a desktop being added or removed in Mission Control.
    private func updateSpaceIndicator() {
        guard let button = statusItem.button else { return }
        let style = settings.spaceIndicatorStyle
        let groups = SpaceIndicatorOrder.arranged(
            spaceOverview?.groups() ?? [],
            displays: DisplaySet.current().displays)
        let isDark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if groups == lastSpaceGroups, isDark == lastSpaceIsDark, style == lastSpaceStyle {
            return
        }
        lastSpaceGroups = groups
        lastSpaceIsDark = isDark
        lastSpaceStyle = style
        guard let image = SpaceIndicatorImage.make(groups: groups, style: style) else {
            showSpaceIcon()
            return
        }
        button.image = image
        button.imageScaling = .scaleNone
        statusItem.length = image.size.width + 6
        let description = SpaceIndicatorImage.description(for: groups, style: style)
        button.setAccessibilityLabel("Spaces")
        button.setAccessibilityValue(description)
        button.toolTip = description
    }

    private func showSpaceIcon() {
        guard let button = statusItem.button else { return }
        button.image = NSImage(systemSymbolName: "rectangle.split.2x1",
                               accessibilityDescription: "Snapping")
        button.imageScaling = .scaleNone
        statusItem.length = NSStatusItem.squareLength
        button.setAccessibilityLabel("Snapping")
        button.setAccessibilityValue("Spaces not shown")
        button.toolTip = "Snapping"
    }

    private func promptForAccessibilityIfNeeded() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    func applicationWillTerminate(_ notification: Notification) {
        spaceIndicatorTimer?.invalidate()
        spaceChooser.end()
        capsLockRemap.restore()
    }

    // MARK: Hot keys

    private func registerHotKeys() {
        processor.nextSpaceShortcutChanged()
        processor.spaceChooserSettingsChanged()
        guard recordingCount == 0 else { return }
        HotKeyCenter.shared.register(id: 1, shortcut: settings.snapAllShortcut) { [weak self] in
            self?.snapAllAction()
        }
        HotKeyCenter.shared.register(id: 2, shortcut: settings.bringToCenterShortcut) { [weak self] in
            self?.bringToCenterAction()
        }
        if settings.spaceChooserEnabled {
            // The chooser needs key-down, autorepeat and modifier release; the
            // event tap owns the shortcut while it is enabled.
            HotKeyCenter.shared.unregister(id: 3)
        } else {
            HotKeyCenter.shared.register(id: 3, shortcut: settings.nextSpaceShortcut) { [weak self] in
                self?.nextSpaceAction()
            }
        }
    }

    // MARK: Menu

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()
        attributedShortcutItems.removeAll()

        let trusted = AXIsProcessTrusted()
        if trusted {
            let item = shortcutItem(title: "Snapping Active",
                                    action: #selector(toggleSnapping),
                                    hint: activeHint())
            item.state = settings.snappingEnabled ? .on : .off
            menu.addItem(item)
        } else {
            let item = NSMenuItem(title: "Accessibility Permission Required — Click to Grant",
                                  action: #selector(grantAccessibility), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())

        menu.addItem(shortcutItem(title: "Snap All Windows to Nearest Zone",
                                  action: #selector(snapAllAction),
                                  shortcut: settings.snapAllShortcut))
        menu.addItem(shortcutItem(title: "Bring to Center",
                                  action: #selector(bringToCenterAction),
                                  shortcut: settings.bringToCenterShortcut))

        menu.addItem(.separator())
        menu.addItem(shortcutItem(title: "Switch to Next Space",
                                  action: #selector(nextSpaceAction),
                                  shortcut: settings.nextSpaceShortcut))

        menu.addItem(.separator())
        menu.addItem(shortcutItem(title: "Settings…",
                                  action: #selector(openSettings),
                                  hint: "⌘,"))

        if #available(macOS 15, *) {
            let tilingItem = NSMenuItem(title: "Check macOS Tiling Settings…", action: #selector(checkTilingSettings), keyEquivalent: "")
            tilingItem.target = self
            menu.addItem(tilingItem)
        }

        menu.addItem(.separator())
        let quit = shortcutItem(title: "Quit Snapping",
                                action: #selector(NSApplication.terminate(_:)),
                                hint: "⌘Q")
        quit.target = NSApplication.shared
        menu.addItem(quit)

        layoutShortcutHints(menu)
        if let monitor = menuKeyMonitor { NSEvent.removeMonitor(monitor) }
        menuKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleMenuKey(event) ? nil : event
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        if let monitor = menuKeyMonitor {
            NSEvent.removeMonitor(monitor)
            menuKeyMonitor = nil
        }
    }

    /// Handle a shortcut while the menu is open. The hints are attributed
    /// text, so the items have no native key equivalents to do this for us.
    private func handleMenuKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(Shortcut.supportedModifiers)
        let keyCode = Int(event.keyCode)
        func matches(_ shortcut: Shortcut?) -> Bool {
            guard let shortcut, !shortcut.capsLock,
                  shortcut.keyCode == keyCode,
                  shortcut.modifierFlags == flags else { return false }
            return true
        }
        func run(_ action: () -> Void) -> Bool {
            statusItem.menu?.cancelTracking()
            action()
            return true
        }
        if matches(settings.snapAllShortcut) { return run(snapAllAction) }
        if matches(settings.bringToCenterShortcut) { return run(bringToCenterAction) }
        if matches(settings.nextSpaceShortcut) { return run(nextSpaceAction) }
        guard flags == .command,
              let characters = event.charactersIgnoringModifiers?.lowercased()
        else { return false }
        if characters == "q" {
            return run { NSApplication.shared.terminate(nil) }
        }
        if characters == "," {
            return run(openSettings)
        }
        return false
    }

    /// Every row draws its hint as attributed title text so all hints share one
    /// right-aligned column. Native key equivalents would reserve a separate
    /// column for themselves and push the attributed text out of line.
    private func layoutShortcutHints(_ menu: NSMenu) {
        guard !attributedShortcutItems.isEmpty else { return }
        let font = NSFont.menuFont(ofSize: 0)
        func width(_ text: String) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: font]).width
        }
        let gap: CGFloat = 18
        let maxTitle = attributedShortcutItems.map { width($0.title) }.max() ?? 0
        let fit = attributedShortcutItems.map {
            width($0.title) + $0.hint.size().width + gap
        }.max() ?? 0
        // Keep the hint close to the longest title. The other rows share the
        // same tab, so their hints line up in one column as well.
        let tab = max(maxTitle + 47, fit)
        for entry in attributedShortcutItems {
            entry.item.attributedTitle = attributedTitle(title: entry.title,
                                                          hint: entry.hint,
                                                          tab: tab)
        }
    }

    /// Menu item that shows its shortcut next to the title. AppKit's native
    /// key-equivalent slot cannot draw a Caps Lock modifier, and its reserved
    /// column would misalign the other rows, so the hint is text in the title.
    private func shortcutItem(title: String, action: Selector,
                              shortcut: Shortcut?) -> NSMenuItem {
        shortcutItem(title: title, action: action,
                     hint: shortcut.map { plainHint($0.displayText) })
    }

    private func shortcutItem(title: String, action: Selector,
                              hint: String) -> NSMenuItem {
        shortcutItem(title: title, action: action, hint: plainHint(hint))
    }

    private func shortcutItem(title: String, action: Selector,
                              hint: NSAttributedString?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        // macOS 27 supplies automatic icons (a gear for Settings…). They shift
        // the title and with it the hint, so keep the hint column uniform.
        // The property is new in macOS 27. KVC keeps the build working with
        // older SDKs, where the symbol does not exist.
        if #available(macOS 27.0, *),
           item.responds(to: Selector(("setPreferredImageVisibility:"))) {
            item.setValue(NSNumber(value: 2), forKey: "preferredImageVisibility")
        }
        if let hint {
            attributedShortcutItems.append((item, title, hint))
        }
        return item
    }

    private func plainHint(_ hint: String) -> NSAttributedString {
        NSAttributedString(string: hint, attributes: [
            .font: NSFont.menuFont(ofSize: 0),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ])
    }

    /// Modifier symbols followed by the mouse glyph used for modifier-drags.
    private func activeHint() -> NSAttributedString {
        let font = NSFont.menuFont(ofSize: 0)
        let hint = NSMutableAttributedString(
            string: settings.activeModifierSymbols + " ",
            attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor]
        )
        let symbol = NSImage(systemSymbolName: "computermouse.fill",
                             accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "computermouse", accessibilityDescription: nil)
        if let symbol {
            let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor.secondaryLabelColor]))
            let image = symbol.withSymbolConfiguration(config) ?? symbol
            let attachment = NSTextAttachment()
            attachment.image = image
            let size = image.size
            attachment.bounds = NSRect(x: 0, y: (font.capHeight - size.height) / 2,
                                       width: size.width, height: size.height)
            hint.append(NSAttributedString(attachment: attachment))
        }
        return hint
    }

    private func attributedTitle(title: String, hint: NSAttributedString,
                                 tab: CGFloat) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: tab, options: [:])]
        let text = NSMutableAttributedString(
            string: "\(title)\t",
            attributes: [.font: NSFont.menuFont(ofSize: 0),
                         .paragraphStyle: paragraph,
                         .foregroundColor: NSColor.labelColor]
        )
        text.append(hint)
        text.addAttribute(.paragraphStyle, value: paragraph,
                          range: NSRange(location: 0, length: text.length))
        return text
    }

    // MARK: Actions

    @objc private func toggleSnapping() {
        settings.snappingEnabled.toggle()
        processor.setEnabled(settings.snappingEnabled)
        syncCapsLock()
        snapLog("snapping enabled -> \(settings.snappingEnabled)")
    }

    /// Caps Lock -> F18 is needed while any recording uses it (the drag
    /// modifier or a global shortcut) and the tap is alive to turn it back
    /// into a modifier and swallow it. Otherwise give the key back.
    private func syncCapsLock() {
        processor.capsLockSettingChanged()
        // A recorder owns the temporary mapping until it stops.
        guard !processor.isRecordingModifier else { return }
        if settings.usesCapsLockModifier, settings.snappingEnabled,
           AXIsProcessTrusted(), processor.isRunning {
            capsLockRemap.enable()
        } else {
            capsLockRemap.restore()
        }
    }

    /// Make F18 available while a recorder is waiting for keys. With no
    /// existing Caps Lock usage this is temporary; a recorded Caps Lock
    /// combination keeps it. Another tool owning the mapping is not taken
    /// over; the user is told to remove it first.
    private func beginCapsRecording() {
        if capsLockRemap.isOurs { return }
        if let warning = capsLockRemap.foreignMappingSummary() {
            let alert = NSAlert()
            alert.messageText = "Caps Lock is already remapped"
            alert.informativeText = """
            \(warning)

            Snapping cannot record Caps Lock as a modifier while another tool owns the mapping. Quit or remove that tool, then try again; you can still record ⌘⌃⌥⇧ combinations.
            """
            alert.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            return
        }
        _ = capsLockRemap.enable()
    }

    /// A Caps Lock shortcut is a key in the event tap: Caps (F18) is held and
    /// the recorded key plus its standard modifiers are matched exactly.
    private func handleCapsShortcut(keyCode: Int, flags: CGEventFlags) -> Bool {
        let modifiers = NSEvent.ModifierFlags(rawValue: UInt(flags.rawValue))
            .intersection(Shortcut.supportedModifiers)
        func matches(_ shortcut: Shortcut?) -> Bool {
            guard let shortcut, shortcut.capsLock, shortcut.keyCode == keyCode else {
                return false
            }
            return shortcut.modifierFlags == modifiers
        }
        if matches(settings.snapAllShortcut) {
            snapAllAction()
            return true
        }
        if matches(settings.bringToCenterShortcut) {
            bringToCenterAction()
            return true
        }
        if matches(settings.nextSpaceShortcut) {
            nextSpaceAction()
            return true
        }
        return false
    }

    @objc private func snapAllAction() {
        guard settings.snappingEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastSnapAll < 0.35 { return }
        lastSnapAll = now
        processor.snapAllWindows()
    }

    @objc private func bringToCenterAction() {
        guard settings.snappingEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastBringToCenter < 0.35 { return }
        lastBringToCenter = now
        processor.bringFocusedWindowToCenter()
    }

    @objc private func nextSpaceAction() {
        switchSpace(movingWindow: nil)
    }

    private func switchSpace(movingWindow: CGWindowID?) {
        guard settings.snappingEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // The posted Mission Control key can match this very shortcut; collapse
        // the echo so it cannot loop.
        if now - lastSpaceSwitch < 0.35 { return }
        lastSpaceSwitch = now
        spaceSwitcher?.cycle(movingWindow: movingWindow)
        // A switch started from our own menu leaves the accessory app active
        // with no menu bar. Step aside once the transition is under way.
        if NSApp.isActive {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                if NSApp.isActive { NSApp.hide(nil) }
            }
        }
    }

    @objc private func openSettings() {
        settingsWindow.show()
    }

    @objc private func checkTilingSettings() {
        checkSystemTilingConflicts(interactive: true)
    }

    /// macOS window tiling overlaps with Snapping's drag gesture. Warn when one
    /// of its switches is on: edge-drag tiling always, and the Option
    /// accelerator when the drag modifier involves Option.
    private func checkSystemTilingConflicts(interactive: Bool = false) {
        var conflicts: [String] = []
        if SystemTiling.edgeDragTilingEnabled {
            conflicts.append("• “Drag windows to left or right edge of screen to tile”")
        }
        if settings.modifier.includesOption, SystemTiling.optionAcceleratorEnabled {
            conflicts.append("• “Hold option key while dragging windows to tile”")
        }

        guard !conflicts.isEmpty else {
            guard interactive else { return }
            let ok = NSAlert()
            ok.messageText = "No conflicts"
            ok.informativeText = "macOS window tiling is off, or does not overlap with Snapping's drag modifier."
            NSApp.activate(ignoringOtherApps: true)
            ok.runModal()
            return
        }

        let alert = NSAlert()
        alert.messageText = "Turn off macOS window tiling"
        alert.informativeText = """
        macOS window tiling overlaps with Snapping and can fight it. Turn off:

        \(conflicts.joined(separator: "\n"))

        in System Settings → Desktop & Dock → Windows.
        """
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension")!)
        }
    }

    @objc private func grantAccessibility() {
        promptForAccessibilityIfNeeded()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}
