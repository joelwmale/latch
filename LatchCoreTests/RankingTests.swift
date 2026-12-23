import XCTest
@testable import LatchCore

final class RankingTests: XCTestCase {
    var clock: TestClock!
    var usageURL: URL!
    var usage: UsageStore!
    var engine: SearchEngine!

    override func setUp() {
        clock = TestClock()
        usageURL = Fixtures.tempDirectory().appendingPathComponent("usage.json")
        usage = UsageStore(storeURL: usageURL, now: { [unowned self] in clock.now })
        engine = SearchEngine(usage: usage)
        engine.update(records: Fixtures.apps)
    }

    func names(_ query: String, _ engine: SearchEngine? = nil) -> [String] {
        (engine ?? self.engine).search(query).map(\.record.displayName)
    }

    func key(_ name: String) -> String {
        Fixtures.apps.first { $0.displayName == name }!.key
    }

    func launch(_ name: String, times: Int = 1, everyDays: Double = 1) {
        for _ in 0..<times {
            usage.record(.launcherLaunch, key: key(name))
            clock.advance(days: everyDays)
        }
    }

    // MARK: - The defining case

    func testPritRanksPritunlFirstAfterRepeatedLaunchesAndAfterRestart() {
        launch("Print Centre", times: 4, everyDays: 0.25)
        launch("Pritunl", times: 5, everyDays: 1)
        XCTAssertEqual(names("prit").first, "Pritunl")
        XCTAssertTrue(names("prit").contains("Print Centre"), "still offered as a fuzzy match")

        usage.saveNow()
        let reloaded = UsageStore(storeURL: usageURL, now: { [unowned self] in clock.now })
        let restarted = SearchEngine(usage: reloaded)
        restarted.update(records: Fixtures.apps)
        XCTAssertEqual(names("prit", restarted).first, "Pritunl")
        XCTAssertEqual(names("pri", restarted).first, "Pritunl")
    }

    /// "pri" is a prefix of both, so habit decides it, and a new habit takes over.
    func testHabitDecidesBetweenTwoPrefixMatches() {
        launch("Print Centre", times: 4, everyDays: 0.25)
        XCTAssertEqual(names("pri").first, "Print Centre")
        launch("Pritunl", times: 6, everyDays: 1)
        XCTAssertEqual(names("pri").first, "Pritunl")
    }

    func testTypingPrintCentreExplicitlyBeatsAPritunlHabit() {
        launch("Pritunl", times: 30, everyDays: 0.1)
        XCTAssertEqual(names("Print Centre").first, "Print Centre")
        XCTAssertEqual(names("print centre").first, "Print Centre")
        XCTAssertEqual(names("Print Center").first, "Print Centre", "base-language name still matches")
        XCTAssertEqual(names("print c").first, "Print Centre")
    }

    // MARK: - Text relevance with no history

    func testTextRelevanceWithoutHistory() {
        XCTAssertEqual(names("prit").first, "Pritunl")
        XCTAssertEqual(names("term").first, "Terminal")
        XCTAssertEqual(names("TERMINAL").first, "Terminal")
        XCTAssertEqual(names("vsc").first, "Visual Studio Code")
        XCTAssertEqual(names("studio code").first, "Visual Studio Code")
        XCTAssertEqual(names("stu cod").first, "Visual Studio Code")
        XCTAssertEqual(names("cafe").first, "Café Lounge")
        XCTAssertEqual(names("CAFÉ").first, "Café Lounge")
        XCTAssertEqual(names("plus").first, "TablePlus")
        XCTAssertEqual(names("zoom").first, "zoom.us")
        XCTAssertEqual(names("actmon").first, "Activity Monitor")
        XCTAssertEqual(names("code").first, "Codeshot", "prefix beats word-prefix with no history")
        XCTAssertTrue(names("qqq").isEmpty)
    }

    func testMatchKinds() {
        let q = NormalizedText.init
        XCTAssertEqual(Matcher.match(q("safari"), q("Safari"))?.kind, .exact)
        XCTAssertEqual(Matcher.match(q("saf"), q("Safari"))?.kind, .prefix)
        XCTAssertEqual(Matcher.match(q("code"), q("Visual Studio Code"))?.kind, .wordPrefix)
        XCTAssertEqual(Matcher.match(q("vsc"), q("Visual Studio Code"))?.kind, .acronym)
        XCTAssertEqual(Matcher.match(q("ari"), q("Safari"))?.kind, .substring)
        XCTAssertEqual(Matcher.match(q("sfr"), q("Safari"))?.kind, .fuzzy)
        XCTAssertNil(Matcher.match(q("afr"), q("Safari")), "fuzzy must start on a word start")
        XCTAssertNil(Matcher.match(q("xyz"), q("Safari")))
    }

    // MARK: - Usage boost is bounded

    func testUsageOvercomesSmallTextDifferences() {
        launch("Visual Studio Code", times: 6, everyDays: 0.5)
        XCTAssertEqual(names("code").first, "Visual Studio Code")
    }

    func testUnrelatedFavoriteCannotCrowdOutAClearMatch() {
        launch("Slack", times: 100, everyDays: 0.05)
        XCTAssertEqual(names("sk").first, "Sketch", "a prefix match beats a heavily used fuzzy match")
        XCTAssertEqual(names("sketch").first, "Sketch")
        XCTAssertLessThan(Ranking.usageBoost(1_000), Ranking.maxUsageBoost + 0.001)
    }

