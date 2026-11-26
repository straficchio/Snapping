import AppKit
import ApplicationServices
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let processor = DragProcessor()
    private let settings = Settings.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: "Snapping")
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        promptForAccessibilityIfNeeded()
        snapLog("launch, AXIsProcessTrusted=\(AXIsProcessTrusted())")
        if !processor.start() {
            snapLog("event tap failed to start (Accessibility permission missing?)")
        } else {
            snapLog("event tap running")
        }

        // If permission is granted while we're running, (re)start the tap.
        // A tap created without trust can exist but never deliver events,
        // so recreate it on the untrusted → trusted transition.
        var wasTrusted = AXIsProcessTrusted()
        Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let trusted = AXIsProcessTrusted()
            if trusted, !self.processor.isRunning || !wasTrusted {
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

    // MARK: Menu

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()

        let trusted = AXIsProcessTrusted()
        let status = NSMenuItem(
            title: trusted
                ? (processor.isRunning ? "Snapping active" : "Tap not running — click to retry")
                : "Accessibility permission required — click to grant",
            action: trusted ? (processor.isRunning ? nil : #selector(retryTap)) : #selector(grantAccessibility),
            keyEquivalent: ""
        )
        status.target = self
        status.isEnabled = !trusted || !processor.isRunning
        menu.addItem(status)
        menu.addItem(.separator())

        let modifierItem = NSMenuItem(title: "Drag Modifier", action: nil, keyEquivalent: "")
        let modifierMenu = NSMenu()
        for m in DragModifier.allCases {
            let item = NSMenuItem(title: m.label, action: #selector(pickModifier(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = m.rawValue
            item.state = settings.modifier == m ? .on : .off
            modifierMenu.addItem(item)
        }
        modifierItem.submenu = modifierMenu
        menu.addItem(modifierItem)

        addToggle(menu, title: "Snap to Screen Sides", action: #selector(toggleSideTile), state: settings.sideTileEnabled)
        addToggle(menu, title: "Fill Screen at Top / Menu Bar", action: #selector(toggleTopFill), state: settings.topFillEnabled)
        addToggle(menu, title: "Restore Size When Dragging Away", action: #selector(toggleRestore), state: settings.restoreOnUnsnap)
        addToggle(menu, title: "Show Zone Map While Dragging", action: #selector(toggleZoneMap), state: settings.showZoneMap)

        let snapAll = NSMenuItem(title: "Snap All Windows to Nearest Zone", action: #selector(snapAllWindows), keyEquivalent: "")
        snapAll.target = self
        menu.addItem(snapAll)

        let gapItem = NSMenuItem(title: "Gap", action: nil, keyEquivalent: "")
        let gapMenu = NSMenu()
        for g in [0.0, 4.0, 8.0, 12.0, 16.0, 24.0] {
            let item = NSMenuItem(title: "\(Int(g)) pt", action: #selector(pickGap(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = g
            item.state = settings.gap == g ? .on : .off
            gapMenu.addItem(item)
        }
        gapItem.submenu = gapMenu
        menu.addItem(gapItem)

        let edgeItem = NSMenuItem(title: "Edge Trigger Width", action: nil, keyEquivalent: "")
        let edgeMenu = NSMenu()
        for t in [4.0, 8.0, 12.0, 20.0, 32.0] {
            let item = NSMenuItem(title: "\(Int(t)) pt", action: #selector(pickEdge(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = t
            item.state = settings.edgeThreshold == t ? .on : .off
            edgeMenu.addItem(item)
        }
        edgeItem.submenu = edgeMenu
        menu.addItem(edgeItem)

        menu.addItem(.separator())
        let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(loginItem)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Snapping", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    private func addToggle(_ menu: NSMenu, title: String, action: Selector, state: Bool) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.state = state ? .on : .off
        menu.addItem(item)
    }

    @objc private func pickModifier(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let m = DragModifier(rawValue: raw) {
            settings.modifier = m
        }
    }

    @objc private func toggleSideTile() { settings.sideTileEnabled.toggle() }
    @objc private func toggleTopFill() { settings.topFillEnabled.toggle() }
    @objc private func toggleRestore() { settings.restoreOnUnsnap.toggle() }
    @objc private func toggleZoneMap() { settings.showZoneMap.toggle() }

    @objc private func snapAllWindows() {
        processor.snapAllWindows()
    }

    @objc private func pickGap(_ sender: NSMenuItem) {
        if let g = sender.representedObject as? Double { settings.gap = g }
    }

    @objc private func pickEdge(_ sender: NSMenuItem) {
        if let t = sender.representedObject as? Double { settings.edgeThreshold = t }
    }

    @objc private func grantAccessibility() {
        promptForAccessibilityIfNeeded()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func retryTap() {
        _ = processor.start()
    }

    @objc private func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
                snapLog("launch at login: unregistered")
            } else {
                try service.register()
                snapLog("launch at login: registered (status \(service.status.rawValue))")
                if service.status == .requiresApproval {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
                }
            }
        } catch {
            snapLog("launch at login toggle failed: \(error)")
            let alert = NSAlert()
            alert.messageText = "Couldn’t update Login Items"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}