import CoreServices
import Foundation

/// A file or folder Spotlight returned.
public struct FileHit: Sendable, Equatable {
    public let path: String
    public let name: String
    public let lastUsed: Date?

    public init(path: String, name: String, lastUsed: Date?) {
        self.path = path
        self.name = name
        self.lastUsed = lastUsed
    }
}

public struct FileResult: Sendable, Equatable {
    public let hit: FileHit
    public let score: Double

    public var usageKey: String { "file:\(hit.path)" }
}

/// Searches files asynchronously. `completion` runs on the main thread, possibly more than
/// once per query as results arrive.
public protocol FileSearching: AnyObject {
    func search(_ text: String, completion: @escaping ([FileHit]) -> Void)
    func cancel()
}

public enum FileRanking {
    public static let maxResults = 3
    /// Fewer letters than this match too much of the disk to be useful.
    public static let minimumQueryLength = 3
    static let maxRecencyBoost: Double = 100
    static let recencyHalfLife: TimeInterval = 7 * 24 * 3600

    public static func rank(_ hits: [FileHit], query: String, usage: UsageStore, memory: QueryMemory?,
                            now: Date = Date(), limit: Int = maxResults) -> [FileResult] {
        let normalized = NormalizedText(query)
        let learned = memory?.scores(normalizedQuery: QueryMemory.normalize(query)) ?? [:]
        var results: [FileResult] = []
        for hit in hits {
            guard let match = Matcher.match(normalized, NormalizedText(hit.name), allowFuzzy: false) else { continue }
            let key = "file:\(hit.path)"
            let recency = hit.lastUsed.map { maxRecencyBoost * pow(0.5, max(0, now.timeIntervalSince($0)) / recencyHalfLife) } ?? 0
            let score = match.score + recency + Ranking.usageBoost(usage.score(for: key)) + Ranking.queryBoost(learned[key] ?? 0)
            results.append(FileResult(hit: hit, score: score))
        }
        return Array(results.sorted { $0.score != $1.score ? $0.score > $1.score : $0.hit.path < $1.hit.path }.prefix(limit))
    }

    /// Spotlight indexes app internals, caches and dependency trees; nobody opens those by name.
    public static func isUseful(path: String, home: String = NSHomeDirectory()) -> Bool {
        if path.hasPrefix(home + "/go/pkg/") { return false }
        let library = home + "/Library/"
        if path.hasPrefix(library) {
            let allowed = [library + "CloudStorage/", library + "Mobile Documents/"]
            guard allowed.contains(where: path.hasPrefix) else { return false }
        }
        let components = path.split(separator: "/")
        for (index, component) in components.enumerated() {
            if component.hasPrefix(".") { return false }
            if ["node_modules", "vendor", "__pycache__", "DerivedData"].contains(component) { return false }
            // Inside a bundle (an .app's Contents, a .photoslibrary's database).
            if index < components.count - 1, component.contains("."), isPackage(String(component)) { return false }
        }
        return true
    }

    static func isPackage(_ name: String) -> Bool {
        let packageExtensions: Set<String> = ["app", "bundle", "framework", "photoslibrary", "xcodeproj", "xcworkspace",
                                              "xcassets", "appex", "plugin", "kext", "pkg", "musiclibrary", "tvlibrary"]
        return packageExtensions.contains((name as NSString).pathExtension.lowercased())
    }
}

/// Searches Spotlight's index of the home folder by name, so the user's Spotlight privacy
/// exclusions apply. Queries are debounced and the previous one is stopped when a new one starts.
public final class SpotlightFileSearch: FileSearching {
    public static let debounce: TimeInterval = 0.08
    static let maxHits = 300

    private var query: MDQuery?
    private var pending: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []
    private let scope: [String]

    public init(scope: [String] = [NSHomeDirectory()]) {
        self.scope = scope
    }

    public func search(_ text: String, completion: @escaping ([FileHit]) -> Void) {
        cancel()
        let work = DispatchWorkItem { [weak self] in self?.start(text, completion: completion) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.debounce, execute: work)
    }

    public func cancel() {
        pending?.cancel()
        pending = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if let query { MDQueryStop(query) }
        query = nil
    }

    /// One clause per word, each a case-, diacritic- and word-insensitive prefix of the name.
    public static func queryString(for text: String) -> String? {
        let words = text.split(whereSeparator: \.isWhitespace).map { word in
            word.filter { !"\"*\\".contains($0) }
        }.filter { !$0.isEmpty }
        guard !words.isEmpty else { return nil }
        let clauses = words.map { "kMDItemDisplayName == \"\($0)*\"cdw" }
        return (clauses + ["kMDItemContentTypeTree != \"com.apple.application-bundle\""]).joined(separator: " && ")
    }

    private func start(_ text: String, completion: @escaping ([FileHit]) -> Void) {
        guard let string = Self.queryString(for: text),
              let query = MDQueryCreate(kCFAllocatorDefault, string as CFString, nil, nil) else { return }
        MDQuerySetSearchScope(query, scope as CFArray, 0)
        MDQuerySetMaxCount(query, Self.maxHits)
        self.query = query

        let deliver: (Notification) -> Void = { [weak self] _ in
            guard let self, self.query === query else { return }
            completion(Self.hits(of: query))
        }
        let center = NotificationCenter.default
        let progress = Notification.Name(kMDQueryProgressNotification! as String)
        let finished = Notification.Name(kMDQueryDidFinishNotification! as String)
        for name in [progress, finished] {
            observers.append(center.addObserver(forName: name, object: query, queue: .main, using: deliver))
        }
        observers.append(center.addObserver(forName: finished, object: query,
                                            queue: .main) { [weak self] _ in
            guard let self, self.query === query else { return }
            MDQueryStop(query)
        })
        if !MDQueryExecute(query, CFOptionFlags(kMDQueryWantsUpdates.rawValue)) {
            cancel()
        }
    }

    private static func hits(of query: MDQuery) -> [FileHit] {
        MDQueryDisableUpdates(query)
        defer { MDQueryEnableUpdates(query) }
        var hits: [FileHit] = []
        for index in 0..<MDQueryGetResultCount(query) {
            guard let raw = MDQueryGetResultAtIndex(query, index) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String, FileRanking.isUseful(path: path) else { continue }
            let name = (MDItemCopyAttribute(item, kMDItemDisplayName) as? String) ?? (path as NSString).lastPathComponent
            hits.append(FileHit(path: path, name: name, lastUsed: MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date))
        }
        return hits
    }
}
