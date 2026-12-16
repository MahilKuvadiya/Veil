import Foundation

/// A protected channel. The key itself lives in the Keychain under `keyID`.
public struct ChannelConfig: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var workspace: String
    public var channel: String
    public var keyID: String
    public var createdAt: Date

    public init(id: UUID = UUID(), workspace: String, channel: String, keyID: String, createdAt: Date = Date()) {
        self.id = id
        self.workspace = workspace
        self.channel = SlackLocation.normalizeChannel(channel)
        self.keyID = keyID
        self.createdAt = createdAt
    }

    public var displayName: String {
        workspace.isEmpty ? "#\(channel)" : "#\(channel) · \(workspace)"
    }

    public func matches(_ location: SlackLocation) -> Bool {
        guard SlackLocation.normalizeChannel(location.channel) == channel else { return false }
        guard let ws = location.workspace, !workspace.isEmpty else { return true }
        return ws.caseInsensitiveCompare(workspace) == .orderedSame
    }
}
