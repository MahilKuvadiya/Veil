import XCTest
@testable import VeilCore

final class EnvelopeTests: XCTestCase {
    func testRoundTrip() throws {
        let key = ChannelKey.generate()
        for message in ["hi I am Mahil", "", "multi\nline\n\ntext", String(repeating: "é", count: 1000)] {
            let token = try Envelope.seal(message, with: key)
            let found = Envelope.findTokens(in: token)
            XCTAssertEqual(found.count, 1)
            XCTAssertEqual(try Envelope.open(found[0], with: key), message)
        }
    }

    func testTokenHasNoCharactersSlackWouldReformat() throws {
        let token = try Envelope.seal("anything at all", with: ChannelKey.generate())
        for bad in ["*", "_", "~", "`", ":", "<", ">", "&"] {
            XCTAssertFalse(token.contains(bad), "token contains \(bad)")
        }
    }

    func testNoncesDiffer() throws {
        let key = ChannelKey.generate()
        XCTAssertNotEqual(try Envelope.seal("same", with: key), try Envelope.seal("same", with: key))
    }

    func testPaddingHidesExactLength() throws {
        let key = ChannelKey.generate()
        XCTAssertEqual(try Envelope.seal("a", with: key).count, try Envelope.seal("abcdefghij", with: key).count)
    }

    func testTamperingIsDetected() throws {
        let key = ChannelKey.generate()
        let token = try Envelope.seal("transfer 10 lakh", with: key)
        var chars = Array(token)
        let i = chars.count - 10
        chars[i] = chars[i] == "A" ? "B" : "A"
        let found = Envelope.findTokens(in: String(chars))
        XCTAssertEqual(found.count, 1)
        XCTAssertThrowsError(try Envelope.open(found[0], with: key))
    }

    func testWrongKeyFails() throws {
        let token = try Envelope.seal("secret", with: ChannelKey.generate())
        let found = Envelope.findTokens(in: token)[0]
        XCTAssertThrowsError(try Envelope.open(found, with: ChannelKey.generate()))
    }

    func testTooLongIsRejected() {
        let text = String(repeating: "x", count: Envelope.maxPlaintextBytes + 1)
        XCTAssertThrowsError(try Envelope.seal(text, with: ChannelKey.generate()))
    }

    func testFindsTokensInsideOtherTextAndAcrossSoftBreaks() throws {
        let key = ChannelKey.generate()
        let a = try Envelope.seal("first", with: key)
        let b = try Envelope.seal("second", with: key)
        // Simulate accessibility text with a soft break and a zero-width space inside b.
        var bChars = Array(b)
        bChars.insert("\n", at: 30)
        bChars.insert("\u{200B}", at: 50)
        let text = "@riya fyi " + a + " and " + String(bChars) + " thanks"
        let found = Envelope.findTokens(in: text)
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(try Envelope.open(found[0], with: key), "first")
        XCTAssertEqual(try Envelope.open(found[1], with: key), "second")
        XCTAssertEqual(String(text[found[0].range]), a)
    }

    func testMultiLineTextGetsAMultiLineToken() throws {
        let key = ChannelKey.generate()
        let text = "line one\nline two\n\nline four\nfive"
        let token = try Envelope.sealForPosting(text, with: key)
        XCTAssertEqual(token.split(separator: "\n", omittingEmptySubsequences: false).count, 5)
        XCTAssertTrue(token.hasPrefix(Envelope.prefix + key.keyID + "|"))
        let found = Envelope.findTokens(in: token)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(try Envelope.open(found[0], with: key), text)
        // A one-line message stays one line.
        XCTAssertFalse(try Envelope.sealForPosting("hello", with: key).contains("\n"))
    }

    func testStrayPrefixDoesNotSwallowNextToken() throws {
        let key = ChannelKey.generate()
        let good = try Envelope.seal("still found", with: key)
        let found = Envelope.findTokens(in: "broken ⟦SV1| then " + good)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(try Envelope.open(found[0], with: key), "still found")
    }

    func testIgnoresMalformedTokens() {
        XCTAssertTrue(Envelope.findTokens(in: "⟦SV1|nothex!!|AAAA⟧").isEmpty)
        XCTAssertTrue(Envelope.findTokens(in: "⟦SV1|abcd1234|not base64 ***⟧").isEmpty)
        XCTAssertTrue(Envelope.findTokens(in: "⟦SV1|abcd1234|AAAA").isEmpty)
        XCTAssertTrue(Envelope.findTokens(in: "plain message").isEmpty)
    }

    func testKeyringReportsMissingKeyAndCaches() throws {
        let key = ChannelKey.generate()
        let token = Envelope.findTokens(in: try Envelope.seal("hello", with: key))[0]
        let ring = Keyring()
        XCTAssertEqual(ring.decrypt(token), .missingKey(keyID: key.keyID))
        ring.add(key)
        XCTAssertEqual(ring.decrypt(token), .plaintext("hello"))
        ring.remove(keyID: key.keyID)
        XCTAssertEqual(ring.decrypt(token), .missingKey(keyID: key.keyID))
    }

    func testKeyNames() throws {
        XCTAssertEqual(try NamedKey.validateName("  #finance-team "), "finance-team")
        XCTAssertEqual(try NamedKey.validateName("Board room 2"), "Board room 2")
        XCTAssertThrowsError(try NamedKey.validateName("  "))
        XCTAssertThrowsError(try NamedKey.validateName("a/b"))
        XCTAssertThrowsError(try NamedKey.validateName(String(repeating: "x", count: 65)))
        let key = NamedKey(name: "Finance-Team", keyID: "c43d99f8")
        XCTAssertTrue(key.hasName("finance-team"))
        XCTAssertTrue(key.hasName("#FINANCE-TEAM"))
        XCTAssertFalse(key.hasName("finance"))
    }

    func testInviteRoundTrip() throws {
        let invite = Invite(key: .generate(), name: "Board room")
        XCTAssertEqual(try Invite(code: invite.code), invite)
        XCTAssertThrowsError(try Invite(code: "veil1.short.QQ"))
        XCTAssertThrowsError(try Invite(code: "hello"))
    }
}
