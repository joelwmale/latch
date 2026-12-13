import XCTest
@testable import LatchCore

/// Keystroke-to-results cost of ranking, on this machine's real apps plus synthetic padding.
/// Unoptimized Debug code is 10-20x slower here, so the targets only apply to Release:
/// xcodebuild ... -configuration Release ENABLE_TESTABILITY=YES test
final class SearchLatencyTests: XCTestCase {
    override func setUpWithError() throws {
        #if DEBUG
        throw XCTSkip("Latency targets apply to optimized builds; run with -configuration Release")
        #endif
    }

    func testQueryLatencyOnWarmIndex() {
        let usage = UsageStore(storeURL: nil)
        let engine = SearchEngine(usage: usage)
        let installed = AppScanner.bundlePaths(in: ScanRoot.standard).compactMap { path -> AppRecord? in
            if case .valid(let record) = AppMetadataReader.read(path: path) { return record }
            return nil
        }
        let padding = (0..<1500).map { i in
            Fixtures.record("Synthetic \(["Alpha", "Bravo", "Print", "Studio", "Monitor"][i % 5]) Tool \(i)")
        }
        engine.update(records: installed + padding)
        for record in installed.prefix(40) { usage.record(.launcherLaunch, key: record.key) }

        let typed = ["pritunl", "print centre", "visual studio", "terminal", "actmon", "xcode", "safari", "zz"]
        var stats = LatencyStats()
        for _ in 0..<5 {
            for word in typed {
                for end in 1...word.count {
                    let start = DispatchTime.now().uptimeNanoseconds
                    _ = engine.search(String(word.prefix(end)))
                    stats.add(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
                }
            }
        }
        print("LATENCY search (\(installed.count) installed + \(padding.count) synthetic apps): \(stats)")
        XCTAssertLessThan(stats.percentile(95), 20)
    }

    func testEmojiQueryLatency() throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["LATCH_EMOJI_JSON"])
        let emoji = try EmojiIndex(contentsOf: URL(fileURLWithPath: path), usage: UsageStore(storeURL: nil))
        var stats = LatencyStats()
        for _ in 0..<5 {
            for word in ["heart", "thumbs up", "fire", "smile", "rocket", "party"] {
                for end in 1...word.count {
                    let start = DispatchTime.now().uptimeNanoseconds
                    _ = emoji.search(String(word.prefix(end)))
                    stats.add(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
                }
            }
        }
        print("LATENCY emoji search (\(emoji.count) emoji): \(stats)")
        XCTAssertLessThan(stats.percentile(95), 20)
    }
}
