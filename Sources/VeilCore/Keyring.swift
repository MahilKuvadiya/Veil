import Foundation

public enum DecryptResult: Equatable, Sendable {
    case plaintext(String)
    case missingKey(keyID: String)
    case failed
}

/// In-memory set of channel keys plus a cache of decrypted messages.
/// Thread-safe: the scanner calls it from a background queue.
public final class Keyring: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [String: ChannelKey] = [:]
    private var cache: [String: DecryptResult] = [:]

    public init() {}

    public func add(_ key: ChannelKey) {
        lock.lock(); defer { lock.unlock() }
        keys[key.keyID] = key
        cache.removeAll()
    }

    public func remove(keyID: String) {
        lock.lock(); defer { lock.unlock() }
        keys[keyID] = nil
        cache.removeAll()
    }

    public func removeAll() {
        lock.lock(); defer { lock.unlock() }
        keys.removeAll()
        cache.removeAll()
    }

    public func key(for keyID: String) -> ChannelKey? {
        lock.lock(); defer { lock.unlock() }
        return keys[keyID]
    }

    public func decrypt(_ token: VeilToken) -> DecryptResult {
        let cacheKey = token.keyID + "|" + token.payload.base64EncodedString()
        lock.lock()
        if let cached = cache[cacheKey] { lock.unlock(); return cached }
        let key = keys[token.keyID]
        lock.unlock()

        let result: DecryptResult
        if let key {
            if let text = try? Envelope.open(token, with: key) {
                result = .plaintext(text)
            } else {
                result = .failed
            }
        } else {
            result = .missingKey(keyID: token.keyID)
        }

        lock.lock()
        if cache.count > 2000 { cache.removeAll() }
        cache[cacheKey] = result
        lock.unlock()
        return result
    }
}
