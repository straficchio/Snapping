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
    let ownerName: String
    var alpha: Double = 1
}

/// One reading of the on-screen window list, shared by everything a single
/// mouse down needs so the list is queried once.
struct WindowSnapshot {
    /// Normal (layer 0) windows of other apps, front to back.
    let windows: [WindowInfo]
    /// Every on-screen window of other apps, any layer.
    let liveIDs: Set<CGWindowID>
    /// Our own normal windows, each with the number of `windows` in front of it.
    let ownWindows: [(inFront: Int, frame: CGRect)]

    /// Topmost visible normal window under the point.
    func window(at point: CGPoint) -> WindowInfo? {
        hitIndex(at: point).map { windows[$0] }
    }

    /// True when one of our own windows is what the user sees at the point.
    func isCoveredByOwnWindow(_ point: CGPoint) -> Bool {
        let hit = hitIndex(at: point) ?? windows.count
        return ownWindows.contains { $0.inFront <= hit && $0.frame.contains(point) }
    }

    /// True when any visible window (including our own) in front of `windowID`
    /// overlaps `rect`, or when `windowID` is not on screen.
    func isCovered(_ rect: CGRect, windowID: CGWindowID) -> Bool {
        guard let index = windows.firstIndex(where: { $0.windowID == windowID }) else { return true }
        let probe = rect.insetBy(dx: 1, dy: 1)
        if windows[..<index].contains(where: { $0.alpha >= WindowSystem.minVisibleAlpha && $0.frame.intersects(probe) }) {
            return true
        }
        return ownWindows.contains { $0.inFront <= index && $0.frame.intersects(probe) }
    }

    private func hitIndex(at point: CGPoint) -> Int? {
        windows.firstIndex { $0.alpha >= WindowSystem.minVisibleAlpha && $0.frame.contains(point) }
    }
}

/// Window inventory + frame control.
///
/// CGWindowList for discovery, the Accessibility API for reading and
/// writing frames.
final class WindowSystem {
    /// Outcome of writing a frame through the Accessibility API.
    enum FrameResult {
        case applied
        case refused        // the app rejected part of it (fixed size, minimum size, ...)
        case unresponsive   // the app did not answer in time; it may still apply it later
        case invalid        // the element no longer refers to a window
    }

    private var axCache: [CGWindowID: AXUIElement] = [:]
    private var prohibitedPIDs: [pid_t: Bool] = [:]
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    init() {
        applyMessagingTimeout()
    }

