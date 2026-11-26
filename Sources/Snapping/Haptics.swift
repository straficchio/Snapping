import AppKit

/// `.levelChange` at `.now` on snap commit and on candidate changes.
enum Haptics {
    static func levelChange() {
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }
}