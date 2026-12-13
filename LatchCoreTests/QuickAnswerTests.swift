import XCTest
@testable import LatchCore

final class QuickAnswerTests: XCTestCase {
    func value(_ text: String) -> Double? { Calculator.evaluate(text) }

    func testArithmetic() {
        XCTAssertEqual(value("1+4"), 5)
        XCTAssertEqual(value("2 + 3 * 4"), 14)
        XCTAssertEqual(value("(2 + 3) * 4"), 20)
        XCTAssertEqual(value("2^10"), 1024)
        XCTAssertEqual(value("2^3^2"), 512, "power is right-associative")
        XCTAssertEqual(value("-3 + 5"), 2)
        XCTAssertEqual(value("10 / 4"), 2.5)
        XCTAssertEqual(value("6 × 7"), 42)
        XCTAssertEqual(value("1,000 * 3"), 3000)
        XCTAssertEqual(value("sqrt(16) + 1"), 5)
        XCTAssertEqual(value("2 * pi")!, 2 * .pi, accuracy: 1e-12)
    }

    func testPercent() {
        XCTAssertEqual(value("200 + 10%")!, 220, accuracy: 1e-9)
        XCTAssertEqual(value("200 - 25%")!, 150, accuracy: 1e-9)
        XCTAssertEqual(value("15% * 80")!, 12, accuracy: 1e-9)
        XCTAssertEqual(value("50%"), 0.5)
    }

    func testNotArithmetic() {
        XCTAssertNil(value("42"), "a plain number is not a calculation")
        XCTAssertNil(value("prit"))
        XCTAssertNil(value("1 +"))
        XCTAssertNil(value("1 / 0"), "infinity is not shown")
        XCTAssertNil(value("(1 + 2"))
        XCTAssertNil(value("2024 macbook"))
    }

    func testFormatting() {
        XCTAssertEqual(Calculator.plain(1234567.5), "1234567.5")
        XCTAssertEqual(Calculator.plain(5), "5")
        XCTAssertEqual(Calculator.plain(0.1 + 0.2), "0.3")
    }

    // MARK: - Currency

    let rates = ExchangeRates(date: "2026-12-12", perUSD: ["aud": 1.5, "eur": 0.9, "gbp": 0.8, "btc": 0.00001])

    func parse(_ text: String, local: String = "aud") -> CurrencyQuery? {
        CurrencyParser.parse(text, local: local, isCurrency: rates.knows)
    }

    func testCurrencyParsing() {
        XCTAssertEqual(parse("100 usd to aud"), CurrencyQuery(amount: 100, from: "usd", to: "aud"))
        XCTAssertEqual(parse("100usd in eur"), CurrencyQuery(amount: 100, from: "usd", to: "eur"))
        XCTAssertEqual(parse("100 USD EUR"), CurrencyQuery(amount: 100, from: "usd", to: "eur"))
        XCTAssertEqual(parse("100 usd"), CurrencyQuery(amount: 100, from: "usd", to: "aud"), "to the local currency")
        XCTAssertEqual(parse("100 aud"), CurrencyQuery(amount: 100, from: "aud", to: "usd"), "local currency goes to USD")
        XCTAssertEqual(parse("€20"), CurrencyQuery(amount: 20, from: "eur", to: "aud"))
        XCTAssertEqual(parse("$5 to eur"), CurrencyQuery(amount: 5, from: "aud", to: "eur"), "$ is the local dollar")
        XCTAssertEqual(parse("$5 to eur", local: "eur"), CurrencyQuery(amount: 5, from: "usd", to: "eur"))
        XCTAssertEqual(parse("(40+2) gbp to usd"), CurrencyQuery(amount: 42, from: "gbp", to: "usd"))
        XCTAssertEqual(parse("1,000 usd"), CurrencyQuery(amount: 1000, from: "usd", to: "aud"))
        XCTAssertNil(parse("100 apps"))
        XCTAssertNil(parse("usd"))
        XCTAssertNil(parse("1 + 4"))
    }

    func testPartlyTypedTargetCompletes() {
        let codes = ["usd", "aud", "eur", "gbp", "afn", "ars", "awg", "btc"]
        func parse(_ text: String) -> CurrencyQuery? {
            CurrencyParser.parse(text, local: "aud", isCurrency: { codes.contains($0) }, codes: codes)
        }
        XCTAssertEqual(parse("10 usd to au"), CurrencyQuery(amount: 10, from: "usd", to: "aud"))
        XCTAssertEqual(parse("10 aud to us"), CurrencyQuery(amount: 10, from: "aud", to: "usd"))
        XCTAssertEqual(parse("10 usd to a"), nil, "one letter is too little")
        XCTAssertEqual(parse("10 usd to ar"), CurrencyQuery(amount: 10, from: "usd", to: "ars"))
        XCTAssertEqual(parse("€5 to gb"), CurrencyQuery(amount: 5, from: "eur", to: "gbp"))
        XCTAssertNil(parse("10 au"), "a lone partial word is not a conversion")
        XCTAssertNil(parse("10 usd to apps"))
        XCTAssertEqual(CurrencyParser.complete("eu", local: "aud", codes: ["eur", "eux"]), "eur", "popular first")
    }

    func testConversion() throws {
        XCTAssertEqual(try XCTUnwrap(rates.convert(100, from: "usd", to: "aud")), 150, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(rates.convert(90, from: "eur", to: "gbp")), 80, accuracy: 1e-9)
    }

    func testAnswers() throws {
        let store = RatesStore(storeURL: nil)
        store.update(rates)
        let answers = QuickAnswers(rates: store, localCurrency: { "aud" })

        let math = try XCTUnwrap(answers.answer(for: "1+4"))
        XCTAssertEqual(math.kind, .math)
        XCTAssertEqual(math.copyText, "5")

        let money = try XCTUnwrap(answers.answer(for: "100 usd to aud"))
        XCTAssertEqual(money.kind, .currency)
        XCTAssertTrue(money.title.hasSuffix("AUD"))
        XCTAssertEqual(money.copyText, "150.00")
        XCTAssertNil(answers.answer(for: "prit"))
    }

    func testFeedParsing() throws {
        let data = Data(#"{"date":"2026-12-12","usd":{"aud":1.52,"eur":0.91,"1inch":3.2}}"#.utf8)
        let parsed = try XCTUnwrap(ExchangeRates(feed: data))
        XCTAssertEqual(parsed.date, "2026-12-12")
        XCTAssertEqual(parsed.perUSD["aud"], 1.52)
        XCTAssertEqual(parsed.perUSD["usd"], 1)
    }

    func testModelPutsTheAnswerFirst() {
        let model = LauncherModel(engine: SearchEngine(usage: UsageStore(storeURL: nil)), emoji: nil,
                                  answers: QuickAnswers(rates: nil))
        model.engine.update(records: Fixtures.apps)
        model.setQuery("1+4")
        guard case .answer(let answer)? = model.items.first else { return XCTFail("expected an answer first") }
        XCTAssertEqual(answer.title, "5")
    }
}
