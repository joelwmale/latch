import AppKit
import LatchCore

final class ResultRowView: NSView {
    static let height: CGFloat = 52
    static let titleFont = NSFont.systemFont(ofSize: 17)
    static let answerFont = NSFont.monospacedDigitSystemFont(ofSize: 20, weight: .semibold)
    static let expressionFont = NSFont.monospacedDigitSystemFont(ofSize: 20, weight: .regular)

    var onClick: (() -> Void)?

    private let iconView = NSImageView()
    private let glyphLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let accessoryLabel = NSTextField(labelWithString: "")
    private let selection = CALayer()
    private var representedPath: String?
    private var hasSubtitle = true

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(selection)
        selection.cornerRadius = 8

        iconView.imageScaling = .scaleProportionallyUpOrDown
        glyphLabel.font = .systemFont(ofSize: 28)
        glyphLabel.alignment = .center
        titleLabel.font = Self.titleFont
        titleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.font = .systemFont(ofSize: 11.5)
        subtitleLabel.lineBreakMode = .byTruncatingMiddle
        accessoryLabel.font = .systemFont(ofSize: 13, weight: .medium)
        accessoryLabel.alignment = .right
        for view in [iconView, glyphLabel, titleLabel, subtitleLabel, accessoryLabel] {
            addSubview(view)
        }
        setAccessibilityRole(.row)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        selection.frame = bounds
        let iconSize = IconProvider.pointSize
        let iconX: CGFloat = 10
        let iconFrame = NSRect(x: iconX, y: (bounds.height - iconSize) / 2, width: iconSize, height: iconSize)
        CATransaction.commit()

        iconView.frame = iconFrame
        glyphLabel.frame = iconFrame.insetBy(dx: -4, dy: -2)

