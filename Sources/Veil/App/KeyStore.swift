import Foundation
import VeilCore

/// The user's named keys. The list is in the app's preferences; the keys are
/// in the Keychain and loaded into the in-memory Keyring.
@MainActor
final class KeyStore: ObservableObject {
    @Published private(set) var keys: [NamedKey] = []
    let keyring: Keyring
    private let defaultsKey = "keys.v1"
    /// The list before keys had free names (one entry per Slack channel).
    private let legacyDefaultsKey = "channels.v1"

    /// Posted (cross-process) when the list changes, so the background app
    /// picks up keys added with the `veil` command.
    static let changedNotification = Notification.Name("app.veil.mac.keysChanged")

    /// Whether keys are read from the Keychain. The `veil` command passes false,
    /// so listing never causes a Keychain prompt.
    private let loadsKeys: Bool

    enum StoreError: LocalizedError {
        case nameTaken(String)
        var errorDescription: String? {
            switch self {
            case .nameTaken(let name): "You already have a different key named \"\(name)\"."
            }
        }
    }

    init(keyring: Keyring, loadKeys: Bool = true) {
        self.keyring = keyring
        self.loadsKeys = loadKeys
        load()
    }

    /// Re-reads the list and keys, e.g. after the `veil` command changed them.
    func reload() {
        keyring.removeAll()
        keys = []
        load()
    }

    private func load() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: defaultsKey),
           let saved = try? JSONDecoder().decode([NamedKey].self, from: data) {
            keys = saved
        } else if let data = defaults.data(forKey: legacyDefaultsKey),
                  let legacy = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            keys = legacy.compactMap { entry in
                guard let channel = entry["channel"] as? String, let keyID = entry["keyID"] as? String else { return nil }
                return NamedKey(name: channel, keyID: keyID)
            }
            persist(notify: false)
            defaults.removeObject(forKey: legacyDefaultsKey)
        }
        guard loadsKeys else { return }
        for entry in keys {
            if let key = KeyVault.load(keyID: entry.keyID) {
                keyring.add(key)
            } else {
                NSLog("Veil: key \(entry.keyID) (\(entry.name)) is missing from the Keychain")
            }
        }
    }

    private func persist(notify: Bool = true) {
        if let data = try? JSONEncoder().encode(keys) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
            UserDefaults.standard.synchronize()
        }
        if notify {
            DistributedNotificationCenter.default().postNotificationName(
                Self.changedNotification, object: String(ProcessInfo.processInfo.processIdentifier),
                userInfo: nil, deliverImmediately: true)
        }
    }

    func key(named name: String) -> NamedKey? {
        keys.first { $0.hasName(name) }
    }

    /// Saves a key under a name. Adding a key you already have just renames it.
    @discardableResult
    func add(name rawName: String, key: ChannelKey) throws -> NamedKey {
        let name = try NamedKey.validateName(rawName)
        if let existing = self.key(named: name), existing.keyID != key.keyID {
            throw StoreError.nameTaken(existing.name)
        }
        try KeyVault.save(key)
        keyring.add(key)
        keys.removeAll { $0.keyID == key.keyID || $0.hasName(name) }
        let entry = NamedKey(name: name, keyID: key.keyID)
        keys.append(entry)
        persist()
        return entry
    }

    func rename(_ entry: NamedKey, to rawName: String) throws -> NamedKey {
        let name = try NamedKey.validateName(rawName)
        if let other = self.key(named: name), other.id != entry.id { throw StoreError.nameTaken(other.name) }
        guard let index = keys.firstIndex(where: { $0.id == entry.id }) else { return entry }
        keys[index].name = name
        persist()
        return keys[index]
    }

    func remove(_ entry: NamedKey) {
        keys.removeAll { $0.id == entry.id }
        KeyVault.delete(keyID: entry.keyID)
        keyring.remove(keyID: entry.keyID)
        persist()
    }

    func inviteCode(for entry: NamedKey) -> String? {
        guard let key = keyring.key(for: entry.keyID) ?? KeyVault.load(keyID: entry.keyID) else { return nil }
        return Invite(key: key, name: entry.name).code
    }
}
