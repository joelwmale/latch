import Foundation

/// A computed answer shown above search results: arithmetic, a unit, time zone or currency conversion.
public struct QuickAnswer: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case math, currency, units, time
        /// Recognised as a conversion, but no rates have been downloaded yet.
        case ratesUnavailable
    }

    public let kind: Kind
    /// What was asked, shown muted before the answer: "1+4", "100.00 USD".
    public let expression: String?
    public let title: String
    public let detail: String?
    /// What Return copies; nil when there is nothing to copy.
    public let copyText: String?
}

public final class QuickAnswers {
    private let rates: RatesStore?
    private let local: () -> String
    private let now: () -> Date
    private let localZone: () -> TimeZone

    public init(rates: RatesStore?, localCurrency: @escaping () -> String = { CurrencyParser.localCurrency },
                now: @escaping () -> Date = Date.init, localZone: @escaping () -> TimeZone = { .current }) {
        self.rates = rates
        self.local = localCurrency
        self.now = now
        self.localZone = localZone
    }

    public func answer(for query: String) -> QuickAnswer? {
        if let value = Calculator.evaluate(query) {
            return QuickAnswer(kind: .math, expression: query.trimmingCharacters(in: .whitespaces), title: Calculator.display(value), detail: nil, copyText: Calculator.plain(value))
        }
        if let time = TimeZoneConversion.answer(query, now: now(), local: localZone()) {
            return QuickAnswer(kind: .time, expression: time.expression, title: time.title, detail: time.detail, copyText: time.time)
        }
        if let converted = UnitConversion.convert(query) {
            let value = Self.formatMeasure(converted.value)
            return QuickAnswer(kind: .units, expression: "\(Self.formatMeasure(converted.amount)) \(converted.from)",
                               title: "\(value) \(converted.to)", detail: nil,
                               copyText: value.replacingOccurrences(of: Self.groupingSeparator, with: ""))
        }
        return currency(query)
    }

    /// At most two decimals from 1 up, four significant digits below, nothing trailing.
    static func formatMeasure(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        if abs(value) >= 1 || value == 0 {
            formatter.maximumFractionDigits = abs(value) >= 100 ? 1 : 2
        } else {
            formatter.usesSignificantDigits = true
            formatter.maximumSignificantDigits = 4
        }
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    private func currency(_ query: String) -> QuickAnswer? {
        let known = rates?.rates
        let isCurrency: (String) -> Bool = { word in known?.knows(word) ?? CurrencyParser.looksLikeCurrency(word) }
        let codes = known.map { Array($0.perUSD.keys) } ?? Locale.commonISOCurrencyCodes.map { $0.lowercased() }
        guard let parsed = CurrencyParser.parse(query, local: local(), isCurrency: isCurrency, codes: codes) else { return nil }
        rates?.refreshIfStale()
        guard let known, let converted = known.convert(parsed.amount, from: parsed.from, to: parsed.to) else {
            return QuickAnswer(kind: .ratesUnavailable, expression: nil, title: "Exchange rates unavailable",
                               detail: "Latch downloads them when online", copyText: nil)
        }
        let amount = Self.format(converted, code: parsed.to)
        return QuickAnswer(
            kind: .currency,
            expression: "\(Self.format(parsed.amount, code: parsed.from)) \(parsed.from.uppercased())",
            title: "\(amount) \(parsed.to.uppercased())",
            detail: "Rates from \(Self.displayDate(known.date))",
            copyText: amount.replacingOccurrences(of: Self.groupingSeparator, with: "")
        )
    }

    static var groupingSeparator: String { Locale.current.groupingSeparator ?? "," }

    /// Two decimals for ordinary currencies; significant digits for crypto and tiny values.
    static func format(_ value: Double, code: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        if Locale.commonISOCurrencyCodes.contains(code.uppercased()), abs(value) >= 0.01 || value == 0 {
            formatter.minimumFractionDigits = 2
            formatter.maximumFractionDigits = 2
        } else {
            formatter.usesSignificantDigits = true
            formatter.maximumSignificantDigits = 6
        }
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    static func displayDate(_ iso: String) -> String {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: iso) else { return iso }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}
