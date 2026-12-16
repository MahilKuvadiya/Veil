import Foundation
import VeilCore

/// Names shared by the menu-less app and the `veil` command, which are the
/// same binary running as two processes.
enum Shared {
    static let bundleID = "app.veil.mac"

    /// Cross-process notifications (DistributedNotificationCenter).
    enum Note {
        /// Settings changed with `veil config`, `veil pause` or `veil resume`.
        static let configChanged = Notification.Name("app.veil.mac.configChanged")
        /// `veil diagnose` asks the app to write a structure report. userInfo["path"].
        static let diagnoseRequest = Notification.Name("app.veil.mac.diagnoseRequest")
        /// The app finished the report. userInfo["path"], userInfo["error"].
        static let diagnoseDone = Notification.Name("app.veil.mac.diagnoseDone")
    }

    /// Facts the app writes so `veil status` / `veil doctor` can report them.
    enum Status {
        static let accessibilityGranted = "status.accessibilityGranted"
        /// [ConfigKey.rawValue: "ok" | "off" | error text]
        static let hotkeys = "status.hotkeys"
    }

    static let pausedKey = "state.paused"
    /// The key the secure message box used last (a key ID).
    static let lastKeyKey = "state.lastKey"
    static let peekingKey = "state.peeking"

    static func post(_ name: Notification.Name, _ userInfo: [String: String]? = nil) {
        DistributedNotificationCenter.default().postNotificationName(
            name, object: String(ProcessInfo.processInfo.processIdentifier),
            userInfo: userInfo, deliverImmediately: true)
    }
}

/// Current settings, read from the app's preferences with defaults applied.
struct Settings {
    var values: [ConfigKey: String]
    var paused: Bool

    static func load() -> Settings {
        let defaults = UserDefaults.standard
        var values: [ConfigKey: String] = [:]
        for key in ConfigKey.allCases {
            let stored = defaults.string(forKey: key.defaultsKey)
            values[key] = stored.flatMap { try? key.normalize($0) } ?? key.defaultValue
        }
        return Settings(values: values, paused: defaults.bool(forKey: Shared.pausedKey))
    }

    subscript(_ key: ConfigKey) -> String { values[key] ?? key.defaultValue }

    func hotkey(_ key: ConfigKey) -> Hotkey? {
        let value = self[key]
        return value == "off" ? nil : try? Hotkey(value)
    }

    static func set(_ key: ConfigKey, _ value: String) {
        if value == key.defaultValue {
            UserDefaults.standard.removeObject(forKey: key.defaultsKey)
        } else {
            UserDefaults.standard.set(value, forKey: key.defaultsKey)
        }
        // Flush before the change is announced to the app.
        UserDefaults.standard.synchronize()
    }
}
