import Foundation
import CryptoKit

/// A 256-bit symmetric key shared by everyone allowed to read one channel.
public struct ChannelKey: Equatable, Sendable {
    public let raw: Data

    public init(raw: Data) throws {
        guard raw.count == 32 else { throw VeilError.invalidKey }
        self.raw = raw
    }

    /// A fresh random key from the system CSPRNG.
    public static func generate() -> ChannelKey {
        let key = SymmetricKey(size: .bits256)
        let raw = key.withUnsafeBytes { Data($0) }
        // 32 bytes by construction.
        return try! ChannelKey(raw: raw)
    }

    var symmetricKey: SymmetricKey { SymmetricKey(data: raw) }

    /// Short public fingerprint (8 hex chars) that goes in every message so a
    /// reader knows which key to use. Derived from the key, so it needs no
    /// coordination, and reveals nothing useful about the key.
    public var keyID: String {
        var input = Data("veil-key-id-v1".utf8)
        input.append(raw)
        let digest = SHA256.hash(data: input)
        return Hex.encode(Data(digest.prefix(4)))
    }
}

public enum VeilError: Error, Equatable, Sendable {
    case invalidKey
    case malformedMessage
    case decryptionFailed
    case plaintextTooLong(maxBytes: Int)
    case invalidInvite
}

enum Hex {
    static func encode(_ data: Data) -> String {
        let digits = Array("0123456789abcdef")
        var out = ""
        out.reserveCapacity(data.count * 2)
        for byte in data {
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 0x0f)])
        }
        return out
    }
}
