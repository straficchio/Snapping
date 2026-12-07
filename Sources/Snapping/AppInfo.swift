import Foundation

/// Single source of truth for the app version, read from the bundle when
/// available (falling back for direct-binary runs).
enum AppInfo {
    static let version: String = {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.11"
    }()
}