    func testExactNameIsNeverOutrankedByUsage() {
        launch("Pages", times: 200, everyDays: 0.01)
        XCTAssertEqual(names("preview").first, "Preview")
        XCTAssertEqual(names("photos").first, "Photos")
    }

    func testOldHabitsFade() {
        launch("Print Centre", times: 10, everyDays: 0.1)
        clock.advance(days: 60)
        launch("Pritunl", times: 1)
        XCTAssertEqual(names("pr").first, "Pritunl")
    }

    // MARK: - Aliases

    func testAliasExactMatchWins() {
        engine.update(aliases: [Alias(text: "vpn", key: key("Pritunl"))])
        XCTAssertEqual(names("vpn").first, "Pritunl")
        XCTAssertEqual(names("vp").first, "Pritunl")
        XCTAssertTrue(names("vpn").contains("ProtonVPN"))
    }

    // MARK: - Usage events

    func testLaunchAndItsActivationCountOnce() {
        let pritunl = key("Pritunl")
        usage.suppressActivations(of: pritunl, for: 10)
        XCTAssertFalse(usage.record(.activation, key: pritunl), "activation before the launch completes")
        usage.record(.launcherLaunch, key: pritunl)
        clock.advance(minutes: 0.1)
        XCTAssertFalse(usage.record(.activation, key: pritunl), "activation right after the launch")
        XCTAssertEqual(usage.records[pritunl]?.launches, 1)
        XCTAssertEqual(usage.records[pritunl]?.activations, 0)
        XCTAssertEqual(usage.score(for: pritunl), 1, accuracy: 0.01)
    }

    func testActivationsOutsideTheLauncherCount() {
        launch("Print Centre", times: 3, everyDays: 0)
        XCTAssertEqual(names("pri").first, "Print Centre")

        let pritunl = key("Pritunl")
        XCTAssertTrue(usage.record(.activation, key: pritunl))
        clock.advance(minutes: 1)
        XCTAssertFalse(usage.record(.activation, key: pritunl), "switching back and forth counts once")
        clock.advance(minutes: 15)
        XCTAssertTrue(usage.record(.activation, key: pritunl))
        XCTAssertEqual(usage.records[pritunl]?.activations, 2)

        for _ in 0..<8 {
            clock.advance(minutes: 30)
            usage.record(.activation, key: pritunl)
        }
        XCTAssertEqual(usage.records[pritunl]?.activations, 10)
        XCTAssertEqual(names("pri").first, "Pritunl")
    }

    func testResetClearsHistory() {
        launch("Print Centre", times: 5)
        usage.reset()
        XCTAssertTrue(engine.recent().isEmpty)
        XCTAssertEqual(UsageStore(storeURL: usageURL).records.count, 0)
    }

    func testEmptyQueryShowsMostUsed() {
        launch("Slack", times: 3)
        launch("Terminal", times: 6)
        XCTAssertEqual(engine.search("").map(\.record.displayName), ["Terminal", "Slack"])
    }

    func testHiddenAppsAreLeftOutOfSuggestionsOnly() throws {
        launch("Slack", times: 3)
        launch("Terminal", times: 6)
        let terminal = try XCTUnwrap(engine.records.first { $0.displayName == "Terminal" })
        engine.hiddenFromSuggestions = [try XCTUnwrap(terminal.bundleID)]
        XCTAssertEqual(engine.search("").map(\.record.displayName), ["Slack"])
        XCTAssertEqual(names("term").first, "Terminal", "still found by typing")
    }

    func testCopiesOfOneAppShowOnceAsTheNewestVersion() {
        var old = Fixtures.record("Prism", path: "/Applications/Prism.app")
        old.version = "0.7.9"
        var new = Fixtures.record("Prism", path: "/Users/me/Applications/Prism.app")
        new.version = "0.7.10"
        usage.record(.launcherLaunch, key: old.key, path: old.path)

        for records in [[old, new], [new, old]] {
            engine.update(records: records)
            XCTAssertEqual(engine.search("prism").map(\.record.path), [new.path])
            XCTAssertEqual(engine.recent().map(\.record.path), [new.path])
        }

        engine.update(records: [old])
        XCTAssertEqual(engine.search("prism").map(\.record.path), [old.path])
    }

    func testCopiesWithDifferentNamesBothShowWithTheLastUsedFirst() {
        let a = Fixtures.record("Xcode A", bundleID: "com.apple.dt.Xcode")
        let b = Fixtures.record("Xcode B", bundleID: "com.apple.dt.Xcode")
        engine.update(records: Fixtures.apps + [a, b])
        usage.record(.launcherLaunch, key: b.key, path: b.path)
        XCTAssertEqual(engine.search("xcode").map(\.record.path).prefix(2), [b.path, a.path])
    }

    func testDifferentAppsSharingANameBothShow() {
        let a = Fixtures.record("Notes", bundleID: "com.example.one", path: "/Applications/Notes.app")
        let b = Fixtures.record("Notes", bundleID: "com.example.two", path: "/Applications/Other/Notes.app")
        engine.update(records: [a, b])
        XCTAssertEqual(engine.search("notes").count, 2)
    }

    // MARK: - Live updates

    func testNewAppAppearsOnActiveQueryAndSelectionIsKept() {
        let model = LauncherModel(engine: engine, emoji: nil)
        model.setQuery("p")
        model.moveSelection(by: 2)
        let selected = model.selectedItem?.id

        model.catalogDidChange(records: Fixtures.apps + [Fixtures.record("Pa")])
        XCTAssertEqual(model.selectedItem?.id, selected)
        XCTAssertTrue(model.items.contains { $0.id == "app:/Applications/Pa.app" })
    }
}
