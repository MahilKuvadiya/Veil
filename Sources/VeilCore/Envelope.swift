import Foundation
import CryptoKit

/// Wire format of an encrypted Slack message. See docs/PROTOCOL.md.
///
///     ⟦SV1|<keyID>|<base64(nonce ‖ ciphertext ‖ tag)>⟧
///
/// - `⟦` `⟧` (U+27E6/U+27E7) delimit the token so it can be found inside any
///   surrounding text. They are not emoji, so Slack never turns them into images.
/// - `|` separators: no colons, so Slack can never read `:abcd1234:` as an emoji.
/// - Standard base64 has no `*`, `_`, `~` or backtick, so Slack markdown never
///   reformats the payload.
public enum Envelope {
    public static let prefix = "⟦SV1|"
    public static let suffix = "⟧"

    /// Plaintext is padded to a multiple of this many bytes so message length
    /// leaks only a coarse size bucket.
    static let padBlock = 32
    static let frameVersion: UInt8 = 1

    /// Slack turns very long pastes into snippets, so keep a token well under
    /// 4000 characters. 2800 bytes of UTF-8 gives a token of about 3.8k chars.
    public static let maxPlaintextBytes = 2800

    public static func seal(_ text: String, with key: ChannelKey) throws -> String {
        try seal(text, with: key, nonce: AES.GCM.Nonce())
    }

    /// Seals `text` and spreads the token over at least as many lines as the
    /// text has, so it takes enough height in Slack for the decrypted card to
    /// show every line. Readers ignore the line breaks inside the payload.
    public static func sealForPosting(_ text: String, with key: ChannelKey) throws -> String {
        let token = try seal(text, with: key)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
        return spread(token, overLines: lines)
    }

    /// Inserts line breaks into the token's payload so it spans `lines` lines.
    static func spread(_ token: String, overLines lines: Int) -> String {
        guard lines > 1,
              let payloadStart = token.range(of: "|", options: .backwards)?.upperBound,
              let payloadEnd = token.range(of: suffix, options: .backwards)?.lowerBound,
              payloadStart < payloadEnd
        else { return token }
        let head = token[..<payloadStart]
        let payload = Array(token[payloadStart..<payloadEnd])
        let count = min(lines, payload.count)
        var chunks: [String] = []
        var index = 0
        for i in 0..<count {
            // Equal-sized chunks; the first ones take the remainder.
            let size = payload.count / count + (i < payload.count % count ? 1 : 0)
            chunks.append(String(payload[index..<(index + size)]))
            index += size
        }
        return head + chunks.joined(separator: "\n") + suffix
    }

    /// Internal so tests can pin the nonce and compare against reference vectors.
    static func seal(_ text: String, with key: ChannelKey, nonce: AES.GCM.Nonce) throws -> String {
        let body = Data(text.utf8)
        guard body.count <= maxPlaintextBytes else {
            throw VeilError.plaintextTooLong(maxBytes: maxPlaintextBytes)
        }

        // frame = version(1) ‖ length(4, big endian) ‖ body ‖ zero padding
        var frame = Data([frameVersion])
        var length = UInt32(body.count).bigEndian
        withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
        frame.append(body)
        let remainder = frame.count % padBlock
        if remainder != 0 {
            frame.append(Data(repeating: 0, count: padBlock - remainder))
        }

        let keyID = key.keyID
        let box = try AES.GCM.seal(frame, using: key.symmetricKey, nonce: nonce,
                                   authenticating: associatedData(keyID: keyID))
        guard let combined = box.combined else { throw VeilError.decryptionFailed }
        return prefix + keyID + "|" + combined.base64EncodedString() + suffix
    }

    public static func open(_ token: VeilToken, with key: ChannelKey) throws -> String {
        guard key.keyID == token.keyID else { throw VeilError.decryptionFailed }
        let frame: Data
        do {
            let box = try AES.GCM.SealedBox(combined: token.payload)
            frame = try AES.GCM.open(box, using: key.symmetricKey,
                                     authenticating: associatedData(keyID: token.keyID))
        } catch {
            throw VeilError.decryptionFailed
        }
        guard frame.count >= 5, frame[frame.startIndex] == frameVersion else {
            throw VeilError.malformedMessage
        }
        let bytes = [UInt8](frame)
        let length = Int(bytes[1]) << 24 | Int(bytes[2]) << 16 | Int(bytes[3]) << 8 | Int(bytes[4])
        guard length <= bytes.count - 5 else { throw VeilError.malformedMessage }
        guard let text = String(bytes: bytes[5..<(5 + length)], encoding: .utf8) else {
            throw VeilError.malformedMessage
        }
        return text
    }

    static func associatedData(keyID: String) -> Data {
        Data("SV1|\(keyID)".utf8)
    }

    // MARK: - Finding tokens in on-screen text

    /// Finds every token in `text`. Whitespace and zero-width characters inside
    /// the payload are ignored, since rendered or accessibility text can contain
    /// soft breaks. Tokens that are malformed are skipped.
    public static func findTokens(in text: String) -> [VeilToken] {
        guard text.contains(prefix) else { return [] }
        var tokens: [VeilToken] = []
        var searchStart = text.startIndex
        while let start = text.range(of: prefix, range: searchStart..<text.endIndex) {
            guard let end = text.range(of: suffix, range: start.upperBound..<text.endIndex) else { break }
            let inner = text[start.upperBound..<end.lowerBound]
                .filter { !$0.isWhitespace && $0 != "\u{200B}" && $0 != "\u{2060}" && $0 != "\u{FEFF}" }
            let parts = inner.split(separator: "|", omittingEmptySubsequences: false)
            if parts.count == 2,
               parts[0].count == 8,
               parts[0].allSatisfy({ $0.isHexDigit }),
               let payload = Data(base64Encoded: String(parts[1])),
               payload.count >= 12 + 16 {
                tokens.append(VeilToken(keyID: String(parts[0]).lowercased(),
                                        payload: payload,
                                        range: start.lowerBound..<end.upperBound))
                searchStart = end.upperBound
            } else {
                // A stray or broken prefix: resume right after it, so it cannot
                // swallow a valid token that follows.
                searchStart = start.upperBound
            }
        }
        return tokens
    }
}

/// One encrypted message found in some text.
public struct VeilToken: Equatable, Sendable {
    public let keyID: String
    public let payload: Data
    /// Where the token sits in the string it was found in.
    public let range: Range<String.Index>

    /// Stable short identifier for this exact ciphertext.
    public var fingerprint: String {
        Hex.encode(Data(SHA256.hash(data: payload).prefix(8)))
    }
}
