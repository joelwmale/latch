import Foundation

/// Daily rates per 1 USD, from the public-domain fawazahmed0 currency API.
public struct ExchangeRates: Codable, Equatable, Sendable {
    /// The feed's date, YYYY-MM-DD.
    public let date: String
    /// Lowercase code -> units per 1 USD. Includes "usd": 1.
    public let perUSD: [String: Double]

    public init(date: String, perUSD: [String: Double]) {
        self.date = date
        var rates = perUSD
        rates["usd"] = 1
        self.perUSD = rates
    }

    /// Parses the feed's `currencies/usd.min.json`: {"date": "...", "usd": {"aud": 1.5, ...}}.
    public init?(feed data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let date = object["date"] as? String,
              let rates = object["usd"] as? [String: Any] else { return nil }
        self.init(date: date, perUSD: rates.compactMapValues { ($0 as? NSNumber)?.doubleValue })
    }

    public func convert(_ amount: Double, from: String, to: String) -> Double? {
        guard let fromRate = perUSD[from], let toRate = perUSD[to], fromRate > 0 else { return nil }
        return amount / fromRate * toRate
    }

    public func knows(_ code: String) -> Bool { perUSD[code] != nil }
}

public struct CurrencyQuery: Equatable, Sendable {
    public let amount: Double
    public let from: String
    public let to: String
}

public enum CurrencyParser {
    static let connectors: Set<String> = ["to", "in", "as", "=", "->", "→", "into"]
    static let symbols: [Character: String] = ["€": "eur", "£": "gbp", "¥": "jpy", "₹": "inr", "₩": "krw", "₿": "btc"]

    /// The user's own currency, which "$" and a bare "100 usd" refer to.
    public static var localCurrency: String {
        Locale.current.currency?.identifier.lowercased() ?? "usd"
    }

    /// "100 usd to aud", "100usd aud", "€20 in usd", "(40+2) gbp", "$5 to eur".
    /// `isCurrency` decides which words are currency codes.
    /// Most-used currencies, for completing a partly typed code.
    static let popular = ["usd", "eur", "gbp", "jpy", "aud", "cad", "nzd", "chf", "cny", "hkd", "sgd", "inr", "krw", "sek", "nok", "mxn", "brl", "zar"]

    /// The currency a partly typed last word most likely means: "au" -> "aud". Prefers the
    /// local currency, then popular ones. Two letters at least, so ordinary words stay words.
    public static func complete(_ partial: String, local: String, codes: [String]) -> String? {
        guard partial.count == 2, partial.allSatisfy(\.isLetter) else { return nil }
        let candidates = codes.filter { $0.count == 3 && $0.hasPrefix(partial) && $0.allSatisfy(\.isLetter) }
        guard !candidates.isEmpty else { return nil }
        if candidates.contains(local) { return local }
        return popular.first(where: candidates.contains) ?? candidates.min()
    }

    public static func parse(_ text: String, local: String = localCurrency, isCurrency: (String) -> Bool,
                             codes: [String] = []) -> CurrencyQuery? {
        var input = text.trimmingCharacters(in: .whitespaces).lowercased()
        var symbolCurrency: String?
        if let first = input.first, let code = first == "$" ? dollarCurrency(local: local) : symbols[first] {
            symbolCurrency = code
            input.removeFirst()
        }

        // Split the amount (arithmetic) from the words after it.
        let amountChars = Set("0123456789.,+-*/×÷^()% ")
        let amountPart = String(input.prefix { amountChars.contains($0) })
        let rest = input.dropFirst(amountPart.count)
        guard amountPart.contains(where: \.isNumber) else { return nil }
        let amount = Calculator.evaluate(amountPart) ?? Double(amountPart.filter { $0 != "," && !$0.isWhitespace })
        guard let amount else { return nil }

        var words = rest.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        words.removeAll { connectors.contains($0) }
        if let last = words.last, !isCurrency(last), words.count + (symbolCurrency == nil ? 0 : 1) >= 2,
           let completed = complete(last, local: local, codes: codes) {
            words[words.count - 1] = completed
        }
        guard words.allSatisfy(isCurrency) else { return nil }

        switch (symbolCurrency, words.count) {
        case (let from?, 0):
            return from == local ? nil : CurrencyQuery(amount: amount, from: from, to: local)
        case (let from?, 1):
            return CurrencyQuery(amount: amount, from: from, to: words[0])
        case (nil, 1):
            let to = words[0] == local ? "usd" : local
            return words[0] == to ? nil : CurrencyQuery(amount: amount, from: words[0], to: to)
        case (nil, 2):
            return CurrencyQuery(amount: amount, from: words[0], to: words[1])
        default:
            return nil
        }
    }

    /// "$" means the local currency when it is a dollar, otherwise US dollars.
    static func dollarCurrency(local: String) -> String {
        let dollars: Set<String> = ["usd", "aud", "cad", "nzd", "sgd", "hkd", "twd", "mxn"]
        return dollars.contains(local) ? local : "usd"
    }

    /// Plausible-looking code words, for when no rates have been downloaded yet.
    public static func looksLikeCurrency(_ word: String) -> Bool {
        Locale.commonISOCurrencyCodes.contains(word.uppercased()) || ["btc", "eth"].contains(word)
    }
}

/// Keeps exchange rates on disk and refreshes them about twice a day. The only network
/// access Latch makes: one GET of a public file, with nothing about the user in it.
public final class RatesStore {
    public static let feeds = [
        URL(string: "https://cdn.jsdelivr.net/npm/@fawazahmed0/currency-api@latest/v1/currencies/usd.min.json")!,
        URL(string: "https://latest.currency-api.pages.dev/v1/currencies/usd.min.json")!,
    ]
    public static let maxAge: TimeInterval = 12 * 3600

    public private(set) var rates: ExchangeRates?
    public private(set) var fetchedAt: Date?
    public var onChange: (() -> Void)?

    private let storeURL: URL?
    private let session: URLSession
    private var fetching = false

    struct Cache: Codable {
        let rates: ExchangeRates
        let fetchedAt: Date
    }

    public init(storeURL: URL?, session: URLSession = .shared) {
        self.storeURL = storeURL
        self.session = session
        if let storeURL, let cache = JSONFile.read(Cache.self, from: storeURL) {
            rates = cache.rates
            fetchedAt = cache.fetchedAt
        }
    }

    public var isStale: Bool {
        guard let fetchedAt else { return true }
        return Date().timeIntervalSince(fetchedAt) > Self.maxAge
    }

    /// Call from the main thread. Updates and calls `onChange` on the main thread.
    public func refreshIfStale() {
        guard isStale, !fetching else { return }
        fetching = true
        fetch(from: Self.feeds)
    }

    private func fetch(from feeds: [URL]) {
        guard let url = feeds.first else {
            fetching = false
            return
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("Latch", forHTTPHeaderField: "User-Agent")
        session.dataTask(with: request) { [weak self] data, response, _ in
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
            let rates = ok ? data.flatMap(ExchangeRates.init(feed:)) : nil
            DispatchQueue.main.async {
                guard let self else { return }
                guard let rates else { return self.fetch(from: Array(feeds.dropFirst())) }
                self.fetching = false
                self.update(rates)
            }
        }.resume()
    }

    public func update(_ rates: ExchangeRates, fetchedAt: Date = Date()) {
        self.rates = rates
        self.fetchedAt = fetchedAt
        if let storeURL { JSONFile.write(Cache(rates: rates, fetchedAt: fetchedAt), to: storeURL) }
        onChange?()
    }
}