        let accessoryWidth: CGFloat = 40
        accessoryLabel.frame = NSRect(x: bounds.width - 14 - accessoryWidth, y: (bounds.height - 18) / 2,
                                      width: accessoryWidth, height: 18)
        let textX = iconFrame.maxX + 12
        let textWidth = accessoryLabel.frame.minX - 8 - textX
        if hasSubtitle {
            let titleHeight = ceil(titleLabel.intrinsicContentSize.height)
            let subtitleHeight = ceil(subtitleLabel.intrinsicContentSize.height)
            let gap: CGFloat = 1
            let bottom = floor((bounds.height - titleHeight - subtitleHeight - gap) / 2)
            subtitleLabel.frame = NSRect(x: textX, y: bottom, width: textWidth, height: subtitleHeight)
            titleLabel.frame = NSRect(x: textX, y: bottom + subtitleHeight + gap, width: textWidth, height: titleHeight)
        } else {
            let titleHeight = ceil(titleLabel.intrinsicContentSize.height)
            titleLabel.frame = NSRect(x: textX, y: floor((bounds.height - titleHeight) / 2), width: textWidth, height: titleHeight)
        }
    }

    func configure(_ item: LauncherItem, index: Int, selected: Bool, armed: Bool, theme: Theme, icons: IconProvider,
                   modifier: WorkflowModifier? = nil) {
        titleLabel.font = Self.titleFont
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.textColor = theme.primaryText
        iconView.contentTintColor = nil
        glyphLabel.isHidden = true
        iconView.isHidden = false
        representedPath = nil
        var subtitle: String?

        switch item {
        case .app(let result):
            let record = result.record
            titleLabel.stringValue = record.displayName
            subtitle = record.isSettingsPane ? "System Settings" : (record.path as NSString).abbreviatingWithTildeInPath
            representedPath = record.path
            if let cached = icons.cachedIcon(for: record) {
                iconView.image = cached
            } else {
                iconView.image = nil
                icons.icon(for: record) { [weak self] image in
                    guard self?.representedPath == record.path else { return }
                    self?.iconView.image = image
                }
            }
        case .file(let result):
            titleLabel.stringValue = result.hit.name
            subtitle = ((result.hit.path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
            showPathIcon(result.hit.path, icons: icons)
        case .command(let result):
            let command = result.command
            titleLabel.stringValue = armed ? "\(command.name)?" : command.name
            if armed {
                subtitle = "Press ↩ again to confirm"
            } else if let output = command.output {
                subtitle = output.isCurrent ? "Current sound output" : "Sound output"
            }
            if let path = command.target?.path {
                showPathIcon(path, icons: icons)
            } else {
                showSymbol(command.symbol, tint: armed ? Aura.orange : theme.accent)
            }
        case .web(let result):
            titleLabel.stringValue = result.title
            subtitle = result.url.host
            showSymbol("magnifyingglass.circle.fill", tint: Aura.blue)
        case .action(let action):
            titleLabel.stringValue = armed ? "\(action.title)?" : action.title
            if armed {
                subtitle = "Press ↩ again to confirm"
            }
            showSymbol(action.symbol, tint: armed ? Aura.orange : theme.accent, size: 22)
        case .answer(let answer):
            titleLabel.font = Self.answerFont
            // Cut long expressions from the left so the answer always shows.
            titleLabel.lineBreakMode = .byTruncatingHead
            subtitle = answer.detail
            let symbol = switch answer.kind {
            case .math: "equal.circle.fill"
            case .currency: "dollarsign.arrow.trianglehead.counterclockwise.rotate.90"
            case .ratesUnavailable: "wifi.exclamationmark"
            case .units: "ruler"
            case .time: "clock"
            }
            showSymbol(symbol, tint: answer.kind == .ratesUnavailable ? Aura.orange : Aura.green)
            let muted = selected ? theme.selectedSecondaryText : theme.secondaryText
            let text = NSMutableAttributedString()
            if let expression = answer.expression {
                text.append(NSAttributedString(string: expression + " = ",
                                               attributes: [.font: Self.expressionFont, .foregroundColor: muted]))
            }
            text.append(NSAttributedString(string: answer.title,
                                           attributes: [.font: Self.answerFont, .foregroundColor: theme.primaryText]))
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingHead
            text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
            titleLabel.attributedStringValue = text
        case .workflow(let result):
            titleLabel.stringValue = result.title
            switch result.kind {
            case .filterItem(let item):
                subtitle = item.subtitle(holding: modifier)
            case .keyword(let argument) where !argument.isEmpty && result.subtitle == nil:
                subtitle = argument
            default:
                subtitle = result.subtitle
            }
            switch result.kind {
            case .failed:
                showSymbol("exclamationmark.triangle.fill", tint: Aura.orange)
            case .loading:
                showSymbol("ellipsis.circle", tint: theme.secondaryText)
            default:
                if let url = result.iconURL, let image = Self.workflowIcon(url) {
                    iconView.image = image
                } else {
                    showSymbol("point.3.connected.trianglepath.dotted", tint: theme.accent)
                }
            }
        case .emoji(let result):
            let name = result.entry.name
            titleLabel.stringValue = name.prefix(1).uppercased() + name.dropFirst()
            iconView.isHidden = true
            glyphLabel.isHidden = false
            glyphLabel.stringValue = result.entry.emoji
        }

        hasSubtitle = subtitle != nil
        subtitleLabel.stringValue = subtitle ?? ""
        subtitleLabel.isHidden = !hasSubtitle
        setAccessibilityLabel(accessibilityText(for: item, armed: armed))

        let held: String = switch (item, modifier) {
        case (.workflow, .cmd?): "⌘"
        case (.workflow, .alt?): "⌥"
        case (.workflow, .ctrl?): "⌃"
        case (.workflow, .shift?): "⇧"
        default: ""
        }
        accessoryLabel.stringValue = selected ? held + "↩" : (index < 9 ? "⌘\(index + 1)" : "")
        subtitleLabel.textColor = armed ? Aura.orange : (selected ? theme.selectedSecondaryText : theme.secondaryText)
        accessoryLabel.textColor = selected ? theme.selectedAccessoryText : theme.accessoryText

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        selection.backgroundColor = selected ? theme.selectionFill.cgColor : nil
        selection.borderColor = theme.selectionBorder?.cgColor
        selection.borderWidth = selected && theme.selectionBorder != nil ? 1 : 0
        CATransaction.commit()
        setAccessibilitySelected(selected)
        needsLayout = true
    }

    private static var workflowIcons: [URL: NSImage] = [:]

    private static func workflowIcon(_ url: URL) -> NSImage? {
        if let cached = workflowIcons[url] { return cached }
        guard let image = NSImage(contentsOf: url) else { return nil }
        if workflowIcons.count > 200 { workflowIcons.removeAll() }
        workflowIcons[url] = image
        return image
    }

    private func showPathIcon(_ path: String, icons: IconProvider) {
        representedPath = path
        if let cached = icons.cachedIcon(forPath: path) {
            iconView.image = cached
            return
        }
        iconView.image = nil
        icons.icon(forPath: path) { [weak self] image in
            guard self?.representedPath == path else { return }
            self?.iconView.image = image
        }
    }

    private func showSymbol(_ name: String, tint: NSColor, size: CGFloat = 26) {
        iconView.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular))
            ?? NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
        iconView.contentTintColor = tint
    }

    private func accessibilityText(for item: LauncherItem, armed: Bool) -> String {
        switch item {
        case .answer(let answer): [answer.expression, answer.title].compactMap { $0 }.joined(separator: " equals ")
        case .emoji(let result): "\(result.entry.emoji) \(result.entry.name)"
        case .command(let result): armed ? "\(result.command.name), press Return again to confirm" : result.command.name
        default: titleLabel.stringValue
        }
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }
}
