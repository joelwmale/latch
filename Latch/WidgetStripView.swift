import AppKit
import LatchCore

/// Up to three tiles under the search field, shown while the query is empty. They show
/// cached values only; refreshing happens in the background. A click opens the tile's link.
final class WidgetStripView: NSView {
    static let height: CGFloat = 76
    static let gap: CGFloat = 8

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
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let visible = tiles.filter { !$0.isHidden }
        guard !visible.isEmpty else { return }
        let width = (bounds.width - Self.gap * CGFloat(visible.count - 1)) / CGFloat(visible.count)
        for (index, tile) in visible.enumerated() {
            tile.frame = NSRect(x: CGFloat(index) * (width + Self.gap), y: 0, width: width, height: bounds.height)
        }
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

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        statusDot.cornerRadius = 3.5
        layer?.addSublayer(statusDot)
        nameLabel.font = .systemFont(ofSize: 11, weight: .medium)
        valueLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        detailLabel.font = .systemFont(ofSize: 11)
        for label in [nameLabel, valueLabel, detailLabel] {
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
        link = snapshot?.openURL
        setAccessibilityLabel([config.name, valueLabel.stringValue, detailLabel.stringValue].joined(separator: ", "))
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let inset: CGFloat = 12
        let width = bounds.width - inset * 2
        let symbolSize: CGFloat = symbolView.image == nil ? 0 : 24
        nameLabel.frame = NSRect(x: inset, y: bounds.height - 10 - 14, width: width - 12, height: 14)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        statusDot.frame = NSRect(x: bounds.width - inset - 7, y: bounds.height - 10 - 10.5, width: 7, height: 7)
        CATransaction.commit()
        valueLabel.frame = NSRect(x: inset, y: 24, width: width - symbolSize - 4, height: 26)
        symbolView.frame = NSRect(x: bounds.width - inset - symbolSize, y: 25, width: symbolSize, height: symbolSize)
        detailLabel.frame = NSRect(x: inset, y: 9, width: width, height: 14)
    }

    override func mouseUp(with event: NSEvent) {
        if link != nil, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func resetCursorRects() {
        if link != nil { addCursorRect(bounds, cursor: .pointingHand) }
    }
}
