import Foundation

public enum LauncherItem: Equatable, Sendable {
    case answer(QuickAnswer)
    case app(AppResult)
    case emoji(EmojiResult)

    public var id: String {
        switch self {
        case .answer: "answer"
        case .app(let result): "app:\(result.record.path)"
        case .emoji(let result): result.entry.usageKey
        }
    }

    /// Key that usage and query memory are recorded under.
    public var usageKey: String? {
        switch self {
        case .answer: nil
        case .app(let result): result.record.key
        case .emoji(let result): result.entry.usageKey
        }
    }
}

/// What the panel shows: the query, ranked items and the selection. UI-independent so the
/// ranking and live-update behaviour can be tested without a window. Main-thread only.
public final class LauncherModel {
    public static let emojiPrefix = ":"
    public static let maxItems = 9

    public enum UpdateReason: Sendable {
        case query, selection, catalog
    }

    public private(set) var query = ""
    public private(set) var items: [LauncherItem] = []
    public private(set) var selectedIndex = 0
    public var onUpdate: ((UpdateReason) -> Void)?

    public let engine: SearchEngine
    public let emoji: EmojiIndex?
    public let answers: QuickAnswers?

    public init(engine: SearchEngine, emoji: EmojiIndex?, answers: QuickAnswers? = nil) {
        self.engine = engine
        self.emoji = emoji
        self.answers = answers
    }

    /// The query without the emoji prefix.
    var searchText: String { isEmojiMode ? String(query.dropFirst(Self.emojiPrefix.count)) : query }

    /// Teaches query memory that this item was wanted for the current query.
    public func recordChoice(_ item: LauncherItem) {
        guard let key = item.usageKey else { return }
        engine.memory?.recordSelection(query: searchText, key: key)
    }

    /// Exchange rates arrived: a conversion on screen can now show its result.
    public func ratesDidChange() {
        guard !isEmojiMode else { return }
        refresh(preservingSelection: true)
        onUpdate?(.catalog)
    }

    public var isEmojiMode: Bool { emoji != nil && query.hasPrefix(Self.emojiPrefix) }

    public var selectedItem: LauncherItem? {
        items.indices.contains(selectedIndex) ? items[selectedIndex] : nil
    }

    public func setQuery(_ text: String) {
        query = text
        refresh(preservingSelection: false)
        onUpdate?(.query)
    }

    /// New index contents: re-run the current query in place, keeping the selected item.
    public func catalogDidChange(records: [AppRecord]) {
        engine.update(records: records)
        guard !isEmojiMode else { return }
        refresh(preservingSelection: true)
        onUpdate?(.catalog)
    }

    public func aliasesDidChange(_ aliases: [Alias]) {
        engine.update(aliases: aliases)
        refresh(preservingSelection: true)
        onUpdate?(.catalog)
    }

    /// Usage changed (e.g. after a reset); re-rank without moving the selection.
    public func usageDidChange() {
        refresh(preservingSelection: true)
        onUpdate?(.catalog)
    }

    public func moveSelection(by delta: Int) {
        guard !items.isEmpty else { return }
        selectedIndex = max(0, min(items.count - 1, selectedIndex + delta))
        onUpdate?(.selection)
    }

    public func select(index: Int) {
        guard items.indices.contains(index) else { return }
        selectedIndex = index
        onUpdate?(.selection)
    }

    private func refresh(preservingSelection: Bool) {
        let previous = preservingSelection ? selectedItem?.id : nil
        if isEmojiMode, let emoji {
            items = emoji.search(searchText, limit: Self.maxItems).map(LauncherItem.emoji)
        } else if let answer = answers?.answer(for: query) {
            items = [.answer(answer)] + engine.search(query, limit: Self.maxItems - 1).map(LauncherItem.app)
        } else {
            items = engine.search(query, limit: Self.maxItems).map(LauncherItem.app)
        }
        if let previous, let index = items.firstIndex(where: { $0.id == previous }) {
            selectedIndex = index
        } else {
            selectedIndex = 0
        }
    }
}
