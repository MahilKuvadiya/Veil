import XCTest
@testable import VeilCore

final class HotkeyTests: XCTestCase {
    func testParsesCommonShortcuts() throws {
        let e = try Hotkey("cmd+option+e")
        XCTAssertEqual(e.keyCode, 0x0E)
        XCTAssertEqual(e.modifiers, [.command, .option])
        XCTAssertEqual(e.modifiers.carbonFlags, 0x0100 | 0x0800)
        XCTAssertEqual(e.description, "cmd+option+e")
        XCTAssertEqual(e.symbols, "⌥⌘E")

        XCTAssertEqual(try Hotkey("Ctrl + Shift + Space").description, "ctrl+shift+space")
        XCTAssertEqual(try Hotkey("alt+cmd+O").keyCode, 0x1F)
        XCTAssertEqual(try Hotkey("f5").keyCode, 0x60)
        XCTAssertEqual(try Hotkey("⌥⌘e".replacingOccurrences(of: "⌥", with: "option+").replacingOccurrences(of: "⌘", with: "cmd+")).keyCode, 0x0E)
    }

    func testCanonicalFormIsStable() throws {
        for text in ["cmd+option+e", "option+cmd+e", "OPT+COMMAND+E"] {
            XCTAssertEqual(try Hotkey(text), try Hotkey("cmd+option+e"))
            XCTAssertEqual(try Hotkey(try Hotkey(text).description), try Hotkey(text))
        }
    }

    func testRejectsBadShortcuts() {
        XCTAssertThrowsError(try Hotkey("")) { XCTAssertEqual($0 as? Hotkey.ParseError, .empty) }
        XCTAssertThrowsError(try Hotkey("cmd+option")) { XCTAssertEqual($0 as? Hotkey.ParseError, .noKey) }
        XCTAssertThrowsError(try Hotkey("e")) { XCTAssertEqual($0 as? Hotkey.ParseError, .needsModifier) }
        XCTAssertThrowsError(try Hotkey("shift+e")) { XCTAssertEqual($0 as? Hotkey.ParseError, .needsModifier) }
        XCTAssertThrowsError(try Hotkey("cmd+e+r")) { XCTAssertEqual($0 as? Hotkey.ParseError, .twoKeys("e", "r")) }
        XCTAssertThrowsError(try Hotkey("hyper+e")) { XCTAssertEqual($0 as? Hotkey.ParseError, .unknownPart("hyper")) }
    }
}

final class ConfigTests: XCTestCase {
    func testDefaultsAreValid() throws {
        for key in ConfigKey.allCases {
            XCTAssertEqual(try key.normalize(key.defaultValue), key.defaultValue)
        }
        XCTAssertNil(ConfigKey.hotkeyConflict(in: [:]))
    }

    func testNormalizes() throws {
        XCTAssertEqual(try ConfigKey.composeHotkey.normalize(" CMD+Opt+E "), "cmd+option+e")
        XCTAssertEqual(try ConfigKey.peekHotkey.normalize("off"), "off")
        XCTAssertEqual(try ConfigKey.theme.normalize("Dark"), "dark")
        XCTAssertEqual(try ConfigKey.autostart.normalize("yes"), "on")
        XCTAssertEqual(try ConfigKey.peekMode.normalize("TOGGLE"), "toggle")
    }

    func testRejectsInvalidValues() {
        XCTAssertThrowsError(try ConfigKey.theme.normalize("blue"))
        XCTAssertThrowsError(try ConfigKey.autostart.normalize("maybe"))
        XCTAssertThrowsError(try ConfigKey.composeHotkey.normalize("e"))
    }

    func testDetectsHotkeyConflicts() throws {
        let same = try ConfigKey.composeHotkey.normalize("cmd+option+e")
        let conflict = ConfigKey.hotkeyConflict(in: [.composeHotkey: same, .peekHotkey: same])
        XCTAssertEqual(conflict?.0, .composeHotkey)
        XCTAssertEqual(conflict?.1, .peekHotkey)
        XCTAssertNil(ConfigKey.hotkeyConflict(in: [.composeHotkey: "off", .peekHotkey: "off"]))
    }
}
