import Foundation

public struct Alias: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var text: String
    /// `AppRecord.key` of the target app.
    public var key: String

    public init(id: UUID = UUID(), text: String, key: String) {
        self.id = id
        self.text = text
        self.key = key
    }
}

/// User-defined alternative names for apps. Main-thread only.
public final class AliasStore {
    public private(set) var aliases: [Alias] = []
    public var onChange: (() -> Void)?
    private let storeURL: URL?

    public init(storeURL: URL?) {
        self.storeURL = storeURL
        if let storeURL, let loaded = JSONFile.read([Alias].self, from: storeURL) {
            aliases = loaded
        }
    }

    public func set(_ aliases: [Alias]) {
        self.aliases = aliases.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        if let storeURL { JSONFile.write(self.aliases, to: storeURL) }
        onChange?()
    }

    public func aliases(for key: String) -> [String] {
        aliases.filter { $0.key == key }.map(\.text)
    }
}