    /// Accessibility calls run inside the event tap callback, so an app that
    /// does not answer must not hold them for long. Set for the whole process.
    func applyMessagingTimeout() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)
    }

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

    static let minVisibleAlpha = 0.05

    func snapshot() -> WindowSnapshot {
        let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let raw = (CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]]) ?? []
        var windows: [WindowInfo] = []
        var liveIDs: Set<CGWindowID> = []
        var ownWindows: [(inFront: Int, frame: CGRect)] = []
        var seenPIDs: Set<pid_t> = []
        for info in raw {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t else { continue }
            if pid == ownPID {
                if info[kCGWindowLayer as String] as? Int == 0,
                   let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                   let frame = CGRect(dictionaryRepresentation: boundsDict) {
                    ownWindows.append((windows.count, frame))
                }
                continue
            }
            guard let owner = info[kCGWindowOwnerName as String] as? String,
                  !Self.excludedOwners.contains(owner),
                  let wid = info[kCGWindowNumber as String] as? CGWindowID
            else { continue }
            seenPIDs.insert(pid)
            let isProhibited = prohibitedPIDs[pid] ?? {
                let value = NSRunningApplication(processIdentifier: pid)?.activationPolicy == .prohibited
                prohibitedPIDs[pid] = value
                return value
            }()
            guard !isProhibited else { continue }
            liveIDs.insert(wid)
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: boundsDict)
            else { continue }
            windows.append(WindowInfo(
                pid: pid, windowID: wid, frame: frame,
                ownerName: owner,
                alpha: info[kCGWindowAlpha as String] as? Double ?? 1
            ))
        }
        if prohibitedPIDs.count > seenPIDs.count {
            prohibitedPIDs = prohibitedPIDs.filter { seenPIDs.contains($0.key) }
        }
        return WindowSnapshot(windows: windows, liveIDs: liveIDs, ownWindows: ownWindows)
    }

    /// Every existing window ID across all Spaces (not limited to on-screen).
    func allWindowIDs() -> Set<CGWindowID> {
        let raw = (CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        return Set(raw.compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
    }

    /// Current bounds of one window as the window server reports them, without
    /// calling into the owning app. Nil when the window is not on screen.
    func liveFrame(of windowID: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let boundsDict = list.first?[kCGWindowBounds as String] as? NSDictionary
        else { return nil }
        return CGRect(dictionaryRepresentation: boundsDict)
    }

    // MARK: Accessibility

    func axElement(pid: pid_t, windowID: CGWindowID, timeout: Float? = nil) -> AXUIElement? {
        if let cached = axCache[windowID] { return cached }
        let app = AXUIElementCreateApplication(pid)
        if let timeout { AXUIElementSetMessagingTimeout(app, timeout) }
        defer { if timeout != nil { AXUIElementSetMessagingTimeout(app, 0) } }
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
        readFrame(of: ax).frame
    }

    /// Like `frame(of:)`, and also tells a missing answer (`timedOut`) from
    /// any other failure.
    func readFrame(of ax: AXUIElement) -> (frame: CGRect?, timedOut: Bool) {
        var origin = CGPoint.zero
        var size = CGSize.zero
        var value: CFTypeRef?
        var error = AXUIElementCopyAttributeValue(ax, kAXPositionAttribute as CFString, &value)
        guard error == .success,
              let v = value, CFGetTypeID(v) == AXValueGetTypeID(),
              AXValueGetValue(v as! AXValue, .cgPoint, &origin)
        else { return (nil, error == .cannotComplete) }
        value = nil
        error = AXUIElementCopyAttributeValue(ax, kAXSizeAttribute as CFString, &value)
        guard error == .success,
              let v = value, CFGetTypeID(v) == AXValueGetTypeID(),
              AXValueGetValue(v as! AXValue, .cgSize, &size)
        else { return (nil, error == .cannotComplete) }
        return (CGRect(origin: origin, size: size), false)
    }

    /// Apply a frame. Position is set twice around the size change because apps
    /// can clamp size changes and shift the origin (same trick Rectangle uses).
    /// All three writes are normally sent, even after a failure. An app that
    /// is not answering still carries out what it was sent once it is free,
    /// but it keeps only the first few requests (five were measured) and
    /// drops the rest. So what is sent to such an app has to be rationed:
    /// - after a first write that timed out, the rest go out without waiting
    ///   for an answer, so a frame costs one timeout, not three;
    /// - with `stopAtTimeout` (drag events) nothing more is sent after that
    ///   first write, and the caller sends the final frame once, later.
    @discardableResult
    func setFrame(_ ax: AXUIElement, to frame: CGRect, stopAtTimeout: Bool = false,
                  timeout: Float? = nil) -> FrameResult {
        if let timeout { AXUIElementSetMessagingTimeout(ax, timeout) }
        defer { if timeout != nil { AXUIElementSetMessagingTimeout(ax, 0) } }
        var origin = frame.origin
        var size = frame.size
        var errors: [AXError] = []
        var timedOut = false
        func write(_ attribute: String, _ value: AXValue?) {
            guard let value, !(timedOut && stopAtTimeout) else { return }
            let error = AXUIElementSetAttributeValue(ax, attribute as CFString, value)
            errors.append(error)
            if error == .cannotComplete, !timedOut {
                timedOut = true
                if !stopAtTimeout { AXUIElementSetMessagingTimeout(ax, 0.05) }
            }
        }
        write(kAXPositionAttribute, AXValueCreate(.cgPoint, &origin))
        write(kAXSizeAttribute, AXValueCreate(.cgSize, &size))
        write(kAXPositionAttribute, AXValueCreate(.cgPoint, &origin))
        if timedOut, !stopAtTimeout {
            AXUIElementSetMessagingTimeout(ax, 0)   // 0: the process-wide value again
        }
        if errors.contains(.cannotComplete) { return .unresponsive }
        if errors.contains(.invalidUIElement) { return .invalid }
        return errors.allSatisfy { $0 == .success } ? .applied : .refused
    }

    /// Put a frame back after a cancelled resize. This runs on the event-tap
    /// callback's path, so a hung app may hold input for only 50 ms, and the
    /// frame is sent once without a read-back.
    func restoreFrame(_ ax: AXUIElement, to frame: CGRect) {
        _ = setFrame(ax, to: frame, stopAtTimeout: true, timeout: 0.05)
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
                          ownerName: app.localizedName ?? "")
    }

    func invalidate(windowID: CGWindowID) {
        axCache.removeValue(forKey: windowID)
    }

    /// Subroles that a tiling action must leave alone: dialogs, sheets and
    /// floating panels are not part of the grid.
    private static let excludedSubroles: Set<String> = [
        "AXDialog", "AXSystemDialog", "AXFloatingWindow", "AXSystemFloatingWindow", "AXSheet",
    ]

    /// True for a dialog, sheet, floating panel or a window in full screen:
    /// Snap All and Bring to Center skip these.
    func isExcludedFromTiling(_ ax: AXUIElement) -> Bool {
        // These run for every window of a batch action: bound the wait for an
        // app that stopped answering.
        AXUIElementSetMessagingTimeout(ax, 0.2)
        defer { AXUIElementSetMessagingTimeout(ax, 0) }
        if let subrole = stringAttribute(ax, kAXSubroleAttribute), Self.excludedSubroles.contains(subrole) {
            return true
        }
        return boolAttribute(ax, "AXFullScreen") == true
    }

    private func stringAttribute(_ ax: AXUIElement, _ name: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, name as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func boolAttribute(_ ax: AXUIElement, _ name: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, name as CFString, &value) == .success,
              let number = value as? NSNumber else { return nil }
        return number.boolValue
    }

    /// The frame a window actually has after a write. Apps clamp a size they
    /// will not take (Finder below ~316 pt) and some shift the origin, so the
    /// frame asked for is not always the frame in effect. The read is bounded
    /// so an app that stops answering cannot hold up the caller for a second.
    func frameAfterWrite(_ ax: AXUIElement) -> CGRect? {
        AXUIElementSetMessagingTimeout(ax, 0.2)
        defer { AXUIElementSetMessagingTimeout(ax, 0) }
        return readFrame(of: ax).frame
    }

    /// Forget elements of windows that are no longer on screen.
    func pruneCache(liveIDs: Set<CGWindowID>) {
        guard !axCache.isEmpty else { return }
        axCache = axCache.filter { liveIDs.contains($0.key) }
    }
}
