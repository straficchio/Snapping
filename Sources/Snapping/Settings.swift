import AppKit
import CoreGraphics

/// Modifier that arms snapping while a window is being dragged.
/// The "drag modifier": plain Option conflicts with macOS Sequoia's
/// built-in tiling, so pairs are offered as defaults.
enum DragModifier: String, CaseIterable {
    case option, control, shift, command
    case controlOption, commandOption, controlShift, commandShift

    var requiredFlags: CGEventFlags {
        switch self {
        case .option:        return .maskAlternate
        case .control:       return .maskControl
        case .shift:         return .maskShift
        case .command:       return .maskCommand
        case .controlOption: return [.maskControl, .maskAlternate]
        case .commandOption: return [.maskCommand, .maskAlternate]
        case .controlShift:  return [.maskControl, .maskShift]
        case .commandShift:  return [.maskCommand, .maskShift]
        }
    }

    var label: String {
        switch self {
        case .option:        return "⌥ Option"
        case .control:       return "⌃ Control"
        case .shift:         return "⇧ Shift"
        case .command:       return "⌘ Command"
        case .controlOption: return "⌃⌥ Control-Option"
        case .commandOption: return "⌘⌥ Command-Option"
        case .controlShift:  return "⌃⇧ Control-Shift"
        case .commandShift:  return "⌘⇧ Command-Shift"
        }
    }

    func isHeld(in flags: CGEventFlags) -> Bool {
        flags.contains(requiredFlags)
    }
}

/// Persisted preferences: drag modifier, side-tile toggle, menu-bar fill
/// toggle, gaps, …
final class Settings {
    static let shared = Settings()
    private let defaults = UserDefaults.standard

    private enum Key {
        static let modifier = "dragModifier"
        static let sideTile = "dragWindowsToScreenSideToTile"
        static let topFill = "dragWindowsToMenuBarToFillScreen"
        static let restore = "restoreFrameWhenUnsnapping"
        static let gap = "gap"
        static let edgeThreshold = "edgeThreshold"
        static let showZoneMap = "showZoneMap"
    }

    init() {
        defaults.register(defaults: [
            Key.modifier: DragModifier.controlOption.rawValue,
            Key.sideTile: true,
            Key.topFill: true,
            Key.restore: true,
            Key.gap: 8.0,
            Key.edgeThreshold: 12.0,
            Key.showZoneMap: true,
        ])
    }

    var modifier: DragModifier {
        get { DragModifier(rawValue: defaults.string(forKey: Key.modifier) ?? "") ?? .controlOption }
        set { defaults.set(newValue.rawValue, forKey: Key.modifier) }
    }

    var sideTileEnabled: Bool {
        get { defaults.bool(forKey: Key.sideTile) }
        set { defaults.set(newValue, forKey: Key.sideTile) }
    }

    var topFillEnabled: Bool {
        get { defaults.bool(forKey: Key.topFill) }
        set { defaults.set(newValue, forKey: Key.topFill) }
    }

    var restoreOnUnsnap: Bool {
        get { defaults.bool(forKey: Key.restore) }
        set { defaults.set(newValue, forKey: Key.restore) }
    }

    /// Draw all snap targets as faint outlines while dragging (the
    /// full-screen zone-map overlay).
    var showZoneMap: Bool {
        get { defaults.bool(forKey: Key.showZoneMap) }
        set { defaults.set(newValue, forKey: Key.showZoneMap) }
    }

    /// Outer margin and inner gap between tiled windows, in points.
    var gap: CGFloat {
        get { CGFloat(defaults.double(forKey: Key.gap)) }
        set { defaults.set(Double(newValue), forKey: Key.gap) }
    }

    /// Width of the screen-edge band that triggers side tiling.
    /// Width of the screen-edge band that triggers side tiling.
    var edgeThreshold: CGFloat {
        get { CGFloat(defaults.double(forKey: Key.edgeThreshold)) }
        set { defaults.set(Double(newValue), forKey: Key.edgeThreshold) }
    }

    /// Top-edge band that triggers fill-screen: 50 pt.
    let topEdgeBand: CGFloat = 50

    /// Fraction of a tiled window's region that acts as a split hover band.
    /// Fraction of a tiled region that acts as a split hover band: 25%.
    let splitBandFraction: CGFloat = 0.25

    /// Minimum window size enforced by constrained / center / edge resizing
    /// Enforced by constrained / center / edge resizing.
    let minWindowWidth: CGFloat = 200
    let minWindowHeight: CGFloat = 120

    /// Hot zone around a window frame edge that starts a resize drag.
    let edgeBand: CGFloat = 5

    /// Title-bar band for the modifier-double-click center action.
    let titleBarBand: CGFloat = 30

    /// Size of a centered window as a fraction of the screen, keeping the
    /// screen's own proportions.
    let centerFraction: CGFloat = 0.80
}