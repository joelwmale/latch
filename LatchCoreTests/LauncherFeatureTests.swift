import XCTest
@testable import LatchCore

final class FakeFileSearch: FileSearching {
    var requests: [(text: String, completion: ([FileHit]) -> Void)] = []
    var cancelled = 0

    func search(_ text: String, completion: @escaping ([FileHit]) -> Void) {
        requests.append((text, completion))
    }

    func cancel() { cancelled += 1 }
}

final class LauncherFeatureTests: XCTestCase {
    var usage: UsageStore!
    var files: FakeFileSearch!
    var running: [RunningApp] = []
    var outputs: [AudioOutput] = []
    var model: LauncherModel!

    override func setUp() {
        usage = UsageStore(storeURL: nil)
        files = FakeFileSearch()
        running = [RunningApp(name: "Slack", bundleID: "com.example.slack", path: "/Applications/Slack.app", pid: 42)]
        let engine = SearchEngine(usage: usage)
        engine.update(records: Fixtures.apps)
        model = LauncherModel(engine: engine, emoji: nil, answers: QuickAnswers(rates: nil),
                              commands: CommandIndex(usage: usage, runningApps: { [unowned self] in running },
                                                     audioOutputs: { [unowned self] in outputs }),
                              webSearches: WebSearchStore(storeURL: nil), files: files)
    }

    var titles: [String] {
        model.items.map { item in
            switch item {
            case .app(let r): r.record.displayName
            case .command(let r): r.command.name
            case .file(let r): "file:\(r.hit.name)"
            case .web(let r): r.title
            case .answer(let a): "= \(a.title)"
            case .emoji(let r): r.entry.emoji
            case .action(let a): "action:\(a.title)"
            case .workflow(let r): "workflow:\(r.title)"
            }
        }
    }

    // MARK: - Web searches

    func testKeywordSearchComesFirst() throws {
        model.setQuery("g latch swift")
        guard case .web(let result)? = model.items.first else { return XCTFail("expected a web search, got \(titles)") }
        XCTAssertEqual(result.search.name, "Google")
        XCTAssertEqual(result.url.absoluteString, "https://www.google.com/search?q=latch%20swift")
        XCTAssertTrue(files.requests.isEmpty, "a keyword search is not a file search")
    }

    func testKeywordNeedsTerms() {
        XCTAssertNil(model.webSearches?.keywordSearch(for: "g "))
        XCTAssertNil(model.webSearches?.keywordSearch(for: "g"))
        XCTAssertNil(model.webSearches?.keywordSearch(for: "nope latch"), "unknown keyword")
    }

    func testFallbackOnlyWhenNothingMatches() {
        model.setQuery("zzqxv")
        XCTAssertEqual(titles, ["Search Google for “zzqxv”"])
        model.setQuery("safari")
        XCTAssertFalse(titles.contains { $0.hasPrefix("Search") })
    }

    func testFilesReplaceTheFallback() {
        model.setQuery("zzqxv")
        XCTAssertEqual(titles, ["Search Google for “zzqxv”"])
        files.requests.last?.completion([hit("zzqxv notes.txt")])
        XCTAssertEqual(titles, ["file:zzqxv notes.txt"])
        XCTAssertEqual(model.selectedIndex, 0)
    }

    func testSearchTermsAreEncoded() {
        let search = WebSearch(keyword: "x", name: "X", url: "https://x.test/?q={query}")
        XCTAssertEqual(search.url(for: "a&b=c d#e")?.absoluteString, "https://x.test/?q=a%26b%3Dc%20d%23e")
    }

    // MARK: - Commands

    func testCommandsRankWithApps() {
        model.setQuery("restart")
        XCTAssertEqual(titles.first, "Restart")
        model.setQuery("shutdown")
        XCTAssertEqual(titles.first, "Shut Down", "keyword")
        model.setQuery("safari")
        XCTAssertEqual(titles.first, "Safari")
    }

