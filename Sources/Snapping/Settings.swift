import AppKit
import CoreGraphics

/// Modifier combination that arms snapping while a window is being dragged.
/// Any non-empty subset of ⌘⌃⌥⇧ can be recorded, so the setting is not tied
/// to a fixed list.
struct DragModifier: Equatable {
    static let supported: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]

    let flags: CGEventFlags

    init?(flags: CGEventFlags) {
        let supported = flags.intersection(Self.supported)
        guard !supported.isEmpty else { return nil }
        self.flags = supported
    }

    private init(uncheckedFlags: CGEventFlags) {
        flags = uncheckedFlags
    }

    /// The old preference stored one of a fixed set of raw strings; read it
    /// once so existing users keep their choice.
    init?(legacy: String) {
        switch legacy {
        case "option":        flags = .maskAlternate
        case "control":       flags = .maskControl
        case "shift":         flags = .maskShift
        case "command":       flags = .maskCommand
        case "controlOption": flags = [.maskControl, .maskAlternate]
        case "commandOption": flags = [.maskCommand, .maskAlternate]
        case "controlShift":  flags = [.maskControl, .maskShift]
        case "commandShift":  flags = [.maskCommand, .maskShift]
        default: return nil
        }
    }

    static let defaultValue = DragModifier(uncheckedFlags: .maskCommand)

    /// Non-strict (the default) matches any combination that contains these
    /// flags; strict matches only the recorded combination, ignoring unrelated
    /// bits such as Caps Lock.
    func isHeld(in flags: CGEventFlags, strict: Bool = false) -> Bool {
        if strict {
            return flags.intersection(Self.supported) == self.flags
        }
        return flags.contains(self.flags)
    }

    /// Whether this modifier involves Option (which can collide with macOS's
    /// "Hold option key while dragging windows to tile" setting).
    var includesOption: Bool {
        flags.contains(.maskAlternate)
    }

    /// Compact symbol form for the custom menu hint, e.g. "⌃⌥".
    var symbols: String {
        var s = ""
        if flags.contains(.maskControl) { s += "⌃" }
        if flags.contains(.maskAlternate) { s += "⌥" }
        if flags.contains(.maskShift) { s += "⇧" }
        if flags.contains(.maskCommand) { s += "⌘" }
        return s
    }

}

/// Persisted preferences: drag modifier, toggles, gaps, shortcuts.
final class Settings {
    static let shared = Settings()
    private let defaults: UserDefaults

