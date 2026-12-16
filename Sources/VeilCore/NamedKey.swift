import Foundation

/// A key the user holds, under a name they chose ("finance-team"). The key
/// itself lives in the Keychain under `keyID`; this is the list entry.
///
/// Keys aren't tied to a Slack channel: a message encrypted with a key can be
/// read by everyone holding that key, wherever in Slack it is posted. Each
/// message carries its key ID, so Veil always knows which key opens it.
public struct NamedKey: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var keyID: String
    public var createdAt: Date

    public init(id: UUID = UUID(), name: String, keyID: String, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.keyID = keyID
        self.createdAt = createdAt
    }

    public enum NameError: Error, Equatable, CustomStringConvertible {
        case empty, tooLong, invalidCharacter
        public var description: String {
            switch self {
            case .empty: "The name is empty."
            case .tooLong: "Keep the name under 64 characters."
            case .invalidCharacter: "Use letters, digits, spaces, - _ . only."
            }
        }
    }

    /// Trims and checks a name. Names are matched case-insensitively.
    public static func validateName(_ raw: String) throws -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("#") { name.removeFirst() }   // people may type #finance out of habit
        guard !name.isEmpty else { throw NameError.empty }
        guard name.count <= 64 else { throw NameError.tooLong }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_."))
        guard name.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { throw NameError.invalidCharacter }
        return name
    }

    public func hasName(_ other: String) -> Bool {
        name.caseInsensitiveCompare(other.trimmingCharacters(in: .whitespaces)) == .orderedSame
            || ("#" + name).caseInsensitiveCompare(other.trimmingCharacters(in: .whitespaces)) == .orderedSame
    }
}