    func testQuitListsRunningApps() {
        model.setQuery("quit sl")
        XCTAssertEqual(titles.first, "Quit Slack")
        model.setQuery("force quit sl")
        XCTAssertEqual(titles.first, "Force Quit Slack")
        model.setQuery("slack")
        XCTAssertFalse(titles.contains("Quit Slack"), "quit commands only for a quit query")
    }

    func testSoundListsOutputsWithTheCurrentOneLast() {
        outputs = [
            AudioOutput(uid: "speakers", name: "Studio Speakers", kind: .usb, isCurrent: true),
            AudioOutput(uid: "airpods", name: "AirPods Pro", kind: .headphones, isCurrent: false),
        ]
        model.setQuery("sound")
        XCTAssertEqual(Array(titles.prefix(1)), ["AirPods Pro"])
        XCTAssertLessThan(titles.firstIndex(of: "AirPods Pro")!, titles.firstIndex(of: "Studio Speakers")!)

        outputs = [
            AudioOutput(uid: "speakers", name: "Studio Speakers", kind: .usb, isCurrent: false),
            AudioOutput(uid: "airpods", name: "AirPods Pro", kind: .headphones, isCurrent: true),
        ]
        model.setQuery("soun")
        XCTAssertEqual(titles.first, "Studio Speakers", "after switching, the other output comes first")

        model.setQuery("airpods")
        XCTAssertEqual(titles.first, "AirPods Pro")
    }

    func testDestructiveCommandNeedsASecondReturn() throws {
        model.setQuery("restart")
        let item = try XCTUnwrap(model.selectedItem)
        var runs = 0

        XCTAssertFalse(model.perform(item) { _ in runs += 1 })
        XCTAssertEqual(runs, 0, "the first Return only arms Restart")
        XCTAssertEqual(model.armedItemID, item.id)

        model.moveSelection(by: 1)
        model.moveSelection(by: -1)
        XCTAssertNil(model.armedItemID, "moving away disarms")
        XCTAssertFalse(model.perform(item) { _ in runs += 1 })
        XCTAssertEqual(runs, 0)

        XCTAssertTrue(model.perform(item) { _ in runs += 1 })
        XCTAssertEqual(runs, 1)
    }

    func testTypingDisarms() throws {
        model.setQuery("restart")
        let item = try XCTUnwrap(model.selectedItem)
        model.perform(item) { _ in }
        model.setQuery("restar")
        model.setQuery("restart")
        var runs = 0
        model.perform(item) { _ in runs += 1 }
        XCTAssertEqual(runs, 0)
    }

    func testHarmlessCommandRunsAtOnce() throws {
        model.setQuery("sleep")
        let item = try XCTUnwrap(model.selectedItem)
        var runs = 0
        XCTAssertTrue(model.perform(item) { _ in runs += 1 })
        XCTAssertEqual(runs, 1)
    }

    // MARK: - Actions

    func testActionsReplaceResultsAndComeBack() throws {
        model.setQuery("sa")
        model.select(index: 0)
        let selected = try XCTUnwrap(model.selectedItem)
        let actions = ItemAction.actions(for: selected, isRunning: true)
        XCTAssertEqual(actions.map(\.kind), [.open, .reveal, .copyPath, .quit, .forceQuit])
        XCTAssertTrue(model.showActions(actions))
        XCTAssertEqual(model.actionTarget, selected)
        XCTAssertEqual(titles.first, "action:Open")

        model.hideActions()
        XCTAssertNil(model.actionTarget)
        XCTAssertEqual(model.selectedItem?.id, selected.id)
    }

    func testForceQuitActionNeedsASecondReturn() throws {
        model.setQuery("slack")
        model.showActions(ItemAction.actions(for: try XCTUnwrap(model.selectedItem), isRunning: true))
        let forceQuit = try XCTUnwrap(model.items.first { $0 == .action(ItemAction(.forceQuit, "Force Quit", "xmark.octagon")) })
        var runs = 0
        XCTAssertFalse(model.perform(forceQuit) { _ in runs += 1 })
        XCTAssertEqual(runs, 0, "the first Return only arms Force Quit")
        XCTAssertTrue(model.perform(forceQuit) { _ in runs += 1 })
        XCTAssertEqual(runs, 1)

        let quit = try XCTUnwrap(model.items.first { $0 == .action(ItemAction(.quit, "Quit", "xmark.circle")) })
        XCTAssertTrue(model.perform(quit) { _ in runs += 1 }, "plain Quit lets the app ask about unsaved work")
    }

    func testTypingLeavesActions() throws {
        model.setQuery("sa")
        model.showActions(ItemAction.actions(for: try XCTUnwrap(model.selectedItem), isRunning: false))
        model.setQuery("saf")
        XCTAssertNil(model.actionTarget)
        XCTAssertEqual(titles.first, "Safari")
    }

    func testNoActionsForCommandsOrPanes() {
        model.setQuery("restart")
        XCTAssertFalse(model.showActions(ItemAction.actions(for: model.selectedItem!, isRunning: false)))
    }

    // MARK: - Files

    func hit(_ name: String, daysAgo: Double? = nil) -> FileHit {
        FileHit(path: "/Users/me/Documents/\(name)", name: name, lastUsed: daysAgo.map { Date().addingTimeInterval(-$0 * 86_400) })
    }

    func testFilesArriveBelowAppsAndKeepTheSelection() throws {
        model.setQuery("pri")
        let first = try XCTUnwrap(model.selectedItem)
        XCTAssertEqual(files.requests.last?.text, "pri")
        files.requests.last?.completion([hit("Pricing.pdf", daysAgo: 1), hit("Prints.zip"), hit("Primer.md"), hit("Prior.txt")])

        XCTAssertEqual(model.selectedItem?.id, first.id, "a late file never takes the selection")
        let fileRows = model.items.enumerated().filter { if case .file = $0.element { true } else { false } }
        XCTAssertEqual(fileRows.count, FileRanking.maxResults)
        let lastApp = model.items.lastIndex { if case .app = $0 { true } else { false } } ?? -1
        XCTAssertTrue(fileRows.allSatisfy { $0.offset > lastApp }, "files come after apps: \(titles)")
        XCTAssertEqual(titles.first { $0.hasPrefix("file:") }, "file:Pricing.pdf", "recently used ranks first")
    }

    func testStaleFileResultsAreIgnored() {
        model.setQuery("pri")
        let stale = files.requests.last!.completion
        model.setQuery("pag")
        stale([hit("Pricing.pdf")])
        XCTAssertFalse(titles.contains("file:Pricing.pdf"))
    }

    func testShortQueriesDoNotSearchFiles() {
        model.setQuery("pr")
        XCTAssertTrue(files.requests.isEmpty)
    }

    func testUselessPathsAreFiltered() {
        let home = "/Users/me"
        XCTAssertTrue(FileRanking.isUseful(path: "/Users/me/Documents/Report.pdf", home: home))
        XCTAssertTrue(FileRanking.isUseful(path: "/Users/me/Library/CloudStorage/GoogleDrive-x/My Drive/a.pdf", home: home))
        XCTAssertFalse(FileRanking.isUseful(path: "/Users/me/Library/Application Support/X/cache.db", home: home))
        XCTAssertFalse(FileRanking.isUseful(path: "/Users/me/Code/app/node_modules/x/README.md", home: home))
        XCTAssertFalse(FileRanking.isUseful(path: "/Users/me/Code/app/vendor/x/README.md", home: home))
        XCTAssertFalse(FileRanking.isUseful(path: "/Users/me/.config/thing.json", home: home))
        XCTAssertFalse(FileRanking.isUseful(path: "/Users/me/Apps/Foo.app/Contents/Info.plist", home: home))
        XCTAssertTrue(FileRanking.isUseful(path: "/Users/me/Apps/Foo.app", home: home), "the bundle itself is fine")
    }

    func testSpotlightQueryStripsSyntax() {
        XCTAssertEqual(SpotlightFileSearch.queryString(for: "seo \"rep*"),
                       "kMDItemDisplayName == \"seo*\"cdw && kMDItemDisplayName == \"rep*\"cdw && kMDItemContentTypeTree != \"com.apple.application-bundle\"")
        XCTAssertNil(SpotlightFileSearch.queryString(for: " \" "))
    }
}
