import AppKit
import Carbon.HIToolbox

/// A global keyboard shortcut: a virtual key code plus modifier flags.
struct Shortcut: Equatable {
    var keyCode: Int
    var modifiers: UInt          // NSEvent.ModifierFlags raw value
    var display: String          // key name, e.g. "S"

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

    /// Whether a combination may be recorded as a global shortcut. Shift alone
    /// types characters and extends selections, so it would swallow ordinary
    /// input everywhere; with a function key it is harmless.
    static func isRecordable(keyCode: Int, modifiers: NSEvent.ModifierFlags) -> Bool {
        let used = modifiers.intersection(supportedModifiers)
        if used.isEmpty { return false }
        if used == .shift { return functionKeys.contains(keyCode) }
        return true
    }

    /// e.g. "⌃⌥⇧⌘S"
    var displayText: String {
        let f = modifierFlags
        var s = ""
        if f.contains(.control) { s += "⌃" }
        if f.contains(.option) { s += "⌥" }
        if f.contains(.shift) { s += "⇧" }
        if f.contains(.command) { s += "⌘" }
        return s + display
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
        guard let shortcut else { return }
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