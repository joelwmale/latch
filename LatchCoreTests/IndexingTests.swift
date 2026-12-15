import XCTest
@testable import LatchCore

/// Real bundles on disk, real FSEvents. Each test gets its own watched root.
final class IndexingTests: XCTestCase {
    var root: URL!
    var staging: URL!
    var storeURL: URL!
    var catalog: AppCatalog!
    var latest: [AppRecord] = []
    var changes: [AppCatalog.Change] = []
    var onChange: ((AppCatalog.Change) -> Void)?

    override func setUp() {
        let base = Fixtures.tempDirectory()
        root = base.appendingPathComponent("Applications")
        staging = base.appendingPathComponent("staging")
        storeURL = base.appendingPathComponent("index.json")
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
    }

    override func tearDown() {
        catalog = nil
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    func startCatalog() {
        catalog = AppCatalog(roots: [ScanRoot(root.path)], settingsDirectory: nil, storeURL: storeURL, preferences: ["en"])
        catalog.onChange = { [unowned self] change in
            latest = change.records
            changes.append(change)
            onChange?(change)
        }
        let ready = expectation(description: "first reconcile")
        onChange = { change in if change.trigger == .reconcile { ready.fulfill() } }
        catalog.start()
        wait(for: [ready], timeout: 5)
        onChange = nil
        // FSEvents needs a moment after start before it reports.
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    }

    func waitUntil(_ description: String, timeout: TimeInterval = 5, _ condition: @escaping ([AppRecord]) -> Bool) {
        if condition(latest) { return }
        let done = expectation(description: description)
        var fulfilled = false
        onChange = { change in
            if !fulfilled, condition(change.records) { fulfilled = true; done.fulfill() }
        }
        wait(for: [done], timeout: timeout)
        onChange = nil
    }

    func names() -> Set<String> { Set(latest.map(\.displayName)) }

    // MARK: -

    func testInitialScanFindsNestedAppsAndSkipsTheRest() {
        Fixtures.makeBundle(at: root.appendingPathComponent("Top.app"), name: "Top", bundleID: "test.top")
        Fixtures.makeBundle(at: root.appendingPathComponent("Folder/Nested.app"), name: "Nested", bundleID: "test.nested")
        Fixtures.makeBundle(at: root.appendingPathComponent("Top.app/Contents/Helpers/Inner.app"), name: "Inner", bundleID: "test.inner")
        Fixtures.makeBundle(at: root.appendingPathComponent("Broken.app"), name: "Broken", bundleID: "test.broken", executable: false)
        try! "x".write(to: root.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)

        startCatalog()
        XCTAssertEqual(names(), ["Top", "Nested"])
    }

    func testRenameMoveUpdateAndDeleteKeepTheIndexCorrect() {
        let fm = FileManager.default
        Fixtures.makeBundle(at: root.appendingPathComponent("Alpha.app"), name: "Alpha", bundleID: "test.alpha")
        startCatalog()
        XCTAssertEqual(names(), ["Alpha"])
        let key = latest[0].key

        try! fm.moveItem(at: root.appendingPathComponent("Alpha.app"), to: root.appendingPathComponent("Beta.app"))
        waitUntil("rename") { $0.map(\.path) == [self.root.appendingPathComponent("Beta.app").path] }
        XCTAssertEqual(latest[0].key, key, "identity survives a rename")
        XCTAssertTrue(latest[0].names.contains("Beta"))

        try! fm.createDirectory(at: root.appendingPathComponent("Sub"), withIntermediateDirectories: true)
        try! fm.moveItem(at: root.appendingPathComponent("Beta.app"), to: root.appendingPathComponent("Sub/Beta.app"))
        waitUntil("move") { $0.map(\.path) == [self.root.appendingPathComponent("Sub/Beta.app").path] }
        XCTAssertEqual(latest[0].key, key)

        let updated = staging.appendingPathComponent("Beta.app")
        Fixtures.makeBundle(at: updated, name: "Beta", bundleID: "test.alpha", version: "2.0")
        _ = try! fm.replaceItemAt(root.appendingPathComponent("Sub/Beta.app"), withItemAt: updated)
        waitUntil("update") { $0.first?.version == "2.0" }
        XCTAssertEqual(latest.count, 1)

        try! fm.moveItem(at: root.appendingPathComponent("Sub"), to: root.appendingPathComponent("Renamed Folder"))
        waitUntil("folder rename") { $0.map(\.path) == [self.root.appendingPathComponent("Renamed Folder/Beta.app").path] }

        try! fm.removeItem(at: root.appendingPathComponent("Renamed Folder/Beta.app"))
        waitUntil("delete") { $0.isEmpty }
    }

    func testBundleStillBeingCopiedIsIndexedOnceComplete() {
        startCatalog()
        let bundle = root.appendingPathComponent("Slow.app")
        Fixtures.makeBundle(at: bundle, name: "Slow", bundleID: "test.slow", executable: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertTrue(latest.isEmpty, "no executable yet")

        Fixtures.writeExecutable(in: bundle, name: "Slow")
        waitUntil("complete") { $0.map(\.displayName) == ["Slow"] }
    }

    func testFinderCopyMarkerIsRetriedUntilCleared() {
        startCatalog()
        let bundle = root.appendingPathComponent("Copying.app")
        Fixtures.makeBundle(at: bundle, name: "Copying", bundleID: "test.copying")
        try! FileManager.default.setAttributes([.creationDate: AppMetadataReader.finderCopyInProgressDate], ofItemAtPath: bundle.path)
        XCTAssertEqual(AppMetadataReader.read(path: bundle.path), .incomplete("Finder copy in progress"))

        try! FileManager.default.setAttributes([.creationDate: Date()], ofItemAtPath: bundle.path)
        waitUntil("marker cleared") { $0.map(\.displayName) == ["Copying"] }
    }

    func testReconcilesChangesMadeWhileNotRunning() {
        Fixtures.makeBundle(at: root.appendingPathComponent("Kept.app"), name: "Kept", bundleID: "test.kept")
        Fixtures.makeBundle(at: root.appendingPathComponent("Gone.app"), name: "Gone", bundleID: "test.gone")
        startCatalog()
        XCTAssertEqual(names(), ["Kept", "Gone"])
        catalog.drain()
        RunLoop.main.run(until: Date().addingTimeInterval(0.7))
        catalog = nil

        try! FileManager.default.removeItem(at: root.appendingPathComponent("Gone.app"))
        Fixtures.makeBundle(at: root.appendingPathComponent("New.app"), name: "New", bundleID: "test.new")
        changes = []

        startCatalog()
        XCTAssertEqual(changes.first?.trigger, .loaded, "persisted index is published before the scan")
        XCTAssertEqual(Set(changes.first?.records.map(\.displayName) ?? []), ["Kept", "Gone"])
        XCTAssertEqual(names(), ["Kept", "New"])
    }

    func testLocalizedNamesFollowRegion() {
        let bundle = root.appendingPathComponent("Print Center.app")
        Fixtures.makeBundle(at: bundle, name: "Print Center", bundleID: "test.print")
        let table: [String: Any] = [
            "en": ["CFBundleName": "Print Center", "CFBundleDisplayName": "Print Center"],
            "en_AU": ["CFBundleName": "Print Centre", "CFBundleDisplayName": "Print Centre"],
            "de": ["CFBundleName": "Druckzentrum", "CFBundleDisplayName": "Druckzentrum"],
        ]
        let resources = bundle.appendingPathComponent("Contents/Resources")
        try! FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try! PropertyListSerialization.data(fromPropertyList: table, format: .binary, options: 0)
            .write(to: resources.appendingPathComponent("InfoPlist.loctable"))

        guard case .valid(let record) = AppMetadataReader.read(path: bundle.path, preferences: ["en-AU", "en"]) else {
            return XCTFail("expected a valid bundle")
        }
        XCTAssertEqual(record.displayName, "Print Centre")
        XCTAssertTrue(record.names.contains("Print Center"))
        XCTAssertFalse(record.names.contains("Druckzentrum"))
    }

    func testReadsSystemSettingsPanes() throws {
        let directory = AppCatalog.systemSettingsDirectory
        guard case .valid(let displays) = AppMetadataReader.read(path: "\(directory)/DisplaysExt.appex", preferences: ["en"]) else {
            return XCTFail("Displays pane should be readable")
        }
        XCTAssertEqual(displays.displayName, "Displays")
        XCTAssertEqual(displays.settingsURL, "x-apple.systempreferences:com.apple.Displays-Settings.extension")
        XCTAssertTrue(displays.key.hasPrefix("settings:"))

        guard case .ignored = AppMetadataReader.read(path: "\(directory)/AboutSettingsIntents.appex", preferences: ["en"]) else {
            return XCTFail("an intents extension is not a pane")
        }
    }

    /// Panes whose display name is also their executable name were being dropped as "internal".
    func testPanesNamedLikeTheirExecutableAreIndexed() {
        let directory = AppCatalog.systemSettingsDirectory
        let expected = ["Sound": "Sound", "Bluetooth": "Bluetooth", "Appearance": "Appearance", "Network": "Network",
                        "HeadphoneSettingsExtension": "Headphones"]
        for (file, name) in expected {
            guard case .valid(let pane) = AppMetadataReader.read(path: "\(directory)/\(file).appex", preferences: ["en"]) else {
                XCTFail("\(file) should be indexed"); continue
            }
            XCTAssertEqual(pane.displayName, name, file)
        }
    }

    // MARK: - Latency

    /// Install-to-searchable with a query already showing in the panel model, and with the
    /// query typed fresh right after install. Reports watcher and index time separately.
    func testInstallLatency() {
        let usage = UsageStore(storeURL: nil)
        let model = LauncherModel(engine: SearchEngine(usage: usage), emoji: nil)
        startCatalog()
        model.catalogDidChange(records: latest)

        var watcher = LatencyStats(), indexed = LatencyStats(), visible = LatencyStats(), fresh = LatencyStats()
        let runs = Int(ProcessInfo.processInfo.environment["LATCH_INSTALL_RUNS"] ?? "") ?? 40

        for i in 0..<runs {
            let name = "Fixture\(i)"
            let openPanel = i.isMultiple(of: 2)
            if openPanel { model.setQuery("fixture\(i)") }

            var installedAt: TimeInterval = 0
            let done = expectation(description: name)
            onChange = { change in
                guard change.added.contains(where: { $0.hasSuffix("/\(name).app") }) else { return }
                model.catalogDidChange(records: change.records)
                if !openPanel { model.setQuery("fixture\(i)") }
                let shownAt = ProcessInfo.processInfo.systemUptime
                guard case .app(let first)? = model.items.first, first.record.displayName == name else { return }
                if let received = change.eventReceivedAt { watcher.add((received - installedAt) * 1000) }
                indexed.add((change.indexedAt - installedAt) * 1000)
                if openPanel { visible.add((shownAt - installedAt) * 1000) } else { fresh.add((shownAt - installedAt) * 1000) }
                done.fulfill()
            }
            installedAt = Fixtures.install(name: name, bundleID: "test.fixture\(i)", into: root, staging: staging)
            wait(for: [done], timeout: 5)
            onChange = nil
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }

        print("LATENCY install->watcher callback: \(watcher)")
        print("LATENCY install->indexed:          \(indexed)")
        print("LATENCY install->visible (panel open, live query): \(visible)")
        print("LATENCY install->visible (query typed after install): \(fresh)")
        XCTAssertLessThan(visible.percentile(95), 100)
        XCTAssertLessThan(fresh.percentile(95), 100)
    }
}
