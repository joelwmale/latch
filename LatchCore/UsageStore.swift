import Foundation

public struct UsageRecord: Codable, Equatable, Sendable {
    /// Exponentially decayed use count as of `updatedAt`.
    public var score: Double
    public var updatedAt: Date
    public var launches: Int
    public var activations: Int
    public var lastUsed: Date
    /// The copy that was used last, to prefer it among duplicate installs.
    public var lastPath: String?
}

/// Frecency per item key: each use adds a weight, and the total halves every `halfLife`,
/// so frequent use builds up and old habits fade.
///
/// Main-thread only.
public final class UsageStore {
    public enum Event {
        case launcherLaunch
        case activation
        case emojiInsert

        var weight: Double {
            switch self {
            case .launcherLaunch, .emojiInsert: 1.0
            case .activation: 0.5
            }
        }
    }

    public static let halfLife: TimeInterval = 7 * 24 * 3600
    /// A launch and the activation it causes, or rapid switching back and forth, counts once.
    public static let dedupeWindow: TimeInterval = 10 * 60

    public private(set) var records: [String: UsageRecord] = [:]
    public var now: () -> Date
    private let storeURL: URL?
    private var suppressedUntil: [String: Date] = [:]
    private var saveScheduled = false

    public init(storeURL: URL?, now: @escaping () -> Date = Date.init) {
        self.storeURL = storeURL
        self.now = now
        if let storeURL, let loaded = JSONFile.read([String: UsageRecord].self, from: storeURL) {
            records = loaded
        }
    }

    /// Returns whether the event was counted.
    @discardableResult
    public func record(_ event: Event, key: String, path: String? = nil) -> Bool {
        let now = now()
        if event == .activation {
            if let until = suppressedUntil[key], now < until { return false }
            if let last = records[key]?.lastUsed, now.timeIntervalSince(last) < Self.dedupeWindow { return false }
        }
        var record = records[key] ?? UsageRecord(score: 0, updatedAt: now, launches: 0, activations: 0, lastUsed: now, lastPath: nil)
        record.score = decayed(record, at: now) + event.weight
        record.updatedAt = now
        record.lastUsed = now
        if let path { record.lastPath = path }
        switch event {
        case .launcherLaunch, .emojiInsert: record.launches += 1
        case .activation: record.activations += 1
        }
        records[key] = record
        scheduleSave()
        return true
    }

    /// Ignore activations of `key` for a moment, e.g. when focus is handed back to it.
    public func suppressActivations(of key: String, for interval: TimeInterval = 2) {
        suppressedUntil[key] = now().addingTimeInterval(interval)
    }

    public func score(for key: String) -> Double {
        guard let record = records[key] else { return 0 }
        return decayed(record, at: now())
    }

    public func lastPath(for key: String) -> String? { records[key]?.lastPath }

    /// Keys ordered by current score, highest first.
    public func topKeys(limit: Int, where include: (String) -> Bool = { _ in true }) -> [String] {
        let now = now()
        var scored: [(key: String, score: Double)] = []
        for (key, record) in records where include(key) {
            let score = decayed(record, at: now)
            if score > 0.01 { scored.append((key, score)) }
        }
        scored.sort { lhs, rhs in lhs.score != rhs.score ? lhs.score > rhs.score : lhs.key < rhs.key }
        return scored.prefix(limit).map(\.key)
    }

    public func reset() {
        records = [:]
        suppressedUntil = [:]
        saveNow()
    }

    public func saveNow() {
        guard let storeURL else { return }
        JSONFile.write(records, to: storeURL)
    }

    private func decayed(_ record: UsageRecord, at now: Date) -> Double {
        let age = max(0, now.timeIntervalSince(record.updatedAt))
        return record.score * pow(0.5, age / Self.halfLife)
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
