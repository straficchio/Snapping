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
        settingsWindow.recordingChanged = { [weak self] recording in
            if recording {
                HotKeyCenter.shared.unregister(id: 1)
                HotKeyCenter.shared.unregister(id: 2)
            } else {
                // Re-register after capture (also picks up the new shortcut).
                // Deferred so the recorder can finish its own callback.
                DispatchQueue.main.async { self?.registerHotKeys() }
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

        // If permission is granted while we're running, (re)start the tap.
        var wasTrusted = AXIsProcessTrusted()
        Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let trusted = AXIsProcessTrusted()
            if trusted, self.settings.snappingEnabled, !self.processor.isRunning || !wasTrusted {
                snapLog("Accessibility granted, (re)starting event tap")
                _ = self.processor.start()
            }
            wasTrusted = trusted
        }
    }

    private func promptForAccessibilityIfNeeded() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    // MARK: Hot keys

    private func registerHotKeys() {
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
            let item = NSMenuItem(title: "Snapping Active", action: #selector(toggleSnapping), keyEquivalent: "")
            item.target = self
            item.state = settings.snappingEnabled ? .on : .off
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

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Snapping", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    /// Menu item that shows its global shortcut next to the title.
    private func actionItem(title: String, action: Selector, shortcut: Shortcut?) -> NSMenuItem {
        let key = shortcut.map { String($0.display.prefix(1)).lowercased() } ?? ""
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

    @objc private func grantAccessibility() {
        promptForAccessibilityIfNeeded()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}