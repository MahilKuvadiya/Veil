import Foundation
import VeilCore

/// The list of protected channels. Channel metadata is in UserDefaults; the
/// keys are in the Keychain and loaded into the in-memory Keyring.
@MainActor
final class ChannelStore: ObservableObject {
    @Published private(set) var channels: [ChannelConfig] = []
    let keyring: Keyring
    private let defaultsKey = "channels.v1"

    /// Whether keys are read from the Keychain. The `veil` command's read-only
    /// commands pass false, so they never cause a Keychain prompt.
    private let loadsKeys: Bool

    init(keyring: Keyring, loadKeys: Bool = true) {
        self.keyring = keyring
        self.loadsKeys = loadKeys
        load()
    }

    /// Posted (cross-process) when the channel list changes, so the menu bar
    /// app picks up channels added with the `veil` command.
    static let changedNotification = Notification.Name("app.veil.mac.channelsChanged")

    /// Re-reads channels and keys, e.g. after the `veil` command changed them.
    func reload() {
        keyring.removeAll()
        channels = []
        load()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let saved = try? JSONDecoder().decode([ChannelConfig].self, from: data) else { return }
        channels = saved
        guard loadsKeys else { return }
        for channel in saved {
            if let key = KeyVault.load(keyID: channel.keyID) {
                keyring.add(key)
            } else {
                NSLog("Veil: key \(channel.keyID) for \(channel.displayName) is missing from the Keychain")
            }
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(channels) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
            UserDefaults.standard.synchronize()
        }
        DistributedNotificationCenter.default().postNotificationName(
            Self.changedNotification, object: String(ProcessInfo.processInfo.processIdentifier),
            userInfo: nil, deliverImmediately: true)
    }

    /// Adds a channel with an existing key (from an invite) or a new key.
    @discardableResult
    func add(workspace: String, channel: String, key: ChannelKey) throws -> ChannelConfig {
        try KeyVault.save(key)
        keyring.add(key)
        let config = ChannelConfig(workspace: workspace.trimmingCharacters(in: .whitespaces),
                                   channel: channel, keyID: key.keyID)
        channels.removeAll { $0.channel == config.channel && $0.workspace.caseInsensitiveCompare(config.workspace) == .orderedSame }
        channels.append(config)
        persist()
        return config
    }

    func remove(_ config: ChannelConfig) {
        channels.removeAll { $0.id == config.id }
        // Keep the key if another channel entry still uses it.
        if !channels.contains(where: { $0.keyID == config.keyID }) {
            KeyVault.delete(keyID: config.keyID)
            keyring.remove(keyID: config.keyID)
        }
        persist()
    }

    func inviteCode(for config: ChannelConfig) -> String? {
        guard let key = keyring.key(for: config.keyID) ?? KeyVault.load(keyID: config.keyID) else { return nil }
        return Invite(key: key, workspace: config.workspace, channel: config.channel).code
    }

    func channel(matching location: SlackLocation?) -> ChannelConfig? {
        guard let location else { return nil }
        return channels.first { $0.matches(location) }
    }
}
