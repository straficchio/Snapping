import AppKit
import CoreGraphics
import SkyLightBridge

/// One invisible window, kept only to be moved to the Space being shown.
///
/// The Dock updates its own idea of the current desktop only for switches it
/// performs. A switch made through SkyLight moves WindowServer, but the Dock
/// can stay on the old desktop, and then Mission Control and the swipe base are
/// wrong until something else moves it. Activating the owner of a window makes
/// the system resolve "this application has windows here" and follow that
/// window's Space, so the repair is to move this window to the destination and
/// activate the app.
///
/// Measured constraints on macOS 27: the window must be titled (a borderless
/// window is not counted at all), it may be fully transparent and small, and a
/// menu-bar app activating itself does not take focus from the user's app.
final class SpaceKeeper {
    private let window: NSWindow
    private var loaded = false

    init?() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 64, height: 64),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Snapping"
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.orderFrontRegardless()
        loaded = SkyLightBridgeLoad()
        if !loaded {
            window.close()
            return nil
        }
    }

    var windowID: CGWindowID { CGWindowID(window.windowNumber) }

    /// Move the window to `space` and activate, so the Dock follows it there.
    /// With the Dock already in step this resolves to the Space it is on and
    /// does nothing visible.
    @discardableResult
    func repair(_ space: UInt64) -> Bool {
        guard loaded, window.windowNumber != 0 else { return false }
        var identifier = UInt64(window.windowNumber)
        let moved = withUnsafePointer(to: &identifier) {
            SkyLightBridgeMoveWindowsToSpace($0, 1, space)
        }
        NSApp.activate(ignoringOtherApps: true)
        return moved
    }
}
