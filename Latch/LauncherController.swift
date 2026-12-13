import AppKit
import LatchCore

final class LauncherController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    static let width: CGFloat = 680
    static let inset: CGFloat = 10
    static let fieldBoxHeight: CGFloat = 56
    static let fieldGap: CGFloat = 8
    static let cornerRadius: CGFloat = 16

    let panel = LauncherPanel()
    let model: LauncherModel
    let metrics = LatencyRecorder()
    var onOpenSettings: (() -> Void)?
    /// Test hook: overrides the Reduce Motion setting when non-nil.
    var reduceMotionOverride: Bool?

    private let launcher: AppLauncher
    private let paster: TextPaster
    private let usage: UsageStore
    private let icons: IconProvider
    private let blur = NSVisualEffectView()
    private let surface = NSView()
    private let field = NSTextField()
    private let fieldBox = NSView()
    private var rows: [ResultRowView] = []
    private var theme = Theme.current
    private var previousApp: NSRunningApplication?
    private var pendingKeystrokeStart: TimeInterval?
    private var pendingHandlerStart: TimeInterval?

    var isVisible: Bool { panel.isVisible }

    init(model: LauncherModel, launcher: AppLauncher, paster: TextPaster, usage: UsageStore, icons: IconProvider) {
        self.model = model
        self.launcher = launcher
        self.paster = paster
        self.usage = usage
        self.icons = icons
        super.init()
        buildViews()
        applyTheme()
        panel.delegate = self
        panel.onCommandDigit = { [weak self] index in self?.activate(index: index) }
        panel.onCommandComma = { [weak self] in
            self?.hide(restoreFocus: false)
            self?.onOpenSettings?()
        }
        model.onUpdate = { [weak self] reason in self?.modelDidUpdate(reason) }

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(displayOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
    }

    // MARK: - Views

    private func buildViews() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.cornerRadius = Self.cornerRadius
        root.layer?.masksToBounds = true
        root.layer?.borderWidth = 1
        panel.contentView = root

        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)
        blur.autoresizingMask = [.width, .height]
        root.addSubview(blur)

        surface.wantsLayer = true
        surface.autoresizingMask = [.width, .height]
        root.addSubview(surface)

        fieldBox.wantsLayer = true
        fieldBox.layer?.cornerRadius = 10
        root.addSubview(fieldBox)

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 30, weight: .light)
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.cell?.usesSingleLineMode = true
        field.delegate = self
        field.setAccessibilityLabel("Search apps, or type : for emoji")
        root.addSubview(field)

        for index in 0..<LauncherModel.maxItems {
            let row = ResultRowView()
            row.onClick = { [weak self] in self?.activate(index: index) }
            row.isHidden = true
            root.addSubview(row)
            rows.append(row)
        }
    }

    private func applyTheme() {
        theme = Theme.current
        blur.isHidden = !theme.useBlur
        surface.layer?.backgroundColor = theme.surface.cgColor
        panel.contentView?.layer?.borderColor = theme.border.cgColor
        fieldBox.layer?.backgroundColor = theme.fieldFill.cgColor
        fieldBox.layer?.borderColor = theme.fieldBorder?.cgColor
        fieldBox.layer?.borderWidth = theme.fieldBorder == nil ? 0 : 1
        field.textColor = theme.primaryText
        if let editor = field.currentEditor() as? NSTextView {
            editor.insertionPointColor = theme.caret
        }
        render()
    }

    @objc private func displayOptionsChanged() {
        applyTheme()
    }

    private var panelHeight: CGFloat {
        let count = model.items.count
        let top = Self.inset + Self.fieldBoxHeight
        guard count > 0 else { return top + Self.inset }
        return top + Self.fieldGap + CGFloat(count) * ResultRowView.height + Self.inset
    }

    /// Sizes the panel to the results, keeping its top edge where it is.
    private func layoutPanel() {
        var frame = panel.frame
        let height = panelHeight
        if frame.height != height {
            frame.origin.y += frame.height - height
            frame.size.height = height
            panel.setFrame(frame, display: false)
        }
        let bounds = NSRect(x: 0, y: 0, width: Self.width, height: height)
        blur.frame = bounds
        surface.frame = bounds

        let box = NSRect(x: Self.inset, y: bounds.maxY - Self.inset - Self.fieldBoxHeight,
                         width: bounds.width - Self.inset * 2, height: Self.fieldBoxHeight)
        fieldBox.frame = box
        let lineHeight = ceil(field.intrinsicContentSize.height)
        field.frame = NSRect(x: box.minX + 14, y: box.midY - lineHeight / 2, width: box.width - 28, height: lineHeight)

        var y = box.minY - Self.fieldGap
        for (index, row) in rows.enumerated() {
            row.isHidden = index >= model.items.count
            guard !row.isHidden else { continue }
            y -= ResultRowView.height
            row.frame = NSRect(x: Self.inset, y: y, width: bounds.width - Self.inset * 2, height: ResultRowView.height)
        }
    }

    private func render() {
        for (index, item) in model.items.enumerated() where index < rows.count {
            rows[index].configure(item, index: index, selected: index == model.selectedIndex, theme: theme, icons: icons)
        }
        layoutPanel()
    }

    private func modelDidUpdate(_ reason: LauncherModel.UpdateReason) {
        guard panel.isVisible || reason != .catalog else { return }
        render()
        panel.displayIfNeeded()
        if let start = pendingKeystrokeStart, reason == .query {
            let now = ProcessInfo.processInfo.systemUptime
            metrics.record(.keystroke, milliseconds: (now - start) * 1000)
            if let handlerStart = pendingHandlerStart {
                metrics.record(.keystrokeHandling, milliseconds: (now - handlerStart) * 1000)
            }
            pendingKeystrokeStart = nil
            pendingHandlerStart = nil
        }
    }

    // MARK: - Show and hide

    func toggle(triggeredAt: TimeInterval) {
        if panel.isVisible {
            hide(restoreFocus: true)
        } else {
            show(triggeredAt: triggeredAt)
        }
    }

    /// `activate: false` is for benchmarks and screenshots, which must never take the keyboard.
    func show(triggeredAt: TimeInterval = ProcessInfo.processInfo.systemUptime, activate: Bool = true) {
        let frontmost = NSWorkspace.shared.frontmostApplication
        previousApp = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? previousApp : frontmost

        field.stringValue = ""
        model.setQuery("")
        let screen = ActiveScreen.current()
        render()
        let visible = screen.visibleFrame
        let top = visible.maxY - visible.height * 0.2
        panel.setFrame(NSRect(x: visible.midX - Self.width / 2, y: top - panelHeight, width: Self.width, height: panelHeight), display: false)
        layoutPanel()

        let reduceMotion = reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = 0
        // Alfred-style: Latch becomes the active app while the panel is open, so nothing
        // behind it can take the keyboard, and hands activation back on dismiss.
        if activate {
            NSApp.activate()
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
        panel.makeFirstResponder(field)
        (field.currentEditor() as? NSTextView)?.insertionPointColor = theme.caret
        animateIn(reduceMotion: reduceMotion)

        panel.displayIfNeeded()
        CATransaction.flush()
        metrics.record(.open, milliseconds: (ProcessInfo.processInfo.systemUptime - triggeredAt) * 1000)
    }

    /// The panel is key and typing works from the first frame; this only fades and settles it.
    private func animateIn(reduceMotion: Bool) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduceMotion ? 0.1 : 0.14
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
        guard !reduceMotion, let layer = panel.contentView?.layer else { return }
        let slide = CABasicAnimation(keyPath: "transform.translation.y")
        slide.fromValue = -8
        slide.toValue = 0
        slide.duration = 0.14
        slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
        layer.add(slide, forKey: "slide")
    }

    var lastAnimationUsedMotion: Bool {
        panel.contentView?.layer?.animation(forKey: "slide") != nil
    }

    func hide(restoreFocus: Bool) {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        panel.contentView?.layer?.removeAllAnimations()
        guard restoreFocus, let previous = previousApp, !previous.isTerminated else { return }
        usage.suppressActivations(of: AppRecord.usageKey(bundleID: previous.bundleIdentifier, path: previous.bundleURL?.path ?? ""))
        NSApp.yieldActivation(to: previous)
        previous.activate()
    }

    func windowDidResignKey(_ notification: Notification) {
        // Clicked elsewhere: that app takes focus, so do not hand it back.
        hide(restoreFocus: false)
    }

    // MARK: - Input

    func controlTextDidChange(_ obj: Notification) {
        pendingHandlerStart = ProcessInfo.processInfo.systemUptime
        pendingKeystrokeStart = NSApp.currentEvent?.timestamp ?? pendingHandlerStart
        model.setQuery(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)):
            model.moveSelection(by: -1)
        case #selector(NSResponder.moveDown(_:)):
            model.moveSelection(by: 1)
        case #selector(NSResponder.insertNewline(_:)):
            activate(index: model.selectedIndex)
        case #selector(NSResponder.cancelOperation(_:)):
            hide(restoreFocus: true)
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            break
        default:
            return false
        }
        return true
    }

    /// Simulates typing for benchmarks: same path as a real keystroke.
    func type(_ text: String) {
        field.stringValue = text
        field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        pendingKeystrokeStart = ProcessInfo.processInfo.systemUptime
        model.setQuery(text)
    }

    func activate(index: Int) {
        guard model.items.indices.contains(index) else {
            NSSound.beep()
            return
        }
        let item = model.items[index]
        model.recordChoice(item)
        switch item {
        case .answer(let answer):
            guard let text = answer.copyText else {
                NSSound.beep()
                return
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            hide(restoreFocus: true)
        case .app(let result):
            let previous = previousApp
            hide(restoreFocus: false)
            launcher.open(result.record) {
                previous?.activate()
            }
        case .emoji(let result):
            let target = previousApp
            hide(restoreFocus: true)
            paster.paste(result.entry.emoji, into: target)
            usage.record(.emojiInsert, key: result.entry.usageKey)
        }
    }
}

