import Foundation

/// What → offers for the selected result.
public struct ItemAction: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case open, reveal, copyPath, copy, paste, largeType, quit, forceQuit, copyURL
    }

    public let kind: Kind
    public let title: String
    public let symbol: String

    public init(_ kind: Kind, _ title: String, _ symbol: String) {
        self.kind = kind
        self.title = title
        self.symbol = symbol
    }

    /// `isRunning` says whether an app result is running, for Quit and Force Quit.
    public static func actions(for item: LauncherItem, isRunning: Bool) -> [ItemAction] {
        switch item {
        case .app(let result) where result.record.isSettingsPane:
            return []
        case .app:
            var actions = [ItemAction(.open, "Open", "arrow.up.forward.app"),
                           ItemAction(.reveal, "Reveal in Finder", "folder"),
                           ItemAction(.copyPath, "Copy Path", "doc.on.doc")]
            if isRunning {
                actions += [ItemAction(.quit, "Quit", "xmark.circle"),
                            ItemAction(.forceQuit, "Force Quit", "xmark.octagon")]
            }
            return actions
        case .file:
            return [ItemAction(.open, "Open", "arrow.up.forward.square"),
                    ItemAction(.reveal, "Reveal in Finder", "folder"),
                    ItemAction(.copyPath, "Copy Path", "doc.on.doc")]
        case .answer(let answer):
            guard answer.copyText != nil else { return [] }
            return [ItemAction(.copy, "Copy", "doc.on.doc"),
                    ItemAction(.largeType, "Large Type", "textformat.size")]
        case .emoji:
            return [ItemAction(.paste, "Paste", "doc.on.clipboard"),
                    ItemAction(.copy, "Copy", "doc.on.doc"),
                    ItemAction(.largeType, "Large Type", "textformat.size")]
        case .web:
            return [ItemAction(.open, "Open in Browser", "safari"),
                    ItemAction(.copyURL, "Copy URL", "link")]
        case .command, .action, .workflow:
            return []
        }
    }
}
