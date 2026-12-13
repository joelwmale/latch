import XCTest
@testable import LatchCore

final class EmojiTests: XCTestCase {
    var clock: TestClock!
    var usage: UsageStore!
    var index: EmojiIndex!

    override func setUpWithError() throws {
        clock = TestClock()
        usage = UsageStore(storeURL: nil, now: { [unowned self] in clock.now })
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["LATCH_EMOJI_JSON"])
        index = try EmojiIndex(contentsOf: URL(fileURLWithPath: path), usage: usage)
    }

    func emoji(_ query: String) -> [String] {
        index.search(query).map(\.entry.emoji)
    }

    func testFindsByNameAndKeyword() {
        XCTAssertEqual(emoji("hear no").first, "🙉")
        XCTAssertTrue(emoji("hear").contains("❤️"))
        XCTAssertTrue(emoji("heart").contains("❤️"))
        XCTAssertEqual(emoji("red heart").first, "❤️")
        XCTAssertEqual(emoji("thumbs up").first, "👍")
        XCTAssertTrue(emoji("party").contains("🥳"))
    }

    func testUsedEmojiRiseForPartialQueries() {
        XCTAssertNotEqual(emoji("hear").first, "❤️")
        for _ in 0..<3 {
            usage.record(.emojiInsert, key: "emoji:❤️")
            clock.advance(minutes: 5)
        }
        XCTAssertEqual(emoji("hear").first, "❤️")
        XCTAssertEqual(index.frequent(limit: 1).first?.entry.emoji, "❤️")
    }

    func testColonPrefixSwitchesTheModelToEmoji() {
        let model = LauncherModel(engine: SearchEngine(usage: usage), emoji: index)
        model.setQuery(":hear")
        XCTAssertTrue(model.isEmojiMode)
        guard case .emoji? = model.items.first else { return XCTFail("expected emoji results") }
        model.setQuery(":")
        XCTAssertEqual(model.items.count, LauncherModel.maxItems)
    }
}
