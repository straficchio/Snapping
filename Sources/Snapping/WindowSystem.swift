import AppKit
import ApplicationServices

// Private but long-stable ApplicationServices SPI (used by Rectangle, Loop, …)
// to map an AXUIElement window to its CGWindowID.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ identifier: inout CGWindowID) -> AXError

struct WindowInfo {
    let pid: pid_t
    let windowID: CGWindowID
    let frame: CGRect          // CG coordinates (top-left origin)
    let title: String
    let ownerName: String
}

/// Window inventory + frame control.
///
/// CGWindowList for discovery, the Accessibility API for reading and
/// writing frames.
final class WindowSystem {
    private var axCache: [CGWindowID: AXUIElement] = [:]
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    // MARK: Discovery

    /// System UI helpers that own ordinary-looking layer-0 windows but must
    /// never be snapped or resized (e.g. the cursor window that appears at the
    /// pointer, which otherwise hijacks seam presses).
    private static let excludedOwners: Set<String> = [
        "CursorUIViewService", "Window Server", "Dock", "Control Center",
        "Notification Center", "Spotlight", "SystemUIServer", "TextInputMenuAgent",
        "universalAccessAuthWarn", "Screenshot", "Wallpaper", "loginwindow",
        "UserNotificationCenter", "CoreServicesUIAgent", "WindowManager",
        "Snapping",
    ]

    private func isSnappableWindow(pid: pid_t, owner: String) -> Bool {
        guard pid != ownPID else { return false }
        guard !Self.excludedOwners.contains(owner) else { return false }
        if let app = NSRunningApplication(processIdentifier: pid),
           app.activationPolicy == .prohibited {
            return false
        }
        return true
    }

    /// Front-to-back list of normal on-screen windows (current Space only),
    /// excluding system helpers (see `excludedOwners`).
    private func onScreenWindows() -> [[String: Any]] {
        let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let raw = (CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]]) ?? []
        return raw.filter { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let owner = info[kCGWindowOwnerName as String] as? String
            else { return false }
            return isSnappableWindow(pid: pid, owner: owner)
        }
    }

    /// Topmost normal window under the point — the window a drag starting here
    /// will move. Skips our own process (status item / HUD).
    func window(at point: CGPoint) -> WindowInfo? {
        for info in onScreenWindows() {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                  let wid = info[kCGWindowNumber as String] as? CGWindowID,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: boundsDict),
                  frame.contains(point)
            else { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha < 0.05 { continue }
            return WindowInfo(
                pid: pid,
                windowID: wid,
                frame: frame,
                title: info[kCGWindowName as String] as? String ?? "",
                ownerName: info[kCGWindowOwnerName as String] as? String ?? ""
            )
        }
        return nil
    }

    func onScreenWindowIDs() -> Set<CGWindowID> {
        Set(onScreenWindows().compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
    }

    /// All normal on-screen windows, front to back.
    func allWindows() -> [WindowInfo] {
        onScreenWindows().compactMap { info in
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                  let wid = info[kCGWindowNumber as String] as? CGWindowID,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: boundsDict)
            else { return nil }
            return WindowInfo(pid: pid, windowID: wid, frame: frame,
                              title: info[kCGWindowName as String] as? String ?? "",
                              ownerName: info[kCGWindowOwnerName as String] as? String ?? "")
        }
    }

    // MARK: Accessibility

    func axElement(pid: pid_t, windowID: CGWindowID) -> AXUIElement? {
        if let cached = axCache[windowID] { return cached }
        let app = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement]
        else { return nil }
        for window in windows {
            var wid: CGWindowID = 0
            if _AXUIElementGetWindow(window, &wid) == .success, wid == windowID {
                axCache[windowID] = window
                return window
            }
        }
        return nil
    }

    func frame(of ax: AXUIElement) -> CGRect? {
        var origin = CGPoint.zero
        var size = CGSize.zero
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, kAXPositionAttribute as CFString, &value) == .success,
              let v = value, CFGetTypeID(v) == AXValueGetTypeID(),
              AXValueGetValue(v as! AXValue, .cgPoint, &origin)
        else { return nil }
        value = nil
        guard AXUIElementCopyAttributeValue(ax, kAXSizeAttribute as CFString, &value) == .success,
              let v = value, CFGetTypeID(v) == AXValueGetTypeID(),
              AXValueGetValue(v as! AXValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: origin, size: size)
    }

    /// Apply a frame. Position is set twice around the size change because apps
    /// can clamp size changes and shift the origin (same trick Rectangle uses).
    @discardableResult
    func setFrame(_ ax: AXUIElement, to frame: CGRect) -> Bool {
        var origin = frame.origin
        var size = frame.size
        var ok = true
        if let pv = AXValueCreate(.cgPoint, &origin) {
            ok = AXUIElementSetAttributeValue(ax, kAXPositionAttribute as CFString, pv) == .success && ok
        }
        if let sv = AXValueCreate(.cgSize, &size) {
            ok = AXUIElementSetAttributeValue(ax, kAXSizeAttribute as CFString, sv) == .success && ok
        }
        if let pv = AXValueCreate(.cgPoint, &origin) {
            ok = AXUIElementSetAttributeValue(ax, kAXPositionAttribute as CFString, pv) == .success && ok
        }
        return ok
    }

    // MARK: Foreground

    /// Activate the owning app and raise the window, so centering brings the
    /// window to the front.
    func bringToFront(pid: pid_t, windowID: CGWindowID) {
        if let app = NSRunningApplication(processIdentifier: pid) {
            app.activate(options: [.activateIgnoringOtherApps])
        }
        if let ax = axElement(pid: pid, windowID: windowID) {
            AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
        }
    }

    /// The AX-focused window of the frontmost application, if it belongs to
    /// another app. Its frame is read from the Accessibility API.
    func focusedWindow() -> WindowInfo? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = app.processIdentifier
        guard pid != ownPID else { return nil }
        let axApp = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        let window = value as! AXUIElement
        var wid: CGWindowID = 0
        guard _AXUIElementGetWindow(window, &wid) == .success,
              let frame = frame(of: window) else { return nil }
        axCache[wid] = window
        return WindowInfo(pid: pid, windowID: wid, frame: frame,
                          title: "", ownerName: app.localizedName ?? "")
    }

    func invalidate(windowID: CGWindowID) {
        axCache.removeValue(forKey: windowID)
    }
}