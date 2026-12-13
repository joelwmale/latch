import AppKit
import LatchCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var usage: UsageStore!
    private var memory: QueryMemory!
    private var rates: RatesStore!
    private var aliases: AliasStore!
    private var catalog: AppCatalog!
    private var model: LauncherModel!
    private var icons: IconProvider!
    private var controller: LauncherController!
    private var activationObserver: ActivationObserver!
    private var hotKey: HotKey?
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var settingsModel: SettingsModel?
    private var shortcut = Shortcut.load()
    private var bench: Bench?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let directory = Storage.directory
        usage = UsageStore(storeURL: directory.appendingPathComponent("usage.json"))
        aliases = AliasStore(storeURL: directory.appendingPathComponent("aliases.json"))
        memory = QueryMemory(storeURL: directory.appendingPathComponent("queries.json"))
        rates = RatesStore(storeURL: directory.appendingPathComponent("rates.json"))
        icons = IconProvider()

        let engine = SearchEngine(usage: usage, memory: memory)
        engine.update(aliases: aliases.aliases)
        let emoji = Bundle.main.url(forResource: "emoji", withExtension: "json")
            .flatMap { try? EmojiIndex(contentsOf: $0, usage: usage, memory: memory) }
        model = LauncherModel(engine: engine, emoji: emoji, answers: QuickAnswers(rates: rates))
        rates.onChange = { [weak self] in self?.model.ratesDidChange() }

        controller = LauncherController(model: model, launcher: AppLauncher(usage: usage), paster: TextPaster(), usage: usage, icons: icons)
        controller.onOpenSettings = { [weak self] in self?.openSettings() }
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

        bench = Bench.fromArguments(controller: controller, catalog: catalog)
        bench?.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        usage.saveNow()
        memory.saveNow()
    }

    @objc private func didWake() {
        catalog.reconcile()
    }

    @discardableResult
    private func registerHotKey(_ shortcut: Shortcut) -> Bool {
        hotKey = nil
        hotKey = HotKey(shortcut) { [weak self] eventTime in
            self?.controller.toggle(triggeredAt: eventTime)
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
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Latch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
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
        records.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    @objc func openSettings() {
        if settingsWindow == nil {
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
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: settings)))
            window.title = "Latch Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
            settingsModel = settings
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}
