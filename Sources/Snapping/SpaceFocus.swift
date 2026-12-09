import CoreGraphics

/// Which window should take focus when the app lands on a Space.
///
/// Returning to a Space should put the user back where they were, not on
/// whatever happens to be on top. The window last focused in that Space wins
/// while it still exists there; otherwise the frontmost window that is not
/// already in front, so the focus change also reaches the Dock.
enum SpaceFocus {
    /// - Parameters:
    ///   - windows: the windows of the Space, front to back.
    ///   - remembered: the window last focused in this Space, if any.
    ///   - frontPID: the process that is frontmost right now.
    static func target(onSpace windows: [WindowInfo],
                       remembered: CGWindowID?,
                       frontPID: pid_t?) -> WindowInfo? {
        guard !windows.isEmpty else { return nil }
        if let remembered, let window = windows.first(where: { $0.windowID == remembered }) {
            return window
        }
        return windows.first { $0.pid != frontPID } ?? windows[0]
    }
}
