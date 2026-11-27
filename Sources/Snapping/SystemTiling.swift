import Foundation

/// macOS's own window-tiling switches (System Settings → Desktop & Dock →
/// Windows). They are all enabled by default, so a missing preference key means
/// "on"; only an explicitly stored false disables one.
enum SystemTiling {
    private static let domain = "com.apple.WindowManager" as CFString

    /// "Drag windows to left or right edge of screen to tile"
    static var edgeDragTilingEnabled: Bool { bool("EnableTilingByEdgeDrag") }

    /// "Hold option key while dragging windows to tile"
    static var optionAcceleratorEnabled: Bool { bool("EnableTilingOptionAccelerator") }

    private static func bool(_ key: String) -> Bool {
        // Window tiling arrived with macOS 15. Before that there is no key and
        // no switch, and nothing to warn about.
        guard #available(macOS 15, *) else { return false }
        if let value = CFPreferencesCopyAppValue(key as CFString, domain) as? NSNumber {
            return value.boolValue
        }
        return true
    }
}
