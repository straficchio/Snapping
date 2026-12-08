import AppKit
import CoreGraphics

/// Modifier combination that arms snapping while a window is being dragged.
/// Any non-empty subset of ⌘⌃⌥⇧ can be recorded, optionally with Caps Lock
/// (remapped to F18), so the setting is not tied to a fixed list.
struct DragModifier: Equatable {
    static let supported: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]

    let flags: CGEventFlags
    let capsLock: Bool

    init?(flags: CGEventFlags, capsLock: Bool = false) {
        let supported = flags.intersection(Self.supported)
        guard !supported.isEmpty || capsLock else { return nil }
        self.flags = supported
        self.capsLock = capsLock
    }

    private init(uncheckedFlags: CGEventFlags, capsLock: Bool = false) {
        flags = uncheckedFlags
        self.capsLock = capsLock
    }

    /// The old preference stored one of a fixed set of raw strings; read it
    /// once so existing users keep their choice.
    init?(legacy: String) {
        capsLock = false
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
    /// flags; strict matches only the recorded combination. Caps Lock is part
    /// of the combination only when it was recorded.
    func isHeld(in flags: CGEventFlags, strict: Bool = false,
                capsLockHeld: Bool = false) -> Bool {
        if capsLock && !capsLockHeld { return false }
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

    /// Compact symbol form for the custom menu hint, e.g. "⇪⌃⌥".
    var symbols: String {
        var s = capsLock ? "⇪" : ""
        if flags.contains(.maskControl) { s += "⌃" }
        if flags.contains(.maskAlternate) { s += "⌥" }
        if flags.contains(.maskShift) { s += "⇧" }
        if flags.contains(.maskCommand) { s += "⌘" }
        return s
    }

}

/// What the tiled-window markers show.
enum WindowMarks: String, CaseIterable {
    case off
    case tiles
    case tilesAndCenter

    var title: String {
        switch self {
        case .off:           return "Off"
        case .tiles:         return "Only tiles"
        case .tilesAndCenter: return "Tiles and center"
        }
    }
}

/// Persisted preferences: drag modifier, toggles, gaps, shortcuts.
final class Settings {
    static let shared = Settings()
    private let defaults: UserDefaults

    private enum Key {
        static let modifier = "dragModifier"
        static let strictModifier = "strictModifierMatching"
        static let constrainTileResize = "constrainTileResizeWithoutModifier"
        static let snapSharedResize = "snapSharedResizeToZones"
        static let restore = "restoreFrameWhenUnsnapping"
        static let gap = "gap"
        static let enabled = "snappingEnabled"
        static let adoptWindows = "adoptWindowsOnZones"
        static let adoptTolerance = "adoptTolerance"
        static let debugLogging = "debugLogging"
        static let windowMarks = "windowMarks"
        static let legacyMarkTiledWindows = "markTiledWindows"
        static let restoreDisplayLayouts = "restoreDisplayLayouts"
        static let modifierCapsLock = "dragModifierCapsLock"
        static let spaceIndicatorStyle = "spaceIndicatorStyle"
        static let spaceChooser = "spaceChooser"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.modifier: Int(DragModifier.defaultValue.flags.rawValue),
            Key.strictModifier: false,
            Key.constrainTileResize: true,
            Key.snapSharedResize: true,
            Key.restore: true,
            Key.gap: 8.0,
            Key.enabled: true,
            Key.adoptWindows: true,
            Key.adoptTolerance: 4.0,
            Key.debugLogging: false,
            Key.restoreDisplayLayouts: true,
            Key.modifierCapsLock: false,
            Key.spaceIndicatorStyle: SpaceIndicatorStyle.icon.rawValue,
            Key.spaceChooser: false,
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
            let capsLock = defaults.bool(forKey: Key.modifierCapsLock)
            if let number = stored as? NSNumber,
               let modifier = DragModifier(flags: CGEventFlags(rawValue: number.uint64Value),
                                            capsLock: capsLock) {
                return modifier
            }
            return .defaultValue
        }
        set {
            defaults.set(Int(newValue.flags.rawValue), forKey: Key.modifier)
            defaults.set(newValue.capsLock, forKey: Key.modifierCapsLock)
        }
    }

    /// Require the drag modifier to match exactly: holding an extra ⌘⌃⌥⇧ key
    /// does not arm snapping. Off by default, where any superset works.
    var strictModifierMatching: Bool {
        get { defaults.bool(forKey: Key.strictModifier) }
        set { defaults.set(newValue, forKey: Key.strictModifier) }
    }

    /// Whether the configured drag modifier is held, honouring strict matching.
    /// Caps Lock is part of the combination when it was recorded.
    func isDragModifierHeld(in flags: CGEventFlags, capsLockHeld: Bool = false) -> Bool {
        modifier.isHeld(in: flags, strict: strictModifierMatching,
                        capsLockHeld: capsLockHeld)
    }

    /// Any recorded shortcut uses Caps Lock.
    var hasCapsShortcut: Bool {
        [snapAllShortcut, bringToCenterShortcut, nextSpaceShortcut]
            .contains { $0?.capsLock == true }
    }

    /// Caps Lock (remapped to F18) is needed while any recording uses it, for
    /// the drag modifier or for a global shortcut.
    var usesCapsLockModifier: Bool {
        modifier.capsLock || hasCapsShortcut
    }

    /// What the menu shows next to "Snapping Active".
    var activeModifierSymbols: String {
        modifier.symbols
    }

    var restoreOnUnsnap: Bool {
        get { defaults.bool(forKey: Key.restore) }
        set { defaults.set(newValue, forKey: Key.restore) }
    }

    /// Treat a tiled edge drag without the drag modifier like the
    /// modifier-held constrained resize. On by default; when off, a shared
    /// edge keeps its native resize, while an edge facing a void still snaps
    /// into the offered zone.
    var constrainTileResizeWithoutModifier: Bool {
        get { defaults.bool(forKey: Key.constrainTileResize) }
        set { defaults.set(newValue, forKey: Key.constrainTileResize) }
    }

    /// Snap a shared edge between two tiles to the closest zone boundary
    /// instead of allowing any position. On by default.
    var snapSharedResizeToZones: Bool {
        get { defaults.bool(forKey: Key.snapSharedResize) }
        set { defaults.set(newValue, forKey: Key.snapSharedResize) }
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

    /// Dots on tiled windows and an outline around the centered one. Tiles and
    /// center by default. The old on/off preference migrates: off stays off,
    /// anything else becomes both markers.
    var windowMarks: WindowMarks {
        get {
            if let raw = defaults.string(forKey: Key.windowMarks),
               let marks = WindowMarks(rawValue: raw) {
                return marks
            }
            if defaults.object(forKey: Key.legacyMarkTiledWindows) != nil,
               !defaults.bool(forKey: Key.legacyMarkTiledWindows) {
                return .off
            }
            return .tilesAndCenter
        }
        set { defaults.set(newValue.rawValue, forKey: Key.windowMarks) }
    }

    /// Remember the tiled layout of each (display set, Space) and restore it
    /// when the display set returns. On by default: only windows that were
    /// already tiled move, and the setting can be turned off.
    var restoreDisplayLayouts: Bool {
        get { defaults.bool(forKey: Key.restoreDisplayLayouts) }
        set { defaults.set(newValue, forKey: Key.restoreDisplayLayouts) }
    }

    /// What the menu-bar item draws. Icon by default, so the menu bar keeps
    /// its original look until the user asks for desktop squares.
    var spaceIndicatorStyle: SpaceIndicatorStyle {
        get {
            guard let raw = defaults.string(forKey: Key.spaceIndicatorStyle),
                  let style = SpaceIndicatorStyle(rawValue: raw)
            else { return .icon }
            return style
        }
        set { defaults.set(newValue.rawValue, forKey: Key.spaceIndicatorStyle) }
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

    /// Cycles to the next Space on the display under the mouse. Unset by
    /// default; a cleared shortcut disables the action.
    var nextSpaceShortcut: Shortcut? {
        get { readOptionalShortcut("nextSpace") }
        set { writeShortcut("nextSpace", newValue) }
    }

    /// Replace the direct next-Space cycle with a task-switcher style chooser
    /// that needs a modifier plus a key. Off by default.
    var spaceChooserEnabled: Bool {
        get { defaults.bool(forKey: Key.spaceChooser) }
        set { defaults.set(newValue, forKey: Key.spaceChooser) }
    }

    private func readShortcut(_ name: String, fallback: Shortcut) -> Shortcut? {
        guard let keyCode = defaults.object(forKey: name + "KeyCode") as? Int else { return fallback }
        guard keyCode >= 0 else { return nil }   // cleared by the user
        let stored = UInt(truncatingIfNeeded: defaults.integer(forKey: name + "Modifiers"))
        let modifiers = NSEvent.ModifierFlags(rawValue: stored).intersection(Shortcut.supportedModifiers)
        let capsLock = defaults.bool(forKey: name + "CapsLock")
        // Anything the recorder could not have written counts as unset.
        guard keyCode <= 0xFFFF, !modifiers.isEmpty || capsLock else { return fallback }
        let storedDisplay = Self.sanitizedDisplay(defaults.string(forKey: name + "Display"))
        let display = Shortcut.keyName(for: keyCode) ?? storedDisplay ?? fallback.display
        return Shortcut(keyCode: keyCode, modifiers: modifiers.rawValue, display: display,
                        capsLock: capsLock)
    }

    private func readOptionalShortcut(_ name: String) -> Shortcut? {
        guard defaults.object(forKey: name + "KeyCode") != nil else { return nil }
        guard let keyCode = defaults.object(forKey: name + "KeyCode") as? Int,
              keyCode == Shortcut.modifierOnlyKeyCode
                || (keyCode >= 0 && keyCode <= 0xFFFF)
        else { return nil }
        let stored = UInt(truncatingIfNeeded: defaults.integer(forKey: name + "Modifiers"))
        let modifiers = NSEvent.ModifierFlags(rawValue: stored).intersection(Shortcut.supportedModifiers)
        let capsLock = defaults.bool(forKey: name + "CapsLock")
        guard !modifiers.isEmpty || capsLock else { return nil }
        if keyCode == Shortcut.modifierOnlyKeyCode {
            return Shortcut(keyCode: keyCode, modifiers: modifiers.rawValue,
                            display: "", capsLock: capsLock, modifierOnly: true)
        }
        let storedDisplay = Self.sanitizedDisplay(defaults.string(forKey: name + "Display"))
        let display = Shortcut.keyName(for: keyCode) ?? storedDisplay ?? "Key\(keyCode)"
        return Shortcut(keyCode: keyCode, modifiers: modifiers.rawValue, display: display,
                        capsLock: capsLock)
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
        defaults.set(shortcut?.capsLock ?? false, forKey: name + "CapsLock")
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
