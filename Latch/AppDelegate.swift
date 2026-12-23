import AppKit
import UniformTypeIdentifiers
import ServiceManagement
import Sparkle
import LatchCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var usage: UsageStore!
    private var memory: QueryMemory!
    private var rates: RatesStore!
    private var widgets: WidgetCenter!
    private var widgetTimer: Timer?
    private var webSearches: WebSearchStore!
    private var aliases: AliasStore!
    private var catalog: AppCatalog!
    private var model: LauncherModel!
    private var icons: IconProvider!
    private var controller: LauncherController!
    private var workflows: WorkflowHost!
    private var audio: AudioOutputs!
    private var activationObserver: ActivationObserver!
    private var hotKey: HotKey?
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var settingsModel: SettingsModel?
    private var onboardingWindow: NSWindow?
    private var onboarding: OnboardingModel?
    private var shortcut = Shortcut.load()
    private var bench: Bench?
    /// Sparkle: checks the GitHub release feed daily and offers to install newer versions.
    private var updater: SPUStandardUpdaterController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let directory = Storage.directory
        usage = UsageStore(storeURL: directory.appendingPathComponent("usage.json"))
        aliases = AliasStore(storeURL: directory.appendingPathComponent("aliases.json"))
        memory = QueryMemory(storeURL: directory.appendingPathComponent("queries.json"))
        rates = RatesStore(storeURL: directory.appendingPathComponent("rates.json"))
        widgets = WidgetCenter(directory: directory) { WidgetSecrets.secret(for: $0) }
        icons = IconProvider()

        let engine = SearchEngine(usage: usage, memory: memory)
        engine.hiddenFromSuggestions = Set([Bundle.main.bundleIdentifier].compactMap { $0 })
        engine.update(aliases: aliases.aliases)
        let emoji = Bundle.main.url(forResource: "emoji", withExtension: "json")
            .flatMap { try? EmojiIndex(contentsOf: $0, usage: usage, memory: memory) }
        webSearches = WebSearchStore(storeURL: directory.appendingPathComponent("searches.json"))
        workflows = WorkflowHost(usage: usage, memory: memory)
        let audio = AudioOutputs()
        self.audio = audio
        model = LauncherModel(engine: engine, emoji: emoji, answers: QuickAnswers(rates: rates),
                              commands: CommandIndex(usage: usage, memory: memory, runningApps: CommandRunner.runningApps,
                                                     audioOutputs: { audio.visible }),
                              webSearches: webSearches, files: SpotlightFileSearch(),
                              workflows: workflows.index, workflowFilter: workflows.filter)
        rates.onChange = { [weak self] in self?.model.ratesDidChange() }
        audio.onChange = { [weak self] in
            guard let self else { return }
            model.usageDidChange()
            settingsModel?.audioOutputs = outputRows()
        }

        controller = LauncherController(model: model, launcher: AppLauncher(usage: usage), commands: CommandRunner(usage: usage, audio: audio), paster: TextPaster(), usage: usage, icons: icons)
        controller.onOpenSettings = { [weak self] in self?.openSettings() }
        controller.onOpenWelcomeTour = { [weak self] in self?.showOnboarding() }
        controller.widgets = widgets
        controller.workflows = workflows
        workflows.controller = controller
        workflows.onChange = { [weak self] in
            guard let self else { return }
            model.workflowsDidChange()
            settingsModel?.workflows = workflows.library.workflows
            settingsModel?.brokenWorkflows = workflows.library.broken
        }
        widgets.refreshIfStale()
        widgetTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.widgets.refreshIfStale()
        }
        activationObserver = ActivationObserver(usage: usage)

        catalog = AppCatalog(roots: Bench.roots ?? ScanRoot.standard, storeURL: directory.appendingPathComponent("index.json"))
        catalog.onChange = { [weak self] change in
            guard let self else { return }
            model.catalogDidChange(records: change.records)
            icons.prewarm(change.trigger == .loaded || change.added.count > 50
                ? change.records
                : change.records.filter { change.added.contains($0.path) || change.updated.contains($0.path) })
            bench?.catalogDidChange(change)
            settingsModel?.apps = sortedApps(change.records)
        }
        catalog.start()

        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
        registerHotKey(shortcut)
        installStatusItem()
        installMainMenu()

        bench = Bench.fromArguments(controller: controller, catalog: catalog)
        bench?.onShowOnboarding = { [weak self] page in
            self?.showOnboarding(activate: false)
            self?.onboarding?.page = OnboardingModel.Page(rawValue: page) ?? .intro
            return self?.onboardingWindow
        }
        bench?.onShowSettings = { [weak self] in
            self?.showSettings(activate: false)
            return self?.settingsWindow
        }
        bench?.onAdvanceOnboarding = { [weak self] in self?.onboarding?.advance() }
        bench?.start()
        if bench == nil {
            updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
            enableLaunchAtLoginOnce()
            if !OnboardingModel.isCompleted { showOnboarding() }
        }
    }

    /// Connected outputs, then hidden ones that are not connected, so they can be shown again.
    private func outputRows() -> [SettingsModel.OutputRow] {
        let hidden = audio.hidden
        let connected = audio.all.map { SettingsModel.OutputRow(uid: $0.uid, name: $0.name, isHidden: hidden[$0.uid] != nil, isConnected: true) }
        let away = hidden.filter { uid, _ in !audio.all.contains { $0.uid == uid } }
            .map { SettingsModel.OutputRow(uid: $0.key, name: $0.value, isHidden: true, isConnected: false) }
            .sorted { $0.name < $1.name }
        return connected + away
    }

    @objc private func checkForUpdates() {
        updater?.checkForUpdates(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        usage.saveNow()
        memory.saveNow()
    }

    /// On by default, once: turning it off later in Settings sticks.
    private func enableLaunchAtLoginOnce() {
        let key = "launchAtLoginDefaultApplied"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        guard SMAppService.mainApp.status != .enabled else { return }
        do {
            try SMAppService.mainApp.register()
        } catch {
            log.error("Launch at login: \(error.localizedDescription, privacy: .public)")
        }
        log.info("Launch at login status \(SMAppService.mainApp.status.rawValue, privacy: .public)")
    }

    /// A Dock icon while the tour or Settings is open, like a regular app; menu bar only otherwise.
    private func updateDockPresence() {
        let windowOpen = onboardingWindow?.isVisible == true || settingsWindow?.isVisible == true
        let policy: NSApplication.ActivationPolicy = windowOpen ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        if windowOpen { NSApp.activate() }
    }

    @objc private func didWake() {
        catalog.reconcile()
        widgets.refreshIfStale()
    }

    @discardableResult
    private func registerHotKey(_ shortcut: Shortcut) -> Bool {
        hotKey = nil
        hotKey = HotKey(shortcut) { [weak self] eventTime in
            guard let self else { return }
            // During the tour the panel stays closed; the shortcut step shows the press instead.
            if let onboarding {
                if onboarding.page == .shortcut { onboarding.shortcutPressed() }
                return
            }
            controller.toggle(triggeredAt: eventTime)
        }
        if hotKey == nil {
            log.error("Could not register shortcut \(shortcut.displayString, privacy: .public)")
        }
        return hotKey != nil
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Self.menuBarImage
        let menu = NSMenu()
        menu.addItem(withTitle: "Open Latch", action: #selector(openPanel), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Welcome Tour", action: #selector(showOnboardingFromMenu), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Latch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
    }

    /// Shown while the tour or Settings makes Latch a regular app. The Edit menu is what
    /// makes ⌘C and ⌘V work in text fields.
    private func installMainMenu() {
        let main = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Latch", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Latch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(withTitle: "Latch", action: nil, keyEquivalent: "").submenu = appMenu

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        main.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = window
        NSApp.windowsMenu = window
        NSApp.mainMenu = main
    }

    /// The app icon's latch "L", as a template image for the menu bar.
    static let menuBarImage: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: NSRect(x: 3, y: 3, width: 3.5, height: 12), xRadius: 1.75, yRadius: 1.75).fill()
            NSBezierPath(roundedRect: NSRect(x: 3, y: 3, width: 10, height: 3.5), xRadius: 1.75, yRadius: 1.75).fill()
            NSBezierPath(roundedRect: NSRect(x: 12.5, y: 1.5, width: 2.5, height: 6.5), xRadius: 1.25, yRadius: 1.25).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Latch"
        return image
    }()

    @objc private func openPanel() {
        controller.show()
    }

    private func sortedApps(_ records: [AppRecord]) -> [AppRecord] {
        records.collapsingCopies().sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    /// One settings model, shared by the Settings window and onboarding.
    private func sharedSettingsModel() -> SettingsModel {
        if let settingsModel { return settingsModel }
        let settings = SettingsModel(shortcut: shortcut, aliases: aliases.aliases)
        settings.apps = sortedApps(catalog.snapshot())
        settings.onShortcutChange = { [weak self] new in
            guard let self else { return false }
            guard registerHotKey(new) else {
                registerHotKey(shortcut)
                return false
            }
            shortcut = new
            new.save()
            onboarding?.shortcutWorks = false
            return true
        }
        settings.onRecordingChange = { [weak self] recording in
            guard let self else { return }
            if recording { hotKey = nil } else if hotKey == nil { registerHotKey(shortcut) }
        }
        settings.onAliasesChange = { [weak self] list in
            self?.aliases.set(list)
            self?.model.aliasesDidChange(self?.aliases.aliases ?? [])
        }
        settings.onResetUsage = { [weak self] in
            self?.usage.reset()
            self?.memory.reset()
            self?.model.usageDidChange()
        }
        settings.onRequestPasteAccess = {
            TextPaster().requestAccess()
        }
        settings.widgets = widgets.configs
        settings.widgetSnapshots = widgets.snapshots
        widgets.observers.append { [weak self, weak settings] in
            guard let self else { return }
            settings?.widgetSnapshots = widgets.snapshots
        }
        settings.onShowTour = { [weak self] in self?.showOnboarding() }
        settings.onWidgetsChange = { [weak self] list in self?.widgets.setConfigs(list) }
        settings.onWidgetKeyChange = { [weak self] id in self?.widgets.refresh(id: id) }
        settings.workflows = workflows.library.workflows
        settings.brokenWorkflows = workflows.library.broken
        settings.onWorkflowEnabled = { [weak self] id, enabled in
            self?.workflows.library.setEnabled(enabled, for: id)
            self?.workflows.reload()
        }
        settings.onWorkflowVariable = { [weak self] id, name, value in
            self?.workflows.library.setVariable(name, to: value, for: id)
            self?.workflows.reload()
        }
        settings.onWorkflowExport = { [weak self] id in self?.exportWorkflow(id) }
        settings.onWorkflowRemove = { [weak self] id in
            guard let self else { return }
            do {
                try workflows.library.remove(id)
            } catch {
                WorkflowHost.alert("Couldn't remove the workflow", error.localizedDescription)
            }
            workflows.reload()
        }
        settings.onWorkflowImport = { [weak self] in self?.chooseWorkflowToImport() }
        settings.onOpenWorkflowsFolder = { [weak self] in
            guard let self else { return }
            NSWorkspace.shared.open(workflows.library.directory)
        }
        settings.audioOutputs = outputRows()
        settings.onOutputHidden = { [weak self] row, hidden in
            self?.audio.setHidden(hidden, (row.uid, row.name))
        }
        settings.webSearches = webSearches.searches
        settings.onWebSearchesChange = { [weak self] list in
            self?.webSearches.set(list)
        }
        settingsModel = settings
        return settings
    }

    @objc private func showOnboardingFromMenu() {
        showOnboarding()
    }

    /// Benchmarks pass `activate: false` so the window never takes keystrokes from the user.
    func showOnboarding(activate: Bool = true) {
        if onboardingWindow == nil {
            let model = OnboardingModel(settings: sharedSettingsModel())
            model.onFinish = { [weak self] in
                OnboardingModel.isCompleted = true
                self?.onboardingWindow?.close()
            }
            let window = NSWindow(contentViewController: NSHostingController(rootView: OnboardingView(model: model)))
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            window.setContentSize(NSSize(width: 560, height: 480))
            window.backgroundColor = Aura.black
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            onboardingWindow = window
            onboarding = model
        }
        if activate {
            NSApp.activate()
            onboardingWindow?.makeKeyAndOrderFront(nil)
            updateDockPresence()
        } else {
            onboardingWindow?.orderFrontRegardless()
        }
    }

    @objc func openSettings() { showSettings(activate: true) }

    // MARK: - Workflow files

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.pathExtension.lowercased() == WorkflowArchive.fileExtension {
            importWorkflow(url)
        }
    }

    private func chooseWorkflowToImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: WorkflowArchive.fileExtension) ?? .zip]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importWorkflow(url)
    }

    private func importWorkflow(_ url: URL) {
        workflows.importArchive(url) { [weak self] id in
            guard let self, id != nil else { return }
            showSettings(activate: true)
            settingsModel?.requestedPage = .workflows
        }
    }

    private func exportWorkflow(_ id: String) {
        guard let workflow = workflows.library.workflow(id) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(workflow.name).\(WorkflowArchive.fileExtension)"
        panel.allowedContentTypes = [UTType(filenameExtension: WorkflowArchive.fileExtension) ?? .zip]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        WorkflowArchive.export(workflow, to: url) { ok in
            if ok {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else {
                WorkflowHost.alert("Couldn't export \(workflow.name)", "Check there's room on the disk and try again.")
            }
        }
    }

    func showSettings(activate: Bool) {
        if settingsWindow == nil {
            let settings = sharedSettingsModel()
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: settings)))
            window.title = "Latch Settings"
            window.appearance = NSAppearance(named: .darkAqua)
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.backgroundColor = Aura.black
            window.setContentSize(NSSize(width: 900, height: 660))
            window.contentMinSize = NSSize(width: 860, height: 620)
            window.isReleasedWhenClosed = false
            window.center()
            window.delegate = self
            settingsWindow = window
        }
        guard activate else {
            settingsWindow?.orderFrontRegardless()
            return
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
        updateDockPresence()
    }
}

extension AppDelegate: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === onboardingWindow {
            // Closing the tour any way counts as done; it stays in the menu bar menu.
            OnboardingModel.isCompleted = true
            onboardingWindow = nil
            onboarding = nil
        }
        // After the close has finished, so the closing window no longer counts as visible.
        DispatchQueue.main.async { self.updateDockPresence() }
    }
}
