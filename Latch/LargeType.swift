import AppKit

/// Shows text as large as fits across the active screen. Any key or click dismisses it.
final class LargeTypeWindow: NSPanel {
    private static var current: LargeTypeWindow?
    private var monitor: Any?

    private var onDismiss: (() -> Void)?

    static func show(_ text: String, on screen: NSScreen, onDismiss: @escaping () -> Void = {}) {
        current?.dismiss()
        let window = LargeTypeWindow(text: text, screen: screen)
        window.onDismiss = onDismiss
        current = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        window.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduceMotion ? 0.1 : 0.15
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
            window.animator().alphaValue = 1
        }
    }

    private init(text: String, screen: NSScreen) {
        let visible = screen.visibleFrame
        let maxWidth = visible.width * 0.9
        let font = Self.font(for: text, maxWidth: maxWidth - 80, maxHeight: visible.height * 0.6)
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = font
        label.textColor = Aura.white
        label.alignment = .center
        label.isSelectable = false
        label.preferredMaxLayoutWidth = maxWidth - 80
        let size = label.intrinsicContentSize
        let frame = NSRect(x: visible.midX - (size.width + 80) / 2, y: visible.midY - (size.height + 60) / 2,
                           width: size.width + 80, height: size.height + 60)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let root = NSView(frame: NSRect(origin: .zero, size: frame.size))
        root.wantsLayer = true
        root.layer?.backgroundColor = Aura.black.withAlphaComponent(0.94).cgColor
        root.layer?.cornerRadius = 24
        root.layer?.borderColor = Aura.purple.withAlphaComponent(0.35).cgColor
        root.layer?.borderWidth = 1
        label.frame = NSRect(x: 40, y: 30, width: size.width, height: size.height)
        root.addSubview(label)
        contentView = root
        setAccessibilityLabel(text)

        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.dismiss()
            return nil
        }
    }

    override var canBecomeKey: Bool { true }

    override func resignKey() {
        super.resignKey()
        dismiss()
    }

    func dismiss() {
        guard isVisible else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        orderOut(nil)
        if Self.current === self { Self.current = nil }
        let callback = onDismiss
        onDismiss = nil
        callback?()
    }

    /// The largest bold size, up to 180pt, at which the text fits.
    private static func font(for text: String, maxWidth: CGFloat, maxHeight: CGFloat) -> NSFont {
        var size: CGFloat = 180
        while size > 24 {
            let font = NSFont.systemFont(ofSize: size, weight: .semibold)
            let bounds = (text as NSString).boundingRect(with: NSSize(width: maxWidth, height: .greatestFiniteMagnitude),
                                                          options: [.usesLineFragmentOrigin], attributes: [.font: font])
            if bounds.width <= maxWidth, bounds.height <= maxHeight { return font }
            size -= 8
        }
        return NSFont.systemFont(ofSize: 24, weight: .semibold)
    }
}
