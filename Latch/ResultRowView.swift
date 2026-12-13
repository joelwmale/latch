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
        CATransaction.commit()

        let iconSize = IconProvider.pointSize
        let iconX: CGFloat = 10
        let iconFrame = NSRect(x: iconX, y: (bounds.height - iconSize) / 2, width: iconSize, height: iconSize)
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

    func configure(_ item: LauncherItem, index: Int, selected: Bool, theme: Theme, icons: IconProvider) {
        switch item {
        case .app(let result):
            let record = result.record
            titleLabel.stringValue = record.displayName
            titleLabel.font = Self.titleFont
            titleLabel.lineBreakMode = .byTruncatingTail
            subtitleLabel.stringValue = record.isSettingsPane ? "System Settings" : (record.path as NSString).abbreviatingWithTildeInPath
            hasSubtitle = true
            glyphLabel.isHidden = true
            iconView.isHidden = false
            iconView.contentTintColor = nil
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
            setAccessibilityLabel(record.displayName)
        case .answer(let answer):
            representedPath = nil
            titleLabel.font = Self.answerFont
            // Cut long expressions from the left so the answer always shows.
            titleLabel.lineBreakMode = .byTruncatingHead
            subtitleLabel.stringValue = answer.detail ?? ""
            hasSubtitle = answer.detail != nil
            glyphLabel.isHidden = true
            iconView.isHidden = false
            let symbol = switch answer.kind {
            case .math: "equal.circle.fill"
            case .currency: "dollarsign.arrow.trianglehead.counterclockwise.rotate.90"
            case .ratesUnavailable: "wifi.exclamationmark"
            }
            iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 26, weight: .regular))
                ?? NSImage(systemSymbolName: "equal.circle.fill", accessibilityDescription: nil)
            iconView.contentTintColor = answer.kind == .ratesUnavailable ? Aura.orange : Aura.green
        case .emoji(let result):
            representedPath = nil
            titleLabel.font = Self.titleFont
            titleLabel.lineBreakMode = .byTruncatingTail
            let name = result.entry.name
            titleLabel.stringValue = name.prefix(1).uppercased() + name.dropFirst()
            subtitleLabel.stringValue = ""
            hasSubtitle = false
            iconView.isHidden = true
            glyphLabel.isHidden = false
            glyphLabel.stringValue = result.entry.emoji
            setAccessibilityLabel("\(result.entry.emoji) \(name)")
        }
        subtitleLabel.isHidden = !hasSubtitle

        accessoryLabel.stringValue = selected ? "↩" : (index < 9 ? "⌘\(index + 1)" : "")
        titleLabel.textColor = theme.primaryText
        if case .answer(let answer) = item {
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
            setAccessibilityLabel([answer.expression, answer.title].compactMap { $0 }.joined(separator: " equals "))
        }
        subtitleLabel.textColor = selected ? theme.selectedSecondaryText : theme.secondaryText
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

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }
}
