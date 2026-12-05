import AppKit

/// Recognises a modifier pressed and released without any other input.
///
/// The event tap feeds it the current modifier state on every flags event and
/// on Caps Lock's F18 key down/up. `markUsed()` cancels the tap when a key or
/// mouse button shows the modifier was used for something else.
struct ModifierTapDetector {
    struct Tap: Equatable {
        let modifiers: NSEvent.ModifierFlags
        let capsLock: Bool
    }

    /// A held modifier is not a tap after this long.
    static let maximumDuration: TimeInterval = 0.5

    private var candidate: Tap?
    private var used = false
    private var startedAt: TimeInterval?

    /// Feed the held modifier state. Returns the completed tap when the last
    /// modifier is released without the tap having been used.
    mutating func update(flags: NSEvent.ModifierFlags, capsLock: Bool,
                         at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Tap? {
        let supported = flags.intersection(Shortcut.supportedModifiers)
        if supported.isEmpty && !capsLock {
            defer {
                candidate = nil
                used = false
                startedAt = nil
            }
            guard !used, let candidate, let startedAt,
                  now - startedAt <= Self.maximumDuration else { return nil }
            return candidate
        }
        let current = candidate ?? Tap(modifiers: [], capsLock: false)
        if candidate == nil { startedAt = now }
        candidate = Tap(modifiers: current.modifiers.union(supported),
                        capsLock: current.capsLock || capsLock)
        return nil
    }

    /// A key or mouse action used the held modifier, so its release is not a tap.
    mutating func markUsed() {
        if candidate != nil { used = true }
    }

    mutating func reset() {
        candidate = nil
        used = false
        startedAt = nil
    }

    static func matches(_ shortcut: Shortcut?, tap: Tap) -> Bool {
        guard let shortcut, shortcut.modifierOnly else { return false }
        return shortcut.modifierFlags == tap.modifiers
            && shortcut.capsLock == tap.capsLock
    }
}
