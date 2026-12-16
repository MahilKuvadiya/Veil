import Foundation

/// A global keyboard shortcut written as text, e.g. "cmd+option+e",
/// "ctrl+shift+space" or "cmd+f12". Parsed into a macOS virtual key code and
/// Carbon modifier flags.
///
/// Key codes are physical key positions on a US (ANSI) layout: "e" means the
/// key where E is on a US keyboard.
public struct Hotkey: Equatable, Sendable, CustomStringConvertible {
    public struct Modifiers: OptionSet, Sendable, Hashable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let command = Modifiers(rawValue: 1 << 0)
        public static let option = Modifiers(rawValue: 1 << 1)
        public static let control = Modifiers(rawValue: 1 << 2)
        public static let shift = Modifiers(rawValue: 1 << 3)

        /// Carbon's cmdKey, optionKey, controlKey, shiftKey.
        public var carbonFlags: Int {
            var flags = 0
            if contains(.command) { flags |= 0x0100 }
            if contains(.shift) { flags |= 0x0200 }
            if contains(.option) { flags |= 0x0800 }
            if contains(.control) { flags |= 0x1000 }
            return flags
        }
    }

    public let keyCode: Int
    public let key: String
    public let modifiers: Modifiers

    public enum ParseError: Error, Equatable, CustomStringConvertible {
        case empty
        case unknownPart(String)
        case noKey
        case twoKeys(String, String)
        case needsModifier

        public var description: String {
            switch self {
            case .empty: "The shortcut is empty."
            case .unknownPart(let p): "\"\(p)\" isn't a key or modifier. Use cmd, option, ctrl, shift and one key, e.g. cmd+option+e."
            case .noKey: "The shortcut has modifiers but no key, e.g. add +e."
            case .twoKeys(let a, let b): "A shortcut has one key, not both \"\(a)\" and \"\(b)\"."
            case .needsModifier: "Add cmd, option or ctrl, so the shortcut doesn't fire while typing (e.g. cmd+option+e). F-keys can be used alone."
            }
        }
    }

    public init(_ text: String) throws {
        let parts = text.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .split(separator: "+", omittingEmptySubsequences: false)
            .map(String.init)
        guard !(parts.count == 1 && parts[0].isEmpty) else { throw ParseError.empty }

        var modifiers: Modifiers = []
        var key: (name: String, code: Int)?
        for part in parts {
            if let modifier = Self.modifierNames[part] {
                modifiers.insert(modifier)
            } else if let code = Self.keyCodes[part] {
                if let existing = key { throw ParseError.twoKeys(existing.name, part) }
                key = (part, code)
            } else if part.isEmpty, text.hasSuffix("+"), key == nil {
                // "cmd++" means the plus/equals key.
                key = ("=", Self.keyCodes["="]!)
            } else {
                throw ParseError.unknownPart(part)
            }
        }
        guard let key else { throw ParseError.noKey }
        let isFunctionKey = key.name.hasPrefix("f") && key.name.count > 1
        let hasRealModifier = !modifiers.subtracting(.shift).isEmpty
        guard hasRealModifier || isFunctionKey else { throw ParseError.needsModifier }
        self.keyCode = key.code
        self.key = key.name
        self.modifiers = modifiers
    }

    /// Canonical text form, e.g. "cmd+option+e".
    public var description: String {
        var parts: [String] = []
        if modifiers.contains(.command) { parts.append("cmd") }
        if modifiers.contains(.control) { parts.append("ctrl") }
        if modifiers.contains(.option) { parts.append("option") }
        if modifiers.contains(.shift) { parts.append("shift") }
        parts.append(key)
        return parts.joined(separator: "+")
    }

    /// Mac symbols, e.g. "⌥⌘E".
    public var symbols: String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        return s + (Self.keySymbols[key] ?? key.uppercased())
    }

    private static let modifierNames: [String: Modifiers] = [
        "cmd": .command, "command": .command, "⌘": .command,
        "opt": .option, "option": .option, "alt": .option, "⌥": .option,
        "ctrl": .control, "control": .control, "⌃": .control,
        "shift": .shift, "⇧": .shift,
    ]

    private static let keySymbols: [String: String] = [
        "space": "Space", "return": "↩", "enter": "↩", "tab": "⇥", "escape": "⎋", "esc": "⎋",
        "delete": "⌫", "up": "↑", "down": "↓", "left": "←", "right": "→",
    ]

    /// kVK_* virtual key codes (HIToolbox/Events.h), US ANSI positions.
    static let keyCodes: [String: Int] = {
        var codes: [String: Int] = [
            "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06, "x": 0x07,
            "c": 0x08, "v": 0x09, "b": 0x0B, "q": 0x0C, "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10,
            "t": 0x11, "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17, "=": 0x18,
            "9": 0x19, "7": 0x1A, "-": 0x1B, "8": 0x1C, "0": 0x1D, "]": 0x1E, "o": 0x1F, "u": 0x20,
            "[": 0x21, "i": 0x22, "p": 0x23, "l": 0x25, "j": 0x26, "'": 0x27, "k": 0x28, ";": 0x29,
            "\\": 0x2A, ",": 0x2B, "/": 0x2C, "n": 0x2D, "m": 0x2E, ".": 0x2F, "`": 0x32,
            "space": 0x31, "return": 0x24, "enter": 0x24, "tab": 0x30, "escape": 0x35, "esc": 0x35,
            "delete": 0x33, "up": 0x7E, "down": 0x7D, "left": 0x7B, "right": 0x7C,
        ]
        let functionKeys = [0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F,
                            0x69, 0x6B, 0x71, 0x6A, 0x40, 0x4F, 0x50, 0x5A]
        for (i, code) in functionKeys.enumerated() { codes["f\(i + 1)"] = code }
        return codes
    }()
}
