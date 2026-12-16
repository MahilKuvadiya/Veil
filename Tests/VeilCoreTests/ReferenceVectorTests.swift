import XCTest
import CryptoKit
@testable import VeilCore

/// Vectors produced by tools/veil_ref.py (an independent Python implementation).
/// Regenerate with: python3 tools/veil_ref.py vectors
enum ReferenceVectors {
    static let keyHex = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
    static let keyID = "c43d99f8"
    static let nonceHex = "6465666768696a6b6c6d6e6f"
    static let invite = "veil1.AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8.QWNtZQpmaW5hbmNlLWNvcmU"
    static let cases: [(plaintext: String, token: String)] = [
        ("hi I am Mahil", "⟦SV1|c43d99f8|ZGVmZ2hpamtsbW5vSRveZnSBP753Qj6F+igLlSuuBgqLbPNyp9GsSPujpUjvqBtjIB7aNOcIGWrvD+G5⟧"),
        ("", "⟦SV1|c43d99f8|ZGVmZ2hpamtsbW5vSRveZnnpVp4+Yl/o2mVq/ULCBgqLbPNyp9GsSPujpUhXgrJ1EgCAbrRNNTQva/+p⟧"),
        ("héllo 👋 — ünïcode", "⟦SV1|c43d99f8|ZGVmZ2hpamtsbW5vSRveZmCBlTdSDjDIKvr7dmIghp6rr08cZH7PJ5/GpUjieCGFG/XwoQUNIe6//EJu⟧"),
        ("xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx", "⟦SV1|c43d99f8|ZGVmZ2hpamtsbW5vSRveZmaRLuZGGieQoh0ShTq6fnLzFIsK36nUMIPb3TDskTi4TBKbBP3zeD/9QsrPG1uY5yBKQSj68azW74GliltNI/sXJg0BC5Ul1NqQeJw=⟧"),
        ("line one\nline two", "⟦SV1|c43d99f8|ZGVmZ2hpamtsbW5vSRveZmiFP/BbQjCGv28GlCynJn78A/Nyp9GsSPujpUjtoTFIE6Qya45iW/iZ2axo⟧")
    ]
}

func dataFromHex(_ hex: String) -> Data {
    var data = Data()
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        data.append(UInt8(hex[index..<next], radix: 16)!)
        index = next
    }
    return data
}

final class ReferenceVectorTests: XCTestCase {
    let key = try! ChannelKey(raw: dataFromHex(ReferenceVectors.keyHex))

    func testKeyIDMatchesReference() {
        XCTAssertEqual(key.keyID, ReferenceVectors.keyID)
    }

    func testSealMatchesReferenceByteForByte() throws {
        let nonce = try AES.GCM.Nonce(data: dataFromHex(ReferenceVectors.nonceHex))
        for c in ReferenceVectors.cases {
            XCTAssertEqual(try Envelope.seal(c.plaintext, with: key, nonce: nonce), c.token)
        }
    }

    func testOpensReferenceTokens() throws {
        for c in ReferenceVectors.cases {
            let tokens = Envelope.findTokens(in: c.token)
            XCTAssertEqual(tokens.count, 1)
            XCTAssertEqual(try Envelope.open(tokens[0], with: key), c.plaintext)
        }
    }

    /// The reference vector is an older-format code ("Acme\nfinance-core");
    /// those must keep working, with the channel as the name.
    func testParsesLegacyReferenceInvite() throws {
        let invite = try Invite(code: ReferenceVectors.invite)
        XCTAssertEqual(invite.key, key)
        XCTAssertEqual(invite.name, "finance-core")
    }

    func testInviteMatchesReferenceEncoding() throws {
        // tools/veil_ref.py invite(key, "finance-team")
        XCTAssertEqual(Invite(key: key, name: "finance-team").code,
                       "veil1.AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8.ZmluYW5jZS10ZWFt")
    }
}
