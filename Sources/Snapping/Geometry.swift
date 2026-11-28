import AppKit
import CoreGraphics

/// Coordinate helpers.
///
/// We work in "CG coordinates" everywhere: global, top-left origin, y growing
/// downward — the coordinate system of CGEvent locations, CGWindowList bounds
/// and the Accessibility API. NSScreen/NSWindow use bottom-left origin, so we
/// convert only at the AppKit boundary (the preview HUD).
enum Geometry {
    /// Height of the primary (menu-bar) screen; the anchor for both coordinate systems.
    static var primaryHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? 0
    }

    /// CG (top-left origin) -> AppKit (bottom-left origin).
    static func toNS(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// AppKit (bottom-left origin) -> CG (top-left origin).
    static func toCG(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func screenNumber(of screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) ?? 0
    }

    /// Radius of the system's rounded window corners. The centered-window
    /// border and the diagonal corner cursor follow it.
    static var windowCornerRadius: CGFloat {
        if #available(macOS 26.0, *) { return 14 }
        return 11
    }

    /// Screen containing the point, with a nearest-screen fallback so the mouse
    /// never "falls between" displays.
    static func screen(containing point: CGPoint) -> NSScreen? {
        let screens = NSScreen.screens
        for s in screens where toCG(s.frame).contains(point) { return s }
        // Fallback: clamp to the nearest screen by edge distance.
        var best: NSScreen?
        var bestDist = CGFloat.greatestFiniteMagnitude
        for s in screens {
            let f = toCG(s.frame)
            let dx = max(f.minX - point.x, 0, point.x - f.maxX)
            let dy = max(f.minY - point.y, 0, point.y - f.maxY)
            let d = dx * dx + dy * dy
            if d < bestDist { bestDist = d; best = s }
        }
        return best
    }
}