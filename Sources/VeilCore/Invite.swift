import Foundation

/// An invite code carries a channel key and a label, so a teammate can join a
/// protected channel by pasting one string.
///
///     veil1.<base64url(key)>.<base64url(label)>
///
/// Anyone holding the code can read the channel. Share it only over a channel
/// you already trust (in person, a password manager, an E2E messenger), never
/// in Slack itself.
public struct Invite: Equatable, Sendable {
    public let key: ChannelKey
    public let workspace: String
    public let channel: String

    public init(key: ChannelKey, workspace: String, channel: String) {
        self.key = key
        self.workspace = workspace
        self.channel = channel
    }

    public var code: String {
        let label = "\(workspace)\n\(channel)"
        return "veil1." + Base64URL.encode(key.raw) + "." + Base64URL.encode(Data(label.utf8))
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
        let fields = label.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        self.key = key
        self.workspace = fields.count > 0 ? String(fields[0]) : ""
        self.channel = fields.count > 1 ? String(fields[1]) : ""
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
