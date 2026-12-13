import Foundation

public struct WebSearch: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var keyword: String
    public var name: String
    /// URL with `{query}` where the search terms go.
    public var url: String
    /// Offered when nothing else matches.
    public var isFallback: Bool

    public init(id: UUID = UUID(), keyword: String, name: String, url: String, isFallback: Bool = false) {
        self.id = id
        self.keyword = keyword
        self.name = name
        self.url = url
        self.isFallback = isFallback
    }

    public static let defaults: [WebSearch] = [
        WebSearch(keyword: "g", name: "Google", url: "https://www.google.com/search?q={query}", isFallback: true),
        WebSearch(keyword: "ddg", name: "DuckDuckGo", url: "https://duckduckgo.com/?q={query}"),
        WebSearch(keyword: "gh", name: "GitHub", url: "https://github.com/search?q={query}"),
        WebSearch(keyword: "yt", name: "YouTube", url: "https://www.youtube.com/results?search_query={query}"),
        WebSearch(keyword: "wiki", name: "Wikipedia", url: "https://en.wikipedia.org/w/index.php?search={query}"),
        WebSearch(keyword: "maps", name: "Maps", url: "https://maps.apple.com/?q={query}"),
    ]

    /// The URL with `terms` percent-encoded into it, or nil if the template is not a URL.
    public func url(for terms: String) -> URL? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = terms.addingPercentEncoding(withAllowedCharacters: allowed) ?? terms
        return URL(string: url.replacingOccurrences(of: "{query}", with: encoded))
    }
}

public struct WebSearchResult: Sendable, Equatable {
    public let search: WebSearch
    public let terms: String
    public let url: URL

    public var title: String { "Search \(search.name) for “\(terms)”" }
    public var usageKey: String { "web:\(search.keyword.lowercased())" }
}

/// Keyword searches ("g latch swift") and fallbacks. Main-thread only.
public final class WebSearchStore {
    public private(set) var searches: [WebSearch]
    private let storeURL: URL?

    public init(storeURL: URL?) {
        self.storeURL = storeURL
        searches = storeURL.flatMap { JSONFile.read([WebSearch].self, from: $0) } ?? WebSearch.defaults
    }

    public func set(_ searches: [WebSearch]) {
        self.searches = searches.filter { !$0.keyword.trimmingCharacters(in: .whitespaces).isEmpty && $0.url.contains("{query}") }
        if let storeURL { JSONFile.write(self.searches, to: storeURL) }
    }

    /// "g latch swift" -> Google for "latch swift". The keyword must be followed by terms.
    public func keywordSearch(for query: String) -> WebSearchResult? {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard let space = trimmed.firstIndex(of: " ") else { return nil }
        let keyword = trimmed[..<space].lowercased()
        let terms = trimmed[space...].trimmingCharacters(in: .whitespaces)
        guard !terms.isEmpty, let search = searches.first(where: { $0.keyword.lowercased() == keyword }),
              let url = search.url(for: terms) else { return nil }
        return WebSearchResult(search: search, terms: terms, url: url)
    }

    public func fallbacks(for query: String) -> [WebSearchResult] {
        let terms = query.trimmingCharacters(in: .whitespaces)
        guard !terms.isEmpty else { return [] }
        return searches.filter(\.isFallback).compactMap { search in
            search.url(for: terms).map { WebSearchResult(search: search, terms: terms, url: $0) }
        }
    }
}
