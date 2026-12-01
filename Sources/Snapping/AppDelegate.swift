import AppKit
import ApplicationServices

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let processor = DragProcessor()
    private let settings = Settings.shared
    private let settingsWindow = SettingsWindow()

    // Menu key equivalents and global hot keys can both fire for the same
    // press while our app is active; collapse them.
    private var lastSnapAll: TimeInterval = 0
    private var lastBringToCenter: TimeInterval = 0
    /// Recorders currently capturing keys; hot keys stay off meanwhile.
    private var recordingCount = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            // Menu-bar icon intentionally unchanged by the new app icon.
            button.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: "Snapping")
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        settingsWindow.shortcutsChanged = { [weak self] in self?.registerHotKeys() }
        settingsWindow.modifierChanged = { [weak self] in self?.checkSystemTilingConflicts() }
        settingsWindow.marksChanged = { [weak self] in self?.processor.refreshWindowMarks() }
        settingsWindow.displayLayoutChanged = { [weak self] in
            self?.processor.displayLayoutSettingChanged()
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
            if recordingCount > 0 {
                HotKeyCenter.shared.unregister(id: 1)
                HotKeyCenter.shared.unregister(id: 2)
            } else if wasRecording {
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
        registerHotKeys()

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
            } else if AXIsProcessTrusted(), self.settings.snappingEnabled, !self.processor.isRunning {
                if self.processor.start() {
                    snapLog("Accessibility granted, starting event tap")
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
        }

        // Each Space has its own layout. When one becomes active, forget the
        // windows of the Space that was left and adopt this Space's windows.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.processor.activeSpaceChanged()
        }

        // App switches (e.g. ⌘Tab) can cover or uncover tiled/centered windows.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.processor.refreshWindowMarks()
        }
    }

    private func promptForAccessibilityIfNeeded() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    // MARK: Hot keys

    private func registerHotKeys() {
        guard recordingCount == 0 else { return }
        HotKeyCenter.shared.register(id: 1, shortcut: settings.snapAllShortcut) { [weak self] in
            self?.snapAllAction()
        }
        HotKeyCenter.shared.register(id: 2, shortcut: settings.bringToCenterShortcut) { [weak self] in
            self?.bringToCenterAction()
        }
    }

    // MARK: Menu

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()

        let trusted = AXIsProcessTrusted()
        if trusted {
            let view = SnappingActiveMenuItemView()
            view.frame = NSRect(origin: .zero, size: view.intrinsicContentSize)
            view.checked = settings.snappingEnabled
            view.modifierSymbols = settings.modifier.symbols
            view.onToggle = { [weak self] in self?.toggleSnapping() }
            let item = NSMenuItem()
            item.view = view
            menu.addItem(item)
        } else {
            let item = NSMenuItem(title: "Accessibility Permission Required — Click to Grant",
                                  action: #selector(grantAccessibility), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())

        menu.addItem(actionItem(title: "Snap All Windows to Nearest Zone",
                                action: #selector(snapAllAction),
                                shortcut: settings.snapAllShortcut))
        menu.addItem(actionItem(title: "Bring to Center",
                                action: #selector(bringToCenterAction),
                                shortcut: settings.bringToCenterShortcut))

        menu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.keyEquivalentModifierMask = .command
        settingsItem.target = self
        menu.addItem(settingsItem)

        if #available(macOS 15, *) {
            let tilingItem = NSMenuItem(title: "Check macOS Tiling Settings…", action: #selector(checkTilingSettings), keyEquivalent: "")
            tilingItem.target = self
            menu.addItem(tilingItem)
        }

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Snapping", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    /// Menu item that shows its global shortcut next to the title.
    private func actionItem(title: String, action: Selector, shortcut: Shortcut?) -> NSMenuItem {
        let key = shortcut.flatMap { $0.display.count == 1 ? $0.display.lowercased() : nil } ?? ""
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        if let shortcut { item.keyEquivalentModifierMask = shortcut.modifierFlags }
        return item
    }

    // MARK: Actions

    @objc private func toggleSnapping() {
        settings.snappingEnabled.toggle()
        processor.setEnabled(settings.snappingEnabled)
        snapLog("snapping enabled -> \(settings.snappingEnabled)")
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
