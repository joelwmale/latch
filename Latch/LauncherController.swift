import AppKit
import LatchCore
import Quartz
import SwiftUI

final class LauncherController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    static let compactKey = "compactPanel"
    static var width: CGFloat { UserDefaults.standard.bool(forKey: compactKey) ? 560 : 680 }
    static let inset: CGFloat = 10
    static let fieldBoxHeight: CGFloat = 56
    static let fieldGap: CGFloat = 8
    static let cornerRadius: CGFloat = 16

    let panel = LauncherPanel()
    let model: LauncherModel
    let metrics = LatencyRecorder()
    var onOpenSettings: (() -> Void)?
    var onOpenWelcomeTour: (() -> Void)?
    var widgets: WidgetCenter? {
        didSet {
            widgets?.onChange = { [weak self] in
                guard let self, panel.isVisible else { return }
                render()
            }
        }
    }
    private let strip = WidgetStripView()
    var workflows: WorkflowHost?
    private var formHost: NSHostingView<WorkflowFormView>?
    private var formModel: WorkflowFormModel?
    /// Test hook: overrides the Reduce Motion setting when non-nil.
    var reduceMotionOverride: Bool?

    private let launcher: AppLauncher
    private let commands: CommandRunner
    private let paster: TextPaster
    private let usage: UsageStore
    private let icons: IconProvider
    private let blur = NSVisualEffectView()
    private let surface = NSView()
    private let field = NSTextField()
    private let fieldBox = NSView()
    private var rows: [ResultRowView] = []
    /// Height the panel may grow to below its top edge before rows are cut off.
    private var availableHeight: CGFloat = 10_000
    /// First item shown when there are more results than fit; follows the selection.
    private var firstVisibleItem = 0
    private var theme = Theme.current
    private var previousApp: NSRunningApplication?
    private var pendingKeystrokeStart: TimeInterval?
    private var pendingHandlerStart: TimeInterval?

    var isVisible: Bool { panel.isVisible }

    init(model: LauncherModel, launcher: AppLauncher, commands: CommandRunner, paster: TextPaster, usage: UsageStore, icons: IconProvider) {
        self.model = model
        self.launcher = launcher
        self.commands = commands
        self.paster = paster
        self.usage = usage
        self.icons = icons
        super.init()
        buildViews()
        applyTheme()
        panel.delegate = self
        panel.onCommandDigit = { [weak self] index in
            guard self?.formModel == nil else { return }
            self?.activate(index: index)
        }
        panel.onCommandReturn = { [weak self] in self?.commandReturn() }
        panel.onModifiersChanged = { [weak self] flags in self?.model.setHeldModifier(Self.workflowModifier(flags)) }
        panel.onCommandL = { [weak self] in self?.showLargeType() }
        panel.onCommandW = { [weak self] in self?.hide(restoreFocus: true) }
        panel.onCommandY = { [weak self] in self?.toggleQuickLook() }
        panel.previewSource = self
        panel.onCommandC = { [weak self] in self?.copySelection() ?? false }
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
        strip.onOpen = { [weak self] url in
            self?.hide(restoreFocus: false)
            NSWorkspace.shared.open(url)
        }
        root.addSubview(strip)

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 30, weight: .light)
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.cell?.usesSingleLineMode = true
        field.delegate = self
        field.setAccessibilityLabel("Search")
        root.addSubview(field)

        for index in 0..<LauncherModel.maxItems {
            let row = ResultRowView()
            row.onClick = { [weak self] in
                guard let self else { return }
                activate(index: firstVisibleItem + index)
            }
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

    private var showsWidgets: Bool {
        model.query.isEmpty && !model.isShowingActions && !(widgets?.configs.isEmpty ?? true)
    }

    private var headerHeight: CGFloat {
        var top = Self.inset + Self.fieldBoxHeight
        if showsWidgets { top += Self.fieldGap + strip.preferredHeight }
        return top
    }

    private var visibleRowCount: Int {
        let room = availableHeight - headerHeight - Self.fieldGap - Self.inset
        let fit = max(1, Int(room / ResultRowView.height))
        return min(model.items.count, fit, rows.count)
    }

    private var panelHeight: CGFloat {
        if let formHost { return ceil(formHost.fittingSize.height) }
        let count = visibleRowCount
        guard count > 0 else { return headerHeight + Self.inset }
        return headerHeight + Self.fieldGap + CGFloat(count) * ResultRowView.height + Self.inset
    }

    private func updateFirstVisibleItem() {
        let count = visibleRowCount
        guard count > 0 else { return firstVisibleItem = 0 }
        let selected = model.selectedIndex
        if selected < firstVisibleItem { firstVisibleItem = selected }
        if selected >= firstVisibleItem + count { firstVisibleItem = selected - count + 1 }
        firstVisibleItem = min(max(0, firstVisibleItem), model.items.count - count)
    }

    /// Activating Latch raises every window it has open, such as Settings left behind another
    /// app. Only the panel should come forward, so those go back, now and once activation lands.
    /// Settings or the tour left open behind another app. Activating Latch would raise them,
    /// and closing the panel while Latch is still active would make one key and flash it, so
    /// they are hidden while the panel is open and put back once focus has moved on.
    private var stashedWindows: [NSWindow] = []
    private var restoreObserver: NSObjectProtocol?

    private func restoreStashedWindows() {
        if let restoreObserver { NotificationCenter.default.removeObserver(restoreObserver) }
        restoreObserver = nil
        stashedWindows.forEach { $0.orderBack(nil) }
        stashedWindows = []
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
        let showingForm = formHost != nil
        fieldBox.isHidden = showingForm
        field.isHidden = showingForm
        if let formHost {
            formHost.frame = bounds
            strip.isHidden = true
            rows.forEach { $0.isHidden = true }
            return
        }

        let box = NSRect(x: Self.inset, y: bounds.maxY - Self.inset - Self.fieldBoxHeight,
                         width: bounds.width - Self.inset * 2, height: Self.fieldBoxHeight)
        fieldBox.frame = box
        let lineHeight = ceil(field.intrinsicContentSize.height)
        field.frame = NSRect(x: box.minX + 14, y: box.midY - lineHeight / 2, width: box.width - 28, height: lineHeight)

        var y = box.minY - Self.fieldGap
        strip.isHidden = !showsWidgets
        if !strip.isHidden {
            y -= strip.preferredHeight
            strip.frame = NSRect(x: Self.inset, y: y, width: bounds.width - Self.inset * 2, height: strip.preferredHeight)
            y -= Self.fieldGap
        }
        for (index, row) in rows.enumerated() {
            row.isHidden = index >= visibleRowCount
            guard !row.isHidden else { continue }
            y -= ResultRowView.height
            row.frame = NSRect(x: Self.inset, y: y, width: bounds.width - Self.inset * 2, height: ResultRowView.height)
        }
    }

    private func render() {
        updateFirstVisibleItem()
        for (rowIndex, item) in model.items.dropFirst(firstVisibleItem).prefix(visibleRowCount).enumerated() {
            let index = firstVisibleItem + rowIndex
            rows[rowIndex].configure(item, index: index, selected: index == model.selectedIndex,
                                  armed: model.armedItemID == item.id, theme: theme, icons: icons, modifier: model.heldModifier)
        }
        if showsWidgets, let widgets {
            strip.update(configs: widgets.configs, snapshots: widgets.snapshots, theme: theme)
        }
        layoutPanel()
        if isPreviewing { QLPreviewPanel.shared().reloadData() }
    }

    // MARK: - Quick Look

    private var isPreviewing: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    fileprivate var previewURL: URL? {
        switch model.selectedItem {
        case .app(let result) where !result.record.isSettingsPane: URL(fileURLWithPath: result.record.path)
        case .file(let result): URL(fileURLWithPath: result.hit.path)
        default: nil
        }
    }

    /// ⌘Y, as in Finder. Ordered front without becoming key, so typing and arrows stay with
    /// the panel and the preview follows the selection.
    func toggleQuickLook() {
        if isPreviewing {
            QLPreviewPanel.shared().orderOut(nil)
            return
        }
        guard previewURL != nil, let preview = QLPreviewPanel.shared() else {
            NSSound.beep()
            return
        }
        preview.dataSource = self
        preview.level = NSWindow.Level(rawValue: panel.level.rawValue + 1)
        preview.reloadData()
        preview.orderFront(nil)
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

        dismissForm()
        model.setHeldModifier(nil)
        field.stringValue = ""
        model.setQuery("")
        let screen = ActiveScreen.current()
        widgets?.refreshIfStale()
        applyTheme()
        let visible = screen.visibleFrame
        let top = visible.maxY - visible.height * 0.2
        availableHeight = top - visible.minY - 16
        firstVisibleItem = 0
        panel.setFrame(NSRect(x: visible.midX - Self.width / 2, y: top - panelHeight, width: Self.width, height: panelHeight), display: false)
        layoutPanel()

        let reduceMotion = reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = 0
        // Alfred-style: Latch becomes the active app while the panel is open, so nothing
        // behind it can take the keyboard, and hands activation back on dismiss.
        if activate {
            restoreStashedWindows()
            if !NSApp.isActive {
                stashedWindows = NSApp.windows.filter { $0 !== panel && $0.isVisible && $0.canBecomeMain }
                stashedWindows.forEach { $0.orderOut(nil) }
            }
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
        if isPreviewing { QLPreviewPanel.shared().orderOut(nil) }
        if let formModel {
            dismissForm()
            formModel.onCancel?()
        }
        panel.orderOut(nil)
        panel.contentView?.layer?.removeAllAnimations()
        guard restoreFocus, let previous = previousApp, !previous.isTerminated else {
            restoreStashedWindows()
            return
        }
        usage.suppressActivations(of: AppRecord.usageKey(bundleID: previous.bundleIdentifier, path: previous.bundleURL?.path ?? ""))
        if !stashedWindows.isEmpty {
            restoreObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                                                     object: nil, queue: .main) { [weak self] _ in
                self?.restoreStashedWindows()
            }
        }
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
        case #selector(NSResponder.moveRight(_:)):
            // → at the end of the query lists actions; anywhere else it moves the caret.
            guard !model.isShowingActions, textView.selectedRange() == NSRange(location: (textView.string as NSString).length, length: 0),
                  let item = model.selectedItem else { return model.isShowingActions }
            if !model.showActions(ItemAction.actions(for: item, isRunning: isRunning(item))) { NSSound.beep() }
        case #selector(NSResponder.moveLeft(_:)):
            guard model.isShowingActions else { return false }
            model.hideActions()
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
             #selector(NSResponder.insertLineBreak(_:)):
            activate(index: model.selectedIndex, modifier: Self.workflowModifier(NSApp.currentEvent?.modifierFlags ?? []))
        case #selector(NSResponder.cancelOperation(_:)):
            if isPreviewing {
                QLPreviewPanel.shared().orderOut(nil)
            } else if model.isShowingActions {
                model.hideActions()
            } else {
                hide(restoreFocus: true)
            }
        case #selector(NSResponder.insertTab(_:)):
            // Tab completes a workflow keyword or a script filter row, as in Alfred.
            if case .workflow(let result) = model.selectedItem, let completion = result.autocomplete {
                setQueryText(completion)
            }
        case #selector(NSResponder.insertBacktab(_:)):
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

    func activate(index: Int, modifier: WorkflowModifier? = nil) {
        guard model.items.indices.contains(index) else {
            NSSound.beep()
            return
        }
        let item = model.items[index]
        if case .workflow(let result) = item {
            return activateWorkflow(result, modifier: modifier)
        }
        if case .action(let action) = item, let target = model.actionTarget {
            model.perform(item) { _ in perform(action, on: target) }
            return
        }
        model.perform(item) { item in
            model.recordChoice(item)
            open(item)
        }
    }

    private func open(_ item: LauncherItem) {
        switch item {
        case .answer(let answer):
            guard let text = answer.copyText else {
                NSSound.beep()
                return
            }
            copy(text)
            hide(restoreFocus: true)
        case .app(let result):
            let previous = previousApp
            hide(restoreFocus: false)
            launcher.open(result.record) {
                previous?.activate()
            }
        case .file(let result):
            let previous = previousApp
            hide(restoreFocus: false)
            NSWorkspace.shared.open(URL(fileURLWithPath: result.hit.path), configuration: NSWorkspace.OpenConfiguration()) { [usage] _, error in
                DispatchQueue.main.async {
                    guard error == nil else {
                        NSSound.beep()
                        previous?.activate()
                        return
                    }
                    usage.record(.launcherLaunch, key: result.usageKey)
                }
            }
        case .web(let result):
            hide(restoreFocus: false)
            NSWorkspace.shared.open(result.url)
            usage.record(.launcherLaunch, key: result.usageKey)
        case .command(let result) where result.command.action == .latchSettings || result.command.action == .welcomeTour:
            hide(restoreFocus: false)
            commands.recordUse(result.command)
            result.command.action == .latchSettings ? onOpenSettings?() : onOpenWelcomeTour?()
        case .command(let result):
            hide(restoreFocus: true)
            // Let focus settle first: Lock Screen posts the system shortcut.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [commands] in
                commands.run(result.command)
            }
        case .emoji(let result):
            let target = previousApp
            hide(restoreFocus: true)
            paster.paste(result.entry.emoji, into: target)
            usage.record(.emojiInsert, key: result.entry.usageKey)
        case .action, .workflow:
            break
        }
    }

    // MARK: - Workflows

    static func workflowModifier(_ flags: NSEvent.ModifierFlags) -> WorkflowModifier? {
        let flags = flags.intersection([.command, .option, .control, .shift])
        if flags == .command { return .cmd }
        if flags == .option { return .alt }
        if flags == .control { return .ctrl }
        if flags == .shift { return .shift }
        return nil
    }

    /// ⌘↩ submits a form, runs a workflow row's ⌘ connection, and reveals anything else.
    private func commandReturn() {
        if let formModel { return formModel.submit() }
        if case .workflow = model.selectedItem { return activate(index: model.selectedIndex, modifier: .cmd) }
        revealSelection()
    }

    func setQueryText(_ text: String) {
        field.stringValue = text
        field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        model.setQuery(text)
    }

    private func activateWorkflow(_ result: WorkflowResult, modifier: WorkflowModifier?) {
        guard let workflows, let workflow = workflows.index.workflow(result.workflowID) else { return NSSound.beep() }
        let input: WorkflowInput
        switch result.kind {
        case .filterTrigger:
            return setQueryText(result.autocomplete ?? "")
        case .keyword(let argument):
            if let completion = result.autocomplete { return setQueryText(completion) }
            input = WorkflowInput(query: argument, variables: workflow.variables)
        case .filterItem(let item):
            guard item.isValid(holding: modifier) else {
                if let completion = item.autocomplete { return setQueryText(completion) }
                return NSSound.beep()
            }
            input = WorkflowExecutor.input(for: item, filterVariables: result.filterVariables, workflow: workflow, modifier: modifier)
        case .loading, .failed:
            return NSSound.beep()
        }
        guard workflows.executor.start(workflow, from: result.nodeID, modifier: modifier, input: input) else { return NSSound.beep() }
        model.recordChoice(.workflow(result))
        if let key = result.usageKey { usage.record(.launcherLaunch, key: key) }
        // A form keeps the panel open; otherwise the rest runs in the background.
        if formModel == nil, panel.isVisible { hide(restoreFocus: true) }
    }

    func pasteFromWorkflow(_ text: String) {
        let target = previousApp
        if panel.isVisible { hide(restoreFocus: true) }
        paster.paste(text, into: target)
    }

    func showForm(_ formModel: WorkflowFormModel, completion: @escaping ([String: String]?) -> Void) {
        guard panel.isVisible, let root = panel.contentView else { return completion(nil) }
        dismissForm()
        formModel.onSubmit = { [weak self] values in
            self?.dismissForm()
            completion(values)
            if let self, self.formModel == nil { self.hide(restoreFocus: true) }
        }
        formModel.onCancel = { [weak self] in
            guard let self, self.formModel === formModel else { return }
            dismissForm()
            layoutPanel()
            panel.makeFirstResponder(field)
            completion(nil)
        }
        let host = NSHostingView(rootView: WorkflowFormView(model: formModel, accent: Color(theme.accent)))
        host.frame = NSRect(x: 0, y: 0, width: Self.width, height: 400)
        root.addSubview(host)
        formHost = host
        self.formModel = formModel
        layoutPanel()
        panel.makeFirstResponder(host)
    }

    private func dismissForm() {
        formHost?.removeFromSuperview()
        formHost = nil
        formModel = nil
    }

    private func perform(_ action: ItemAction, on target: LauncherItem) {
        switch action.kind {
        case .open:
            model.hideActions()
            model.recordChoice(target)
            open(target)
        case .reveal:
            guard let path = path(of: target) else { return NSSound.beep() }
            hide(restoreFocus: false)
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        case .copyPath, .copy, .copyURL:
            guard let text = copyText(for: target) else { return NSSound.beep() }
            copy(text)
            hide(restoreFocus: true)
        case .paste:
            model.hideActions()
            open(target)
        case .largeType:
            showLargeType(for: target)
        case .quit, .forceQuit:
            guard let app = runningApp(for: target) else { return NSSound.beep() }
            hide(restoreFocus: app != previousApp)
            if action.kind == .quit { app.terminate() } else { app.forceTerminate() }
        }
    }

    /// ⌘↩ reveals the selected app or file in Finder.
    func revealSelection() {
        guard let item = model.selectedItem, let path = path(of: item) else { return NSSound.beep() }
        hide(restoreFocus: false)
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    /// ⌘C with nothing selected in the field copies the selected result.
    func copySelection() -> Bool {
        if let editor = field.currentEditor(), editor.selectedRange.length > 0 { return false }
        guard let item = model.selectedItem, let text = copyText(for: item) else { return false }
        copy(text)
        hide(restoreFocus: true)
        return true
    }

    func showLargeType(for item: LauncherItem? = nil) {
        guard let item = item ?? model.selectedItem, let text = largeTypeText(for: item) else { return NSSound.beep() }
        let screen = panel.screen ?? ActiveScreen.current()
        let previous = previousApp
        hide(restoreFocus: false)
        LargeTypeWindow.show(text, on: screen) {
            previous?.activate()
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func path(of item: LauncherItem) -> String? {
        switch item {
        case .app(let result) where !result.record.isSettingsPane: result.record.path
        case .file(let result): result.hit.path
        default: nil
        }
    }

    private func copyText(for item: LauncherItem) -> String? {
        switch item {
        case .answer(let answer): answer.copyText
        case .emoji(let result): result.entry.emoji
        case .web(let result): result.url.absoluteString
        default: path(of: item)
        }
    }

    private func largeTypeText(for item: LauncherItem) -> String? {
        switch item {
        case .answer(let answer): answer.copyText.map { _ in answer.title }
        case .emoji(let result): result.entry.emoji
        case .app(let result): result.record.displayName
        case .file(let result): result.hit.name
        case .web(let result): result.terms
        case .command(let result): result.command.name
        case .workflow(let result): result.title
        case .action: nil
        }
    }

    private func runningApp(for item: LauncherItem) -> NSRunningApplication? {
        guard case .app(let result) = item, let bundleID = result.record.bundleID else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }

    private func isRunning(_ item: LauncherItem) -> Bool {
        runningApp(for: item) != nil
    }
}

enum ActiveScreen {
    static let followsWindowKey = "panelFollowsActiveWindow"

    /// The screen under the pointer, or with the setting on, the one holding the frontmost
    /// app's front window. Window bounds and owner are readable without Screen Recording permission.
    static func current() -> NSScreen {
        if UserDefaults.standard.bool(forKey: followsWindowKey), let screen = screenOfFrontmostWindow() { return screen }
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

extension LauncherController: QLPreviewPanelDataSource {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURL == nil ? 0 : 1 }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        previewURL as NSURL?
    }
}
