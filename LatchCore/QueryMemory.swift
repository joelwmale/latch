import Foundation

/// Which item the user picked for which typed query, so "p" can come to mean Pritunl.
/// Picking an item teaches the exact query fully and its shorter prefixes at half weight.
/// Scores decay like usage, with a longer half-life. Main-thread only.
public final class QueryMemory {
    struct Entry: Codable, Equatable {
        var score: Double
        var updatedAt: Date
    }

    public static let halfLife: TimeInterval = 14 * 24 * 3600
    static let prefixWeight = 0.5
    static let maxQueryLength = 24
    static let maxQueries = 3000

    /// Folded query -> item key -> entry.
    private(set) var entries: [String: [String: Entry]] = [:]
    public var now: () -> Date
    private let storeURL: URL?
    private var saveScheduled = false

    public init(storeURL: URL?, now: @escaping () -> Date = Date.init) {
        self.storeURL = storeURL
        self.now = now
        if let storeURL, let loaded = JSONFile.read([String: [String: Entry]].self, from: storeURL) {
            entries = loaded
        }
    }

    /// Normalized form used as the memory key: folded, no separators, length-capped.
    public static func normalize(_ query: String) -> String {
        let scalars = NormalizedText(query).compact.prefix(maxQueryLength)
        return String(String.UnicodeScalarView(scalars.compactMap(Unicode.Scalar.init)))
    }

    public func recordSelection(query: String, key: String) {
        let normalized = Self.normalize(query)
        guard !normalized.isEmpty else { return }
        let now = now()
        var prefix = ""
        for ch in normalized {
            prefix.append(ch)
            add(prefix == normalized ? 1 : Self.prefixWeight, query: prefix, key: key, at: now)
        }
        prune()
        scheduleSave()
    }

    /// Decayed score for picking `key` after typing `query` (already normalized).
    public func score(normalizedQuery: String, key: String) -> Double {
        guard let entry = entries[normalizedQuery]?[key] else { return 0 }
        return decayed(entry, at: now())
    }

    public func scores(normalizedQuery: String) -> [String: Double] {
        let now = now()
        return (entries[normalizedQuery] ?? [:]).mapValues { decayed($0, at: now) }
    }

    public func reset() {
        entries = [:]
        saveNow()
    }

    public func saveNow() {
        guard let storeURL else { return }
        JSONFile.write(entries, to: storeURL)
    }

    private func add(_ weight: Double, query: String, key: String, at now: Date) {
        var entry = entries[query]?[key] ?? Entry(score: 0, updatedAt: now)
        entry.score = decayed(entry, at: now) + weight
        entry.updatedAt = now
        entries[query, default: [:]][key] = entry
    }

    private func decayed(_ entry: Entry, at now: Date) -> Double {
        entry.score * pow(0.5, max(0, now.timeIntervalSince(entry.updatedAt)) / Self.halfLife)
    }

    /// Drops the faintest queries once the memory grows past its cap.
    private func prune() {
        guard entries.count > Self.maxQueries else { return }
        let now = now()
        let ranked = entries.map { query, keys in (query, keys.values.map { decayed($0, at: now) }.max() ?? 0) }
            .sorted { $0.1 > $1.1 }
        entries = Dictionary(uniqueKeysWithValues: ranked.prefix(Self.maxQueries * 3 / 4).map { ($0.0, entries[$0.0]!) })
    }

    private func scheduleSave() {
        guard storeURL != nil, !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.saveScheduled = false
            self?.saveNow()
        }
    }
}
