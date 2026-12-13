import Foundation

public enum LauncherItem: Equatable, Sendable {
    case answer(QuickAnswer)
    case app(AppResult)
    case command(CommandResult)
    case file(FileResult)
    case web(WebSearchResult)
    case emoji(EmojiResult)
    case action(ItemAction)

    public var id: String {
        switch self {
        case .answer: "answer"
        case .app(let result): "app:\(result.record.path)"
        case .command(let result): result.command.id
        case .file(let result): result.usageKey
        case .web(let result): "\(result.usageKey):\(result.terms)"
        case .emoji(let result): result.entry.usageKey
        case .action(let action): "action:\(action.kind.rawValue)"
        }
    }

    /// Key that usage and query memory are recorded under.
    public var usageKey: String? {
        switch self {
        case .answer, .action: nil
        case .app(let result): result.record.key
        case .command(let result): result.command.id
        case .file(let result): result.usageKey
        case .web(let result): result.usageKey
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
    /// The result whose actions are listed, while → is showing them.
    public private(set) var actionTarget: LauncherItem?
    /// An item that needs a second Return before it runs.
    public private(set) var armedItemID: String?
    public var onUpdate: ((UpdateReason) -> Void)?

    public let engine: SearchEngine
    public let emoji: EmojiIndex?
    public let answers: QuickAnswers?
    public let commands: CommandIndex?
    public let webSearches: WebSearchStore?
    public let files: FileSearching?

    private var fileResults: [FileResult] = []
    private var fileHits: [FileHit] = []
    private var resultsBeforeActions: (items: [LauncherItem], selected: Int)?

    public init(engine: SearchEngine, emoji: EmojiIndex?, answers: QuickAnswers? = nil, commands: CommandIndex? = nil,
                webSearches: WebSearchStore? = nil, files: FileSearching? = nil) {
        self.engine = engine
        self.emoji = emoji
        self.answers = answers
        self.commands = commands
        self.webSearches = webSearches
        self.files = files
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
        guard !isEmojiMode, actionTarget == nil else { return }
        refresh(preservingSelection: true)
        onUpdate?(.catalog)
    }

    public var isEmojiMode: Bool { emoji != nil && query.hasPrefix(Self.emojiPrefix) }
    public var isShowingActions: Bool { actionTarget != nil }

    public var selectedItem: LauncherItem? {
        items.indices.contains(selectedIndex) ? items[selectedIndex] : nil
    }

    public func setQuery(_ text: String) {
        query = text
        armedItemID = nil
        actionTarget = nil
        resultsBeforeActions = nil
        updateFileSearch()
        refresh(preservingSelection: false)
        onUpdate?(.query)
    }

    /// New index contents: re-run the current query in place, keeping the selected item.
    public func catalogDidChange(records: [AppRecord]) {
        engine.update(records: records)
        guard !isEmojiMode, actionTarget == nil else { return }
        refresh(preservingSelection: true)
        onUpdate?(.catalog)
    }

    public func aliasesDidChange(_ aliases: [Alias]) {
        engine.update(aliases: aliases)
        guard actionTarget == nil else { return }
        refresh(preservingSelection: true)
        onUpdate?(.catalog)
    }

    /// Usage changed (e.g. after a reset); re-rank without moving the selection.
    public func usageDidChange() {
        guard actionTarget == nil else { return }
        refresh(preservingSelection: true)
        onUpdate?(.catalog)
    }

    public func moveSelection(by delta: Int) {
        guard !items.isEmpty else { return }
        selectedIndex = max(0, min(items.count - 1, selectedIndex + delta))
        armedItemID = nil
        onUpdate?(.selection)
    }

    public func select(index: Int) {
        guard items.indices.contains(index) else { return }
        selectedIndex = index
        armedItemID = nil
        onUpdate?(.selection)
    }

    // MARK: - Confirmation

    /// Runs `item` through `run`, except that a destructive command first needs a second
    /// activation: the first one only arms it. Returns whether `run` was called.
    @discardableResult
    public func perform(_ item: LauncherItem, run: (LauncherItem) -> Void) -> Bool {
        if Self.needsConfirmation(item), armedItemID != item.id {
            armedItemID = item.id
            onUpdate?(.selection)
            return false
        }
        armedItemID = nil
        run(item)
        return true
    }

    static func needsConfirmation(_ item: LauncherItem) -> Bool {
        switch item {
        case .command(let result): result.command.needsConfirmation
        case .action(let action): action.kind == .forceQuit
        default: false
        }
    }

    // MARK: - Actions

    /// Lists `actions` for the selected item in place of the results. False if there are none.
    @discardableResult
    public func showActions(_ actions: [ItemAction]) -> Bool {
        guard let target = selectedItem, actionTarget == nil, !actions.isEmpty else { return false }
        resultsBeforeActions = (items, selectedIndex)
        actionTarget = target
        armedItemID = nil
        items = actions.map(LauncherItem.action)
        selectedIndex = 0
        onUpdate?(.query)
        return true
    }

    /// Back to the results, with the same item selected.
    public func hideActions() {
        guard actionTarget != nil else { return }
        actionTarget = nil
        if let saved = resultsBeforeActions {
            items = saved.items
            selectedIndex = saved.selected
        }
        resultsBeforeActions = nil
        refresh(preservingSelection: true)
        onUpdate?(.query)
    }

    // MARK: - Files

    private var fileSearchApplies: Bool {
        files != nil && !isEmojiMode && webSearches?.keywordSearch(for: query) == nil
            && query.trimmingCharacters(in: .whitespaces).count >= FileRanking.minimumQueryLength
    }

    private func updateFileSearch() {
        guard fileSearchApplies, let files else {
            files?.cancel()
            fileHits = []
            fileResults = []
            return
        }
        // Keep earlier hits that still match while the new query runs, so rows do not flicker.
        fileResults = rankFiles(fileHits)
        let asked = query
        files.search(query) { [weak self] hits in
            guard let self, self.query == asked, self.actionTarget == nil else { return }
            self.fileHits = hits
            self.fileResults = self.rankFiles(hits)
            self.refresh(preservingSelection: true)
            self.onUpdate?(.catalog)
        }
    }

    private func rankFiles(_ hits: [FileHit]) -> [FileResult] {
        FileRanking.rank(hits, query: query, usage: engine.usage, memory: engine.memory)
    }

    /// Feeds file hits directly, for tests and benchmarks without Spotlight.
    public func receiveFileHits(_ hits: [FileHit]) {
        fileHits = hits
        fileResults = rankFiles(hits)
        refresh(preservingSelection: true)
        onUpdate?(.catalog)
    }

    // MARK: - Composition

    private func refresh(preservingSelection: Bool) {
        guard actionTarget == nil else { return }
        let previous = preservingSelection ? selectedItem?.id : nil
        if isEmojiMode, let emoji {
            items = emoji.search(searchText, limit: Self.maxItems).map(LauncherItem.emoji)
        } else {
            items = compose()
        }
        if let previous, let index = items.firstIndex(where: { $0.id == previous }) {
            selectedIndex = index
        } else {
            selectedIndex = 0
        }
    }

    /// Keyword search, then an answer, then apps and commands by score, then files, which
    /// arrive late and so never sit above what Return would open. Fallback searches only
    /// when there is nothing else.
    private func compose() -> [LauncherItem] {
        var head: [LauncherItem] = []
        let keyword = webSearches?.keywordSearch(for: query)
        if let keyword { head.append(.web(keyword)) }
        if keyword == nil, let answer = answers?.answer(for: query) { head.append(.answer(answer)) }

        let fileSlots = fileSearchApplies ? FileRanking.maxResults : 0
        let primaryLimit = Self.maxItems - head.count - fileSlots
        var primary = engine.search(query, limit: primaryLimit).map { (score: $0.score, item: LauncherItem.app($0)) }
        if !query.isEmpty, let commands {
            primary += commands.search(query).map { (score: $0.score, item: LauncherItem.command($0)) }
        }
        // Stable: on equal scores apps stay ahead of commands.
        let ranked = primary.enumerated()
            .sorted { $0.element.score != $1.element.score ? $0.element.score > $1.element.score : $0.offset < $1.offset }
            .prefix(primaryLimit)
            .map(\.element.item)

        var items = head + ranked
        if fileSlots > 0 { items += fileResults.prefix(fileSlots).map(LauncherItem.file) }
        if keyword == nil, items.isEmpty, let webSearches {
            items += webSearches.fallbacks(for: query).map(LauncherItem.web)
        }
        return Array(items.prefix(Self.maxItems))
    }
}
