import AppKit
import Carbon.HIToolbox

/// A global keyboard shortcut: a virtual key code plus modifier flags.
struct Shortcut: Equatable {
    var keyCode: Int
    var modifiers: UInt          // NSEvent.ModifierFlags raw value
    var display: String          // key name, e.g. "S"
    /// Caps Lock (remapped to F18 while it is a modifier) is part of this
    /// shortcut. Such shortcuts are handled by the event tap, not Carbon.
    var capsLock: Bool = false
    /// A modifier pressed and released on its own, with no key. Only the
    /// Space switch uses this; the action fires on release.
    var modifierOnly: Bool = false

    /// Stored key code for a modifier-only shortcut. Normal key codes are
    /// non-negative; -1 means unset.
    static let modifierOnlyKeyCode = -2

    static let defaultSnapAll = Shortcut(keyCode: kVK_ANSI_S, modifiers: Shortcut.allModifiers, display: "S")
    static let defaultBringToCenter = Shortcut(keyCode: kVK_ANSI_T, modifiers: Shortcut.allModifiers, display: "T")

    static let supportedModifiers: NSEvent.ModifierFlags = [.command, .control, .shift, .option]

    /// ⌘⌃⇧⌥
    static let allModifiers: UInt = supportedModifiers.rawValue

    var modifierFlags: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: modifiers)
    }

    private static let functionKeys: Set<Int> = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
    ]

    /// Readable name for keys that do not produce a printable character.
    static func keyName(for keyCode: Int) -> String? {
        switch keyCode {
        case kVK_Return:        return "↩"
        case kVK_ANSI_KeypadEnter: return "⌤"
        case kVK_Tab:           return "⇥"
        case kVK_Space:         return "Space"
        case kVK_Delete:        return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_Escape:        return "⎋"
        case kVK_LeftArrow:     return "←"
        case kVK_RightArrow:    return "→"
        case kVK_DownArrow:     return "↓"
        case kVK_UpArrow:       return "↑"
        case kVK_Home:          return "↖"
        case kVK_End:           return "↘"
        case kVK_PageUp:        return "⇞"
        case kVK_PageDown:      return "⇟"
        case kVK_F1:  return "F1"
        case kVK_F2:  return "F2"
        case kVK_F3:  return "F3"
        case kVK_F4:  return "F4"
        case kVK_F5:  return "F5"
        case kVK_F6:  return "F6"
        case kVK_F7:  return "F7"
        case kVK_F8:  return "F8"
        case kVK_F9:  return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        case kVK_F15: return "F15"
        case kVK_F16: return "F16"
        case kVK_F17: return "F17"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        case kVK_F20: return "F20"
        default: return nil
        }
    }

    /// The name to show for a recorded key. Special keys use their glyph or
    /// F-number; printable keys use the character the user pressed.
    static func displayName(for keyCode: Int, characters: String) -> String {
        if let name = keyName(for: keyCode) { return name }
        let upper = characters.uppercased()
        if upper.count == 1,
           let scalar = upper.unicodeScalars.first,
           !CharacterSet.controlCharacters.contains(scalar) {
            return upper
        }
        return "Key\(keyCode)"
    }

    /// Whether a combination may be recorded as a global shortcut. Shift alone
    /// types characters and extends selections, so it would swallow ordinary
    /// input everywhere; with a function key it is harmless.
    static func isRecordable(keyCode: Int, modifiers: NSEvent.ModifierFlags) -> Bool {
        let used = modifiers.intersection(supportedModifiers)
        if used.isEmpty { return false }
        if used == .shift { return functionKeys.contains(keyCode) }
        return true
    }

    /// With Caps Lock as the modifier, plain keys are allowed: Caps itself is
    /// the modifier. Standard modifiers may still be added.
    static func isRecordable(keyCode: Int, modifiers: NSEvent.ModifierFlags,
                             capsLock: Bool) -> Bool {
        if capsLock { return true }
        return isRecordable(keyCode: keyCode, modifiers: modifiers)
    }

    /// e.g. "⌃⌥⇧⌘S" or just "⌃" for a modifier-only shortcut.
    var displayText: String {
        (capsLock ? "⇪" : "") + Self.symbols(for: modifierFlags)
            + (modifierOnly ? "" : display)
    }

    static func symbols(for flags: NSEvent.ModifierFlags) -> String {
        var s = ""
        if flags.contains(.control) { s += "⌃" }
        if flags.contains(.option) { s += "⌥" }
        if flags.contains(.shift) { s += "⇧" }
        if flags.contains(.command) { s += "⌘" }
        return s
    }

    var carbonModifiers: UInt32 {
        let f = modifierFlags
        var m: UInt32 = 0
        if f.contains(.command) { m |= UInt32(cmdKey) }
        if f.contains(.control) { m |= UInt32(controlKey) }
        if f.contains(.option) { m |= UInt32(optionKey) }
        if f.contains(.shift) { m |= UInt32(shiftKey) }
        return m
    }
}

/// Registers global hot keys with Carbon. Works regardless of the frontmost
/// app and needs no extra permissions.
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var actions: [UInt32: () -> Void] = [:]
    private var handler: EventHandlerRef?

    private init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let err = GetEventParameter(event,
                                        EventParamName(kEventParamDirectObject),
                                        EventParamType(typeEventHotKeyID),
                                        nil,
                                        MemoryLayout<EventHotKeyID>.size,
                                        nil,
                                        &hotKeyID)
            guard err == noErr else { return OSStatus(eventNotHandledErr) }
            Unmanaged<HotKeyCenter>.fromOpaque(userData).takeUnretainedValue().fire(hotKeyID.id)
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    func register(id: UInt32, shortcut: Shortcut?, action: @escaping () -> Void) {
        unregister(id: id)
        // A Caps Lock shortcut is matched by the event tap: Carbon cannot
        // express Caps as a modifier, and registering the bare key would
        // swallow ordinary typing.
        guard let shortcut, !shortcut.capsLock, !shortcut.modifierOnly else { return }
        guard let keyCode = UInt32(exactly: shortcut.keyCode) else {
            snapLog("hotkey \(id): key code \(shortcut.keyCode) out of range")
            return
        }
        actions[id] = action
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x534E_4150), id: id)  // 'SNAP'
        let status = RegisterEventHotKey(keyCode,
                                         shortcut.carbonModifiers,
                                         hotKeyID,
                                         GetApplicationEventTarget(),
                                         0,
                                         &ref)
        if status == noErr, let ref {
            refs[id] = ref
        } else {
            snapLog("hotkey \(id) registration failed (\(status))")
        }
    }

    func unregister(id: UInt32) {
        if let ref = refs.removeValue(forKey: id) {
            UnregisterEventHotKey(ref)
        }
        actions.removeValue(forKey: id)
    }

    private func fire(_ id: UInt32) {
        actions[id]?()
    }
}