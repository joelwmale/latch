import Foundation

public enum LauncherItem: Equatable, Sendable {
    case app(AppResult)
    case emoji(EmojiResult)

    public var id: String {
        switch self {
        case .app(let result): "app:\(result.record.path)"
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

    public init(engine: SearchEngine, emoji: EmojiIndex?) {
        self.engine = engine
        self.emoji = emoji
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
            items = emoji.search(String(query.dropFirst(Self.emojiPrefix.count)), limit: Self.maxItems).map(LauncherItem.emoji)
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
