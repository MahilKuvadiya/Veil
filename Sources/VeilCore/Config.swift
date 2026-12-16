import Foundation

/// Every user setting Veil has, with its default and validation. The `veil
/// config` command and the app both go through this, so a value the command
/// accepts is always one the app understands.
public enum ConfigKey: String, CaseIterable, Sendable {
    case composeHotkey = "compose-hotkey"
    case peekHotkey = "peek-hotkey"
    case peekMode = "peek-mode"
    case pauseHotkey = "pause-hotkey"
    case theme
    case autostart

    public var defaultValue: String {
        switch self {
        case .composeHotkey: "cmd+option+e"
        case .peekHotkey: "cmd+option+o"
        case .peekMode: "hold"
        case .pauseHotkey: "cmd+option+p"
        case .theme: "system"
        case .autostart: "on"
        }
    }

    public var summary: String {
        switch self {
        case .composeHotkey: "Shortcut that opens the box for writing an encrypted message"
        case .peekHotkey: "Shortcut that shows the original encrypted text instead of the cards"
        case .peekMode: "hold: original text while the shortcut is held · toggle: press to switch"
        case .pauseHotkey: "Shortcut that pauses or resumes Veil"
        case .theme: "Card colours: system, light or dark"
        case .autostart: "Start Veil when you log in: on or off"
        }
    }

    public var isHotkey: Bool {
        self == .composeHotkey || self == .peekHotkey || self == .pauseHotkey
    }

    /// Storage key in the app's preferences.
    public var defaultsKey: String { "config." + rawValue }

    public enum ValidationError: Error, Equatable, CustomStringConvertible {
        case invalid(key: String, value: String, reason: String)
        public var description: String {
            switch self {
            case let .invalid(key, value, reason): "Can't set \(key) to \"\(value)\": \(reason)"
            }
        }
    }

    /// Checks a value and returns it in canonical form ("CMD+Opt+E" becomes
    /// "cmd+option+e").
    public func normalize(_ raw: String) throws -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch self {
        case .composeHotkey, .peekHotkey, .pauseHotkey:
            if value.lowercased() == "off" || value.lowercased() == "none" { return "off" }
            do {
                return try Hotkey(value).description
            } catch let error as Hotkey.ParseError {
                throw ValidationError.invalid(key: rawValue, value: raw, reason: error.description)
            }
        case .peekMode:
            return try oneOf(value, ["hold", "toggle"])
        case .theme:
            return try oneOf(value, ["system", "light", "dark"])
        case .autostart:
            let v = value.lowercased()
            if ["on", "yes", "true", "1"].contains(v) { return "on" }
            if ["off", "no", "false", "0"].contains(v) { return "off" }
            throw ValidationError.invalid(key: rawValue, value: raw, reason: "use on or off")
        }
    }

    private func oneOf(_ value: String, _ options: [String]) throws -> String {
        let v = value.lowercased()
        guard options.contains(v) else {
            throw ValidationError.invalid(key: rawValue, value: value, reason: "use one of: \(options.joined(separator: ", "))")
        }
        return v
    }

    /// Two shortcuts set to the same keys would make one of them unreachable.
    public static func hotkeyConflict(in values: [ConfigKey: String]) -> (ConfigKey, ConfigKey)? {
        let hotkeys = allCases.filter(\.isHotkey)
        for (i, a) in hotkeys.enumerated() {
            for b in hotkeys[(i + 1)...] {
                let va = values[a] ?? a.defaultValue, vb = values[b] ?? b.defaultValue
                if va != "off", va == vb { return (a, b) }
            }
        }
        return nil
    }
}
