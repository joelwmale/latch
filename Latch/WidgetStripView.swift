import AppKit
import LatchCore

/// Up to three tiles under the search field, shown while the query is empty. They show
/// cached values only; refreshing happens in the background. A click opens the tile's link.
final class WidgetStripView: NSView {
    static let baseHeight: CGFloat = 76
    static let lineHeight: CGFloat = 17
    static let gap: CGFloat = 8

    /// A tile listing items takes a full-width row of its own, value on the left and items
    /// on the right; the other tiles share one row beneath.
    private(set) var preferredHeight = baseHeight

    var onOpen: ((URL) -> Void)?
    private var tiles: [WidgetTileView] = []

    func update(configs: [WidgetConfig], snapshots: [UUID: WidgetSnapshot], theme: Theme) {
        while tiles.count < configs.count {
            let tile = WidgetTileView()
            tile.onClick = { [weak self, weak tile] in
                // Links can come from a remote JSON response, so only web pages open.
                guard let link = tile?.link, let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased()) else { return }
                self?.onOpen?(url)
            }
            addSubview(tile)
            tiles.append(tile)
        }
        for (index, tile) in tiles.enumerated() {
            tile.isHidden = index >= configs.count
            guard !tile.isHidden else { continue }
            tile.configure(configs[index], snapshot: snapshots[configs[index].id], theme: theme)
        }
        preferredHeight = rows().reduce(0) { $0 + $1.height } + Self.gap * CGFloat(max(0, rows().count - 1))
        needsLayout = true
    }

    override func layout() {
        super.layout()
        var top = bounds.height
        for row in rows() {
            let width = (bounds.width - Self.gap * CGFloat(row.tiles.count - 1)) / CGFloat(row.tiles.count)
            for (index, tile) in row.tiles.enumerated() {
                tile.frame = NSRect(x: (CGFloat(index) * (width + Self.gap)).rounded(), y: top - row.height,
                                    width: width.rounded(), height: row.height)
            }
            top -= row.height + Self.gap
        }
    }

    private func rows() -> [(tiles: [WidgetTileView], height: CGFloat)] {
        let visible = tiles.filter { !$0.isHidden }
        let wide = visible.filter(\.hasLines).map { ([$0], $0.wideHeight) }
        let rest = visible.filter { !$0.hasLines }
        return wide + (rest.isEmpty ? [] : [(rest, Self.baseHeight)])
    }
}

final class WidgetTileView: NSView {
    var onClick: (() -> Void)?
    private(set) var link: String?

