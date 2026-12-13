import XCTest
@testable import LatchCore

final class ConversionTests: XCTestCase {
    private func units(_ query: String) -> UnitConversion.Result? { UnitConversion.convert(query) }

    func testExplicitTargets() throws {
        XCTAssertEqual(try XCTUnwrap(units("5 km to mi")).value, 3.10686, accuracy: 1e-4)
        XCTAssertEqual(try XCTUnwrap(units("10 lbs in kg")).value, 4.53592, accuracy: 1e-4)
        XCTAssertEqual(try XCTUnwrap(units("1.5 gb to mb")).value, 1500, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(units("90 min in hours")).value, 1.5, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(units("1,000 m to km")).value, 1, accuracy: 1e-9)
    }

    func testInchIsAUnitAndAConnector() throws {
        let result = try XCTUnwrap(units("5 in in cm"))
        XCTAssertEqual(result.from, "in")
        XCTAssertEqual(result.value, 12.7, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(units("6 ft in m")).value, 1.8288, accuracy: 1e-9)
    }

    func testBareUnitConvertsToItsCounterpart() throws {
        let fahrenheit = try XCTUnwrap(units("70f"))
        XCTAssertEqual(fahrenheit.to, "°C")
        XCTAssertEqual(fahrenheit.value, 21.111, accuracy: 1e-3)
        XCTAssertEqual(try XCTUnwrap(units("-40 c")).value, -40, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(units("5 miles")).to, "km")
    }

    func testNotAConversion() {
        XCTAssertNil(units("1password"))
        XCTAssertNil(units("4k video downloader"), "no bare k for kelvin")
        XCTAssertNil(units("5 kg to km"), "different kinds of unit")
        XCTAssertNil(units("1 cup"), "no counterpart, and CUP is a currency")
        XCTAssertNil(units("100 usd to aud"))
    }

    func testCurrencyStillWinsForCurrencyCodes() {
        let answers = QuickAnswers(rates: nil, localCurrency: { "aud" })
        XCTAssertEqual(answers.answer(for: "5 km to mi")?.kind, .units)
        XCTAssertEqual(answers.answer(for: "5 km to mi")?.title, "3.11 mi")
        XCTAssertEqual(answers.answer(for: "100 usd to aud")?.kind, .ratesUnavailable)
    }

    // MARK: - Time zones

    private let brisbane = TimeZone(identifier: "Australia/Brisbane")!
    /// 2026-12-13 02:00 UTC: noon in Brisbane, 2 am in London.
    private let now = Date(timeIntervalSince1970: 1_797_127_200)

    private func time(_ query: String) -> TimeZoneConversion.Result? {
        TimeZoneConversion.answer(query, now: now, local: brisbane)
    }

    func testClockParsing() {
        XCTAssertEqual(TimeZoneConversion.clock("3pm")?.hour, 15)
        XCTAssertEqual(TimeZoneConversion.clock("12am")?.hour, 0)
        XCTAssertEqual(TimeZoneConversion.clock("9:30")?.minute, 30)
        XCTAssertNil(TimeZoneConversion.clock("3"), "a bare number is not a time")
        XCTAssertNil(TimeZoneConversion.clock("13pm"))
    }

    func testTimeIn() throws {
        let london = try XCTUnwrap(time("time in london"))
        XCTAssertTrue(london.title.hasSuffix("London"), "2 am the same date: \(london.title)")
        XCTAssertEqual(london.detail, "10 hours behind Brisbane")
        let newYork = try XCTUnwrap(time("nyc time"))
        XCTAssertTrue(newYork.title.hasSuffix("New York (previous day)"), newYork.title)
        XCTAssertEqual(newYork.detail, "15 hours behind Brisbane")
        XCTAssertEqual(try XCTUnwrap(time("time in delhi")).detail, "4.5 hours behind Brisbane")
    }

    func testTimeFromPlaceToPlace() throws {
        let result = try XCTUnwrap(time("3pm sydney in london"))
        XCTAssertTrue(result.expression?.hasSuffix("Sydney") == true)
        XCTAssertTrue(result.title.hasSuffix("London"), "4 am the same day: \(result.title)")
        XCTAssertTrue(result.time.hasPrefix("4"), result.time)
    }

    func testTimeAtPlaceInLocalTime() throws {
        let result = try XCTUnwrap(time("9am london"))
        XCTAssertTrue(result.title.hasPrefix("7"), "9 am London is 7 pm Brisbane: \(result.title)")
        XCTAssertTrue(result.title.contains("Brisbane"))
        XCTAssertNotNil(time("5pm to tokyo"))
    }

    func testNotATime() {
        XCTAssertNil(time("time machine"))
        XCTAssertNil(time("screen time"))
        XCTAssertNil(time("3 london"))
        XCTAssertNil(time("now playing"))
    }
}
