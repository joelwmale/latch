import Foundation

public enum Ranking {
    /// Upper bound on what usage can add to a text score. Larger than the spread inside a
    /// tier and between neighbouring tiers (prefix vs word-prefix), smaller than the gap
    /// from fuzzy or substring up to prefix, and from prefix up to an exact name.
    public static let maxUsageBoost: Double = 180
    /// Decayed uses at which the boost reaches ~63% of the maximum.
    static let boostScale: Double = 3

    public static func usageBoost(_ frecency: Double) -> Double {
        guard frecency > 0 else { return 0 }
        return maxUsageBoost * (1 - exp(-frecency / boostScale))
    }
}

public struct AppResult: Sendable, Equatable {
    public let record: AppRecord
    public let score: Double
    public let textScore: Double
    public let usageBoost: Double
    public let kind: MatchKind?
}

/// Ranks indexed apps for a query: text relevance plus a bounded usage boost.
/// Main-thread only.
public final class SearchEngine {
    struct Prepared {
        let record: AppRecord
        let names: [NormalizedText]
        var aliases: [NormalizedText]
    }

    public let usage: UsageStore
    private(set) var prepared: [Prepared] = []
    private var namesCache: [String: (BundleFingerprint, [NormalizedText])] = [:]
    private var aliases: [Alias] = []

    public init(usage: UsageStore) {
        self.usage = usage
    }

    public var records: [AppRecord] { prepared.map(\.record) }

    public func update(records: [AppRecord]) {
        var cache: [String: (BundleFingerprint, [NormalizedText])] = [:]
        prepared = records.map { record in
            let names: [NormalizedText]
            if let cached = namesCache[record.path], cached.0 == record.fingerprint, cached.1.map(\.original) == record.names {
                names = cached.1
            } else {
                names = record.names.map(NormalizedText.init)
            }
            cache[record.path] = (record.fingerprint, names)
            return Prepared(record: record, names: names, aliases: [])
        }
        namesCache = cache
        applyAliases()
    }

    public func update(aliases: [Alias]) {
        self.aliases = aliases
        applyAliases()
    }

    private func applyAliases() {
        var byKey: [String: [NormalizedText]] = [:]
        for alias in aliases {
            byKey[alias.key, default: []].append(NormalizedText(alias.text))
        }
        for i in prepared.indices {
            prepared[i].aliases = byKey[prepared[i].record.key] ?? []
        }
    }

    public func search(_ text: String, limit: Int = 9) -> [AppResult] {
        let query = NormalizedText(text)
        guard !query.isEmpty else { return recent(limit: limit) }

        var results: [AppResult] = []
        for entry in prepared {
            var best: TextMatch?
            for alias in entry.aliases {
                if let m = Matcher.match(query, alias, isAlias: true), m.score > (best?.score ?? 0) { best = m }
            }
            for (i, name) in entry.names.enumerated() {
                guard let m = Matcher.match(query, name) else { continue }
                // The display name wins a tie with a secondary name for the same app.
                let score = m.score - (i == 0 ? 0 : 3)
                if score > (best?.score ?? 0) { best = TextMatch(kind: m.kind, score: score) }
            }
            guard let best else { continue }
            let boost = boost(for: entry.record)
            results.append(AppResult(record: entry.record, score: best.score + boost, textScore: best.score, usageBoost: boost, kind: best.kind))
        }
        return Array(results.sorted(by: Self.order).prefix(limit))
    }

    /// Most used apps, for an empty query.
    public func recent(limit: Int = 9) -> [AppResult] {
        let byKey = Dictionary(grouping: prepared.map(\.record), by: \.key)
        let keys = usage.topKeys(limit: limit) { byKey[$0] != nil }
        return keys.compactMap { key -> AppResult? in
            guard let candidates = byKey[key] else { return nil }
            let lastPath = usage.lastPath(for: key)
            let record = candidates.first { $0.path == lastPath } ?? candidates[0]
            let boost = Ranking.usageBoost(usage.score(for: key))
            return AppResult(record: record, score: boost, textScore: 0, usageBoost: boost, kind: nil)
        }
    }

    private func boost(for record: AppRecord) -> Double {
        let base = Ranking.usageBoost(usage.score(for: record.key))
        // Among duplicate installs of one app, the copy last used goes first.
        return base > 0 && usage.lastPath(for: record.key) == record.path ? base + 0.5 : base
    }

    static func order(_ a: AppResult, _ b: AppResult) -> Bool {
        if a.score != b.score { return a.score > b.score }
        if a.record.displayName.count != b.record.displayName.count {
            return a.record.displayName.count < b.record.displayName.count
        }
        let byName = a.record.displayName.localizedStandardCompare(b.record.displayName)
        if byName != .orderedSame { return byName == .orderedAscending }
        return a.record.path < b.record.path
    }
}
