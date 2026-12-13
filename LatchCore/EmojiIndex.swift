import Foundation

public struct EmojiEntry: Codable, Hashable, Sendable {
    public let emoji: String
    public let name: String
    public let keywords: [String]
    public let group: String
    /// Position in Unicode's emoji frequency ranking, for the most used ~100.
    public let commonRank: Int?

    enum CodingKeys: String, CodingKey {
        case emoji = "e", name = "n", keywords = "k", group = "g", commonRank = "r"
    }

    public var usageKey: String { "emoji:\(emoji)" }
}

public struct EmojiResult: Sendable, Equatable {
    public let entry: EmojiEntry
    public let score: Double
}

/// Emoji searchable by CLDR name and keywords, boosted by the user's own use.
public final class EmojiIndex {
    struct Prepared {
        let entry: EmojiEntry
        let order: Int
        let name: NormalizedText
        let keywords: [NormalizedText]
    }

    /// Keyword hits rank below any word-prefix hit on a name: keywords like "heart" or
    /// "face" are shared by dozens of emoji.
    static let keywordExact: Double = 700
    static let keywordPrefix: Double = 650
    /// Bounded prior for commonly used emoji, so ":heart" offers the red heart before the
    /// user has any history. Smaller than the usage boost.
    static let maxCommonBoost: Double = 100

    static func commonBoost(_ rank: Int?) -> Double {
        guard let rank else { return 0 }
        return maxCommonBoost * max(0, 1 - Double(rank) / 120)
    }

    private let prepared: [Prepared]
    private let usage: UsageStore
    private let memory: QueryMemory?

    public init(entries: [EmojiEntry], usage: UsageStore, memory: QueryMemory? = nil) {
        self.usage = usage
        self.memory = memory
        prepared = entries.enumerated().map { i, entry in
            Prepared(entry: entry, order: i, name: NormalizedText(entry.name), keywords: entry.keywords.map(NormalizedText.init))
        }
    }

    public convenience init(contentsOf url: URL, usage: UsageStore, memory: QueryMemory? = nil) throws {
        let entries = try JSONDecoder().decode([EmojiEntry].self, from: Data(contentsOf: url))
        self.init(entries: entries, usage: usage, memory: memory)
    }

    public var count: Int { prepared.count }

    public func search(_ text: String, limit: Int = 9) -> [EmojiResult] {
        let query = NormalizedText(text)
        guard !query.isEmpty else { return frequent(limit: limit) }

        let learned = memory?.scores(normalizedQuery: QueryMemory.normalize(text)) ?? [:]
        var scored: [(Prepared, Double)] = []
        for item in prepared {
            var best = Matcher.match(query, item.name)?.score ?? 0
            if best < Self.keywordExact {
                for keyword in item.keywords {
                    guard let m = Matcher.prefixMatch(query, keyword) else { continue }
                    let score = m.kind == .exact
                        ? Self.keywordExact
                        : Self.keywordPrefix + Double(query.compact.count) / Double(keyword.compact.count) * 30
                    best = max(best, score)
                }
            }
            guard best > 0 else { continue }
            let boost = Ranking.usageBoost(usage.score(for: item.entry.usageKey)) + Self.commonBoost(item.entry.commonRank)
                + Ranking.queryBoost(learned[item.entry.usageKey] ?? 0)
            scored.append((item, best + boost))
        }
        scored.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.order < $1.0.order }
        return scored.prefix(limit).map { EmojiResult(entry: $0.0.entry, score: $0.1) }
    }

    /// Most used emoji, topped up in Unicode order.
    public func frequent(limit: Int = 9) -> [EmojiResult] {
        let byKey = Dictionary(uniqueKeysWithValues: prepared.map { ($0.entry.usageKey, $0.entry) })
        var results = usage.topKeys(limit: limit) { byKey[$0] != nil }.compactMap { key in
            byKey[key].map { EmojiResult(entry: $0, score: usage.score(for: key)) }
        }
        for item in prepared where results.count < limit && !results.contains(where: { $0.entry == item.entry }) {
            results.append(EmojiResult(entry: item.entry, score: 0))
        }
        return results
    }
}