enum ActiveScreen {
    /// The screen holding the frontmost app's front window, else the one under the pointer.
    /// Window bounds and owner are readable without Screen Recording permission.
    static func current() -> NSScreen {
        if let screen = screenOfFrontmostWindow() { return screen }
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    static func screenOfFrontmostWindow() -> NSScreen? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              pid != ProcessInfo.processInfo.processIdentifier,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let primary = NSScreen.screens.first else { return nil }
        for window in windows {
            guard (window[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  let boundsDict = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width > 40, bounds.height > 40 else { continue }
            // CoreGraphics measures from the top-left of the primary display.
            let center = NSPoint(x: bounds.midX, y: primary.frame.maxY - bounds.midY)
            if let screen = NSScreen.screens.first(where: { NSMouseInRect(center, $0.frame, false) }) {
                return screen
            }
        }
        return nil
    }
}

/// Keeps recent latency samples; with LATCH_LATENCY_LOG set, appends them to latency.log.
final class LatencyRecorder {
    enum Kind: String {
        /// From the key event's timestamp, so it includes delivery to Latch.
        case open, keystroke
        /// From Latch receiving the text change to results drawn.
        case keystrokeHandling = "keystroke-handling"
    }

    private(set) var stats: [Kind: LatencyStats] = [:]
    private let logURL: URL? = ProcessInfo.processInfo.environment["LATCH_LATENCY_LOG"] != nil
        ? Storage.directory.appendingPathComponent("latency.log") : nil

    func record(_ kind: Kind, milliseconds: Double) {
        stats[kind, default: LatencyStats()].add(milliseconds)
        append(String(format: "%@ %.3f\n", kind.rawValue, milliseconds))
    }

    func reset() { stats = [:] }

    func note(_ text: String) {
        append("note \(text)\n")
    }

    private func append(_ line: String) {
        guard let logURL else { return }
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: logURL)
        }
    }
}
