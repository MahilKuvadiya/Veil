import Foundation

/// Which channel the Slack window is showing, parsed from its window title.
public struct SlackLocation: Equatable, Sendable {
    public var channel: String
    public var workspace: String?

    public init(channel: String, workspace: String?) {
        self.channel = channel
        self.workspace = workspace
    }

    public static func normalizeChannel(_ name: String) -> String {
        var s = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        return s.lowercased()
    }

    /// Parses Slack desktop window titles. Known shapes:
    ///
    ///     "general (Channel) - Acme - Slack"
    ///     "* general (Channel) - Acme - Slack"          (unread marker)
    ///     "general (Channel) - Acme - 3 new items - Slack"
    ///     "Slack | general | Acme"                      (older builds)
    ///
    /// Returns nil for titles that do not name a conversation.
    public static func parse(windowTitle raw: String) -> SlackLocation? {
        let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }

        if title.hasPrefix("Slack | ") {
            let parts = title.components(separatedBy: " | ").dropFirst()
            guard let first = parts.first else { return nil }
            let channel = cleanChannel(first)
            guard !channel.isEmpty else { return nil }
            return SlackLocation(channel: channel, workspace: parts.dropFirst().first)
        }

        var parts = title.components(separatedBy: " - ")
        if parts.last?.trimmingCharacters(in: .whitespaces) == "Slack" { parts.removeLast() }
        // Drop counters such as "3 new items" or "1 new item".
        parts.removeAll { part in
            let p = part.lowercased()
            return p.hasSuffix("new item") || p.hasSuffix("new items")
        }
        guard let first = parts.first else { return nil }
        let channel = cleanChannel(first)
        guard !channel.isEmpty, channel.lowercased() != "slack" else { return nil }
        let workspace = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : nil
        return SlackLocation(channel: channel, workspace: workspace)
    }

    private static func cleanChannel(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespaces)
        while let c = s.first, c == "*" || c == "!" || c == "•" {
            s.removeFirst()
            s = s.trimmingCharacters(in: .whitespaces)
        }
        // Strip a trailing "(Channel)", "(Private)", "(DM)" and similar.
        if s.hasSuffix(")"), let open = s.lastIndex(of: "(") {
            s = String(s[..<open]).trimmingCharacters(in: .whitespaces)
        }
        if s.hasPrefix("#") { s.removeFirst() }
        return s
    }
}