    private enum Key {
        static let modifier = "dragModifier"
        static let strictModifier = "strictModifierMatching"
        static let restore = "restoreFrameWhenUnsnapping"
        static let gap = "gap"
        static let showZoneMap = "showZoneMap"
        static let enabled = "snappingEnabled"
        static let snapEdge = "snapEdgeToZones"
        static let adoptWindows = "adoptWindowsOnZones"
        static let adoptTolerance = "adoptTolerance"
        static let debugLogging = "debugLogging"
        static let markTiledWindows = "markTiledWindows"
        static let restoreDisplayLayouts = "restoreDisplayLayouts"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.modifier: Int(DragModifier.defaultValue.flags.rawValue),
            Key.strictModifier: false,
            Key.restore: true,
            Key.gap: 8.0,
            Key.showZoneMap: false,
            Key.enabled: true,
            Key.snapEdge: false,
            Key.adoptWindows: true,
            Key.adoptTolerance: 4.0,
            Key.debugLogging: false,
            Key.markTiledWindows: true,
            Key.restoreDisplayLayouts: true,
        ])
    }

    /// Master switch; false temporarily stops the event tap.
    var snappingEnabled: Bool {
        get { defaults.bool(forKey: Key.enabled) }
        set { defaults.set(newValue, forKey: Key.enabled) }
    }

    var modifier: DragModifier {
        get {
            let stored = defaults.object(forKey: Key.modifier)
            if let legacy = stored as? String, let modifier = DragModifier(legacy: legacy) {
                return modifier
            }
            if let number = stored as? NSNumber,
               let modifier = DragModifier(flags: CGEventFlags(rawValue: number.uint64Value)) {
                return modifier
            }
            return .defaultValue
        }
        set { defaults.set(Int(newValue.flags.rawValue), forKey: Key.modifier) }
    }

    /// Require the drag modifier to match exactly: holding an extra ⌘⌃⌥⇧ key
    /// does not arm snapping. Off by default, where any superset works.
    var strictModifierMatching: Bool {
        get { defaults.bool(forKey: Key.strictModifier) }
        set { defaults.set(newValue, forKey: Key.strictModifier) }
    }

    /// Whether the configured drag modifier is held, honouring strict matching.
    func isDragModifierHeld(in flags: CGEventFlags) -> Bool {
        modifier.isHeld(in: flags, strict: strictModifierMatching)
    }

    var restoreOnUnsnap: Bool {
        get { defaults.bool(forKey: Key.restore) }
        set { defaults.set(newValue, forKey: Key.restore) }
    }

    /// Draw all snap targets as faint outlines while dragging.
    var showZoneMap: Bool {
        get { defaults.bool(forKey: Key.showZoneMap) }
        set { defaults.set(newValue, forKey: Key.showZoneMap) }
    }

    /// While resizing an unsnapped (free) window, snap its dragged edge to the
    /// nearest landing-zone edge. Off by default: free windows keep the app's
    /// native edge resize.
    var snapEdgeToZones: Bool {
        get { defaults.bool(forKey: Key.snapEdge) }
        set { defaults.set(newValue, forKey: Key.snapEdge) }
    }

    /// Outer margin and inner gap between tiled windows, in points.
    var gap: CGFloat {
        get { length(Key.gap, fallback: 8) }
        set { defaults.set(Double(newValue), forKey: Key.gap) }
    }

    /// Treat windows that are already on a landing zone as tiled when the app
    /// starts. On by default: the layout is what it looks like.
    var adoptWindows: Bool {
        get { defaults.bool(forKey: Key.adoptWindows) }
        set { defaults.set(newValue, forKey: Key.adoptWindows) }
    }

    /// How far (points) a window's edges may be from a zone's edges for the
    /// window to count as already on it.
    var adoptTolerance: CGFloat {
        get { length(Key.adoptTolerance, fallback: 4) }
        set { defaults.set(Double(newValue), forKey: Key.adoptTolerance) }
    }

    /// Write the action log to ~/Library/Logs/Snapping.log. Off by default:
    /// the log records clicks and window moves, and is meant for a bug hunt.
    var debugLogging: Bool {
        get { defaults.bool(forKey: Key.debugLogging) }
        set { defaults.set(newValue, forKey: Key.debugLogging) }
    }

    /// Show a small dot at the top-left corner of every tiled window.
    var markTiledWindows: Bool {
        get { defaults.bool(forKey: Key.markTiledWindows) }
        set { defaults.set(newValue, forKey: Key.markTiledWindows) }
    }

    /// Remember the tiled layout of each (display set, Space) and restore it
    /// when the display set returns. On by default: only windows that were
    /// already tiled move, and the setting can be turned off.
    var restoreDisplayLayouts: Bool {
        get { defaults.bool(forKey: Key.restoreDisplayLayouts) }
        set { defaults.set(newValue, forKey: Key.restoreDisplayLayouts) }
    }

    /// Stored values can be edited outside the app: keep lengths finite and
    /// within a sane range, whatever the preferences file says.
    private func length(_ key: String, fallback: CGFloat) -> CGFloat {
        let value = defaults.double(forKey: key)
        return value.isFinite ? CGFloat(min(max(value, 0), 64)) : fallback
    }

    // MARK: Shortcuts

    var snapAllShortcut: Shortcut? {
        get { readShortcut("snapAll", fallback: .defaultSnapAll) }
        set { writeShortcut("snapAll", newValue) }
    }

    var bringToCenterShortcut: Shortcut? {
        get { readShortcut("bringToCenter", fallback: .defaultBringToCenter) }
        set { writeShortcut("bringToCenter", newValue) }
    }

    private func readShortcut(_ name: String, fallback: Shortcut) -> Shortcut? {
        guard let keyCode = defaults.object(forKey: name + "KeyCode") as? Int else { return fallback }
        guard keyCode >= 0 else { return nil }   // cleared by the user
        let stored = UInt(truncatingIfNeeded: defaults.integer(forKey: name + "Modifiers"))
        let modifiers = NSEvent.ModifierFlags(rawValue: stored).intersection(Shortcut.supportedModifiers)
        // Anything the recorder could not have written counts as unset.
        guard keyCode <= 0xFFFF, !modifiers.isEmpty else { return fallback }
        let display = Self.sanitizedDisplay(defaults.string(forKey: name + "Display"))
            ?? fallback.display
        return Shortcut(keyCode: keyCode, modifiers: modifiers.rawValue, display: display)
    }

    /// What the recorder writes is one character or "Key<code>", so anything
    /// else (a long string, control characters) is not shown in the menu.
    private static func sanitizedDisplay(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty, trimmed.count <= 8,
              trimmed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        if trimmed.count == 1 { return trimmed }
        if trimmed.hasPrefix("Key"), trimmed.dropFirst(3).allSatisfy(\.isNumber) { return trimmed }
        return nil
    }

    private func writeShortcut(_ name: String, _ shortcut: Shortcut?) {
        defaults.set(shortcut?.keyCode ?? -1, forKey: name + "KeyCode")
        defaults.set(Int(shortcut?.modifiers ?? 0), forKey: name + "Modifiers")
        defaults.set(shortcut?.display ?? "", forKey: name + "Display")
    }

    // MARK: Fixed tuning

    /// Top-edge band that triggers fill-screen: 50 pt.
    let topEdgeBand: CGFloat = 50

    /// Fraction of a tiled region that acts as a split hover band: 25%.
    let splitBandFraction: CGFloat = 0.25

    /// Minimum window size enforced by constrained / center / edge resizing.
    let minWindowWidth: CGFloat = 200
    let minWindowHeight: CGFloat = 120

    /// Hot zone around a window frame edge that starts a resize drag.
    let edgeBand: CGFloat = 5

    /// Magnetic distance (points) within which a resize edge snaps to the
    /// nearest landing-zone edge.
    let snapTolerance: CGFloat = 10

    /// Title-bar band for the modifier-double-click center action.
    let titleBarBand: CGFloat = 30

    /// Size of a centered window as a fraction of the screen, keeping the
    /// screen's own proportions.
    let centerFraction: CGFloat = 0.80
}
