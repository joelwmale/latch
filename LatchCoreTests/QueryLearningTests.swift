import XCTest
@testable import LatchCore

final class QueryLearningTests: XCTestCase {
    var clock: TestClock!
    var usage: UsageStore!
    var memory: QueryMemory!
    var memoryURL: URL!
    var engine: SearchEngine!

    override func setUp() {
        clock = TestClock()
        memoryURL = Fixtures.tempDirectory().appendingPathComponent("queries.json")
        usage = UsageStore(storeURL: nil, now: { [unowned self] in clock.now })
        memory = QueryMemory(storeURL: memoryURL, now: { [unowned self] in clock.now })
        engine = SearchEngine(usage: usage, memory: memory)
        engine.update(records: Fixtures.apps)
    }

    func first(_ query: String, _ engine: SearchEngine? = nil) -> String? {
        (engine ?? self.engine).search(query).first?.record.displayName
    }

    func key(_ name: String) -> String { Fixtures.apps.first { $0.displayName == name }!.key }

    func choose(_ name: String, typing query: String, times: Int = 1) {
        for _ in 0..<times {
            memory.recordSelection(query: query, key: key(name))
            clock.advance(minutes: 30)
        }
    }

    func testPickingAnAppForAQueryTeachesThatQuery() {
        XCTAssertNotEqual(first("p"), "Pritunl")
        choose("Pritunl", typing: "p", times: 2)
        XCTAssertEqual(first("p"), "Pritunl")
        XCTAssertNotEqual(first("ph"), "Pritunl", "only queries the app matches")
    }

    func testLongerQueriesTeachTheirPrefixes() {
        choose("Pritunl", typing: "prit", times: 3)
        XCTAssertEqual(first("p"), "Pritunl")
        XCTAssertEqual(first("pr"), "Pritunl")
    }

    func testAnExactNameStillWinsOverALearnedQuery() {
        choose("Pages", typing: "preview", times: 0)
        choose("Photos", typing: "pho", times: 20)
        usage.record(.launcherLaunch, key: key("Photos"))
        XCTAssertEqual(first("photos"), "Photos")
        choose("Preview", typing: "p", times: 20)
        XCTAssertEqual(first("pages"), "Pages", "exact name beats a learned partial plus usage")
    }

    func testMemorySurvivesRestartAndFades() {
        choose("Pritunl", typing: "p", times: 3)
        memory.saveNow()
        let reloaded = QueryMemory(storeURL: memoryURL, now: { [unowned self] in clock.now })
        memory = reloaded
        let restarted = SearchEngine(usage: usage, memory: reloaded)
        restarted.update(records: Fixtures.apps)
        XCTAssertEqual(first("p", restarted), "Pritunl")

        clock.advance(days: 120)
        choose("Preview", typing: "p", times: 1)
        XCTAssertEqual(first("p", restarted), "Preview")
    }

    func testNormalizationFoldsCaseAndSpacing() {
        XCTAssertEqual(QueryMemory.normalize("Print Cé"), "printce")
        XCTAssertEqual(QueryMemory.normalize("  "), "")
    }

    // MARK: - Typos

    func testOneTypoStillFindsTheApp() {
        XCTAssertEqual(first("pirtunl"), "Pritunl", "swapped letters")
        XCTAssertEqual(first("prtunl"), "Pritunl", "missing letter")
        XCTAssertEqual(first("priitunl"), "Pritunl", "extra letter")
        XCTAssertEqual(first("pritumk"), nil, "two edits is too many")
        XCTAssertEqual(first("termnal"), "Terminal")
        XCTAssertEqual(first("sketc"), "Sketch")
        XCTAssertEqual(first("studoi"), "Visual Studio Code", "typo in a later word")
    }

    func testTypoMatchesRankBelowRealMatches() {
        XCTAssertEqual(Matcher.match(NormalizedText("sfri"), NormalizedText("Safari"))?.kind, .fuzzy)
        XCTAssertEqual(Matcher.match(NormalizedText("safr"), NormalizedText("Safari"))?.kind, .typo)
        XCTAssertEqual(Matcher.match(NormalizedText("safair"), NormalizedText("Safari"))?.kind, .typo)
        XCTAssertNil(Matcher.match(NormalizedText("sfa"), NormalizedText("Safari")).flatMap { $0.kind == .typo ? $0 : nil },
                     "no typo matching under four letters")
    }
}
