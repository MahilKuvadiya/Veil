import Foundation

/// An invite code carries a key and its name, so a teammate can add it by
/// pasting one string:
///
///     veil1.<base64url(key)>.<base64url(name)>
///
/// Anyone holding the code can read messages sent with the key. Share it only
/// over a channel you already trust (in person, a password manager, an
/// end-to-end encrypted messenger), never in Slack itself.
public struct Invite: Equatable, Sendable {
    public let key: ChannelKey
    public let name: String

    public init(key: ChannelKey, name: String) {
        self.key = key
        self.name = name
    }

    public var code: String {
        "veil1." + Base64URL.encode(key.raw) + "." + Base64URL.encode(Data(name.utf8))
    }

    public init(code: String) throws {
        let parts = code.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "veil1",
              let raw = Base64URL.decode(String(parts[1])),
              let labelData = Base64URL.decode(String(parts[2])),
              let label = String(data: labelData, encoding: .utf8)
        else { throw VeilError.invalidInvite }
        let key: ChannelKey
        do { key = try ChannelKey(raw: raw) } catch { throw VeilError.invalidInvite }
        self.key = key
        // Older codes carried "<workspace>\n<channel>"; the channel becomes the name.
        self.name = label.split(separator: "\n", omittingEmptySubsequences: false).last.map(String.init) ?? ""
    }
}

enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ string: String) -> Data? {
        var s = string.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s.append("=") }
        return Data(base64Encoded: s)
    }
}