    private let nameLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let symbolView = NSImageView()
    private let statusDot = CALayer()
    private let badgeLabel = NSTextField(labelWithString: "")
    private var lineViews: [LineView] = []
    var hasLines: Bool { lineViews.contains { !$0.isHidden } }
    var wideHeight: CGFloat {
        let count = CGFloat(lineViews.filter { !$0.isHidden }.count)
        return max(WidgetStripView.baseHeight, count * WidgetStripView.lineHeight + 24)
    }
    private let divider = CALayer()
    private static let wideColumn: CGFloat = 150


    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        statusDot.cornerRadius = 3.5
        layer?.addSublayer(statusDot)
        layer?.addSublayer(divider)
        nameLabel.font = .systemFont(ofSize: 11, weight: .medium)
        valueLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        detailLabel.font = .systemFont(ofSize: 11)
        badgeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        badgeLabel.alignment = .right
        for label in [nameLabel, valueLabel, detailLabel, badgeLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            addSubview(label)
        }
        addSubview(symbolView)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ config: WidgetConfig, snapshot: WidgetSnapshot?, theme: Theme) {
        layer?.backgroundColor = theme.fieldFill.cgColor
        nameLabel.textColor = theme.secondaryText
        valueLabel.textColor = theme.primaryText
        detailLabel.textColor = theme.secondaryText

        nameLabel.stringValue = config.name
        let value = snapshot?.value ?? ""
        valueLabel.stringValue = value.isEmpty ? "-" : value
        // Short readings (a temperature, "13/14 up") read large; sentences such as a PR title fit smaller.
        valueLabel.font = value.count > 10 ? .systemFont(ofSize: 14, weight: .semibold) : .systemFont(ofSize: 20, weight: .semibold)
        // An error shows in place of the detail only when there is nothing current to show.
        if let error = snapshot?.error, value.isEmpty {
            detailLabel.stringValue = error
            detailLabel.textColor = Aura.orange
        } else {
            detailLabel.stringValue = snapshot?.detail ?? "Loading"
        }
        symbolView.image = snapshot?.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        let size = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        symbolView.symbolConfiguration = config.kind == .weather ? size.applying(.preferringMulticolor()) : size
        symbolView.contentTintColor = config.kind == .weather ? nil : theme.accent
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch snapshot?.status ?? .none {
        case .ok: statusDot.backgroundColor = Aura.green.cgColor
        case .warn: statusDot.backgroundColor = Aura.orange.cgColor
        case .bad: statusDot.backgroundColor = Aura.red.cgColor
        case .none: statusDot.backgroundColor = nil
        }
        CATransaction.commit()
        badgeLabel.stringValue = snapshot?.badge ?? ""
        badgeLabel.textColor = theme.secondaryText
        divider.backgroundColor = theme.primaryText.withAlphaComponent(0.07).cgColor

        var lines = snapshot?.lines.map { ($0.title, $0.detail, $0.status) } ?? []
        if let more = snapshot?.moreLines, more > 0, !lines.isEmpty { lines.append(("", "\(more) more", .none)) }
        while lineViews.count < lines.count {
            let view = LineView()
            addSubview(view)
            lineViews.append(view)
        }
        for (index, view) in lineViews.enumerated() {
            view.isHidden = index >= lines.count
            if !view.isHidden { view.configure(lines[index], theme: theme) }
        }
        detailLabel.isHidden = !lines.isEmpty

        link = snapshot?.openURL
        let spoken = lines.isEmpty ? [detailLabel.stringValue] : lines.map { [$0.0, $0.1].filter { !$0.isEmpty }.joined(separator: " ") }
        setAccessibilityLabel(([config.name, badgeLabel.stringValue, valueLabel.stringValue] + spoken).filter { !$0.isEmpty }.joined(separator: ", "))
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let inset: CGFloat = 12
        let width = bounds.width - inset * 2
        if hasLines { return layoutWide() }
        divider.isHidden = true
        badgeLabel.alignment = .right
        let symbolSize: CGFloat = symbolView.image == nil ? 0 : 24
        let top = bounds.height
        let dotSpace: CGFloat = statusDot.backgroundColor == nil ? 0 : 13
        let badgeText = (badgeLabel.stringValue as NSString).size(withAttributes: [.font: badgeLabel.font as Any]).width
        let badgeWidth = badgeLabel.stringValue.isEmpty ? 0 : ceil(badgeText) + 4
        badgeLabel.frame = NSRect(x: bounds.width - inset - dotSpace - badgeWidth, y: top - 10 - 14, width: badgeWidth, height: 14)
        nameLabel.frame = NSRect(x: inset, y: top - 10 - 14, width: width - dotSpace - badgeWidth - 8, height: 14)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        statusDot.frame = NSRect(x: bounds.width - inset - 7, y: top - 10 - 10.5, width: 7, height: 7)
        CATransaction.commit()
        valueLabel.frame = NSRect(x: inset, y: top - 52, width: width - symbolSize - 4, height: 26)
        symbolView.frame = NSRect(x: bounds.width - inset - symbolSize, y: top - 51, width: symbolSize, height: symbolSize)
        detailLabel.frame = NSRect(x: inset, y: top - 67, width: width, height: 14)
        for (index, view) in lineViews.enumerated() where !view.isHidden {
            view.frame = NSRect(x: inset, y: top - 67 - CGFloat(index) * WidgetStripView.lineHeight, width: width, height: 14)
        }
    }

    /// Name, value and badge in a left column; the listed items centred on the right.
    private func layoutWide() {
        let inset: CGFloat = 12
        let top = bounds.height
        let column = Self.wideColumn
        let textWidth = (nameLabel.stringValue as NSString).size(withAttributes: [.font: nameLabel.font as Any]).width
        let nameWidth = min(ceil(textWidth) + 4, column - inset - 14)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let middle = top / 2
        nameLabel.frame = NSRect(x: inset, y: middle + 14, width: nameWidth, height: 14)
        statusDot.frame = NSRect(x: inset + nameWidth + 5, y: middle + 17.5, width: 7, height: 7)
        valueLabel.frame = NSRect(x: inset, y: middle - 13, width: column - inset - 8, height: 26)
        badgeLabel.alignment = .left
        badgeLabel.frame = NSRect(x: inset, y: middle - 29, width: column - inset - 8, height: 14)
        divider.isHidden = false
        divider.frame = NSRect(x: column, y: 12, width: 1, height: top - 24)
        CATransaction.commit()
        symbolView.frame = .zero
        let visible = lineViews.filter { !$0.isHidden }
        let blockTop = (top + CGFloat(visible.count) * WidgetStripView.lineHeight) / 2
        for (index, view) in visible.enumerated() {
            view.frame = NSRect(x: column + 14, y: blockTop - CGFloat(index + 1) * WidgetStripView.lineHeight + 1.5,
                                width: bounds.width - column - 14 - inset, height: 14)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if link != nil, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func resetCursorRects() {
        if link != nil { addCursorRect(bounds, cursor: .pointingHand) }
    }
}

/// One listed item: a status dot, the item's name and what is wrong with it.
private final class LineView: NSView {
    private let dot = CALayer()
    private let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        dot.cornerRadius = 2.5
        layer?.addSublayer(dot)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ line: (title: String, detail: String, status: WidgetSnapshot.Status), theme: Theme) {
        let text = NSMutableAttributedString()
        if !line.title.isEmpty {
            text.append(NSAttributedString(string: line.title + "  ", attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: theme.primaryText.withAlphaComponent(0.9)]))
        }
        text.append(NSAttributedString(string: line.detail, attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: theme.secondaryText]))
        label.attributedStringValue = text
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch line.status {
        case .ok: dot.backgroundColor = Aura.green.cgColor
        case .warn: dot.backgroundColor = Aura.orange.cgColor
        case .bad: dot.backgroundColor = Aura.red.cgColor
        case .none: dot.backgroundColor = nil
        }
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dot.frame = NSRect(x: 0, y: bounds.midY - 2.5, width: 5, height: 5)
        CATransaction.commit()
        label.frame = NSRect(x: 11, y: 0, width: bounds.width - 11, height: bounds.height)
    }
}
