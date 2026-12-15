import AppKit
import Quartz
import LatchCore

/// Scripted runs of the real panel for latency and acceptance checks. Started with
/// `--bench <mode> ...`; prints `BENCH` lines to stdout and exits. Use with
/// LATCH_STORAGE_DIR and LATCH_ROOTS so a run never touches real history or apps.
///
///   open <n>                       show/hide the panel n times
///   typing                         type queries one character at a time
///   install <staging-dir>          install fixture apps while the panel is open, and just before opening it
///   select <query> <times>         type the query and press Return, `times` times
///   query <q>...                   print the first result for each query
///   motion                         report whether opening moves, with Reduce Motion off and on
///   hold <query> [seconds] [down]  keep the panel open on a query, for screenshots
final class Bench {
    /// LATCH_ROOTS (colon-separated) replaces the standard application folders.
    static var roots: [ScanRoot]? {
        ProcessInfo.processInfo.environment["LATCH_ROOTS"].map { $0.split(separator: ":").map { ScanRoot(String($0)) } }
    }

    private let controller: LauncherController
    private let catalog: AppCatalog
    private let mode: String
    private let args: [String]
    private var ready = false
    private var catalogWaiters: [(AppCatalog.Change) -> Void] = []
    /// Shows the onboarding window on the given page and returns it.
    var onShowOnboarding: ((Int) -> NSWindow?)?
    var onAdvanceOnboarding: (() -> Void)?
    var onShowSettings: (() -> NSWindow?)?

    static func fromArguments(controller: LauncherController, catalog: AppCatalog) -> Bench? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--bench"), index + 1 < arguments.count else { return nil }
        return Bench(controller: controller, catalog: catalog, mode: arguments[index + 1], args: Array(arguments[(index + 2)...]))
    }

    init(controller: LauncherController, catalog: AppCatalog, mode: String, args: [String]) {
        self.controller = controller
        self.catalog = catalog
        self.mode = mode
        self.args = args
    }

    func start() {}

    func catalogDidChange(_ change: AppCatalog.Change) {
        let waiters = catalogWaiters
        catalogWaiters = []
        waiters.forEach { $0(change) }
        guard !ready, change.trigger == .reconcile else { return }
        ready = true
        after(0.5) { self.run() }
    }

    private func run() {
        switch mode {
        case "open": benchOpen(count: Int(args.first ?? "") ?? 50)
        case "typing": benchTyping()
        case "install": benchInstall(staging: args.first ?? NSTemporaryDirectory())
        case "select": benchSelect(query: args.first ?? "", times: Int(args.dropFirst().first ?? "") ?? 1)
        case "query": benchQuery(args)
        case "motion": benchMotion()
        case "files": benchFiles(args, timings: [])
        case "onboarding": benchOnboarding(page: Int(args.first ?? "") ?? 0, seconds: Double(args.dropFirst().first ?? "") ?? 3,
                                           advanceAt: Double(args.dropFirst(2).first ?? ""))
        case "settings":
            if args.count > 1, let page = SettingsPage(rawValue: args[1]) { SettingsView.initialPage = page }
            guard let window = onShowSettings?() else { return finish("no window") }
            emit("onboarding frame 0,0,0,0 window \(window.windowNumber)")
            after(Double(args.first ?? "") ?? 3) { self.finish() }
        case "hold": benchHold(query: args.first ?? "", seconds: Double(args.dropFirst().first ?? "") ?? 3,
                               down: Int(args.dropFirst(2).first ?? "") ?? 0, state: args.dropFirst(3).first ?? "")
        default: finish("unknown mode \(mode)")
        }
    }

    // MARK: - Modes

    /// Time from typing a query to its first Spotlight file row, over the given queries.
    private func benchFiles(_ queries: [String], timings: [Double]) {
        guard let query = queries.first else {
            var stats = LatencyStats()
            timings.forEach { stats.add($0) }
            emit("files: query -> first file row: \(stats)")
            return finish()
        }
        controller.show(activate: false)
        let start = ProcessInfo.processInfo.systemUptime
        controller.type(query)
        func poll() {
            let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
            let files = controller.model.items.compactMap { item -> String? in
                if case .file(let result) = item { return (result.hit.path as NSString).abbreviatingWithTildeInPath }
                return nil
            }
            if !files.isEmpty || elapsed > 3000 {
                emit(String(format: "files %@ %.0fms %@", query, elapsed, files.joined(separator: " | ")))
                controller.hide(restoreFocus: false)
                after(0.2) { self.benchFiles(Array(queries.dropFirst()), timings: files.isEmpty ? timings : timings + [elapsed]) }
                return
            }
            after(0.005, poll)
        }
        poll()
    }

    private func benchOnboarding(page: Int, seconds: Double, advanceAt: Double?) {
        if let advanceAt { after(advanceAt) { self.onAdvanceOnboarding?() } }
        guard let window = onShowOnboarding?(page), let screen = window.screen else { return finish("no window") }
        let f = window.frame
        // screencapture -R wants top-left origin points.
        emit("onboarding frame \(Int(f.minX)),\(Int(screen.frame.maxY - f.maxY)),\(Int(f.width)),\(Int(f.height)) window \(window.windowNumber)")
        after(seconds) { self.finish() }
    }

    private func benchOpen(count: Int, iteration: Int = 0) {
        if iteration == 0 { controller.metrics.reset() }
        guard iteration < count else {
            emit("open (trigger -> key, field focused, first frame flushed): \(controller.metrics.stats[.open] ?? LatencyStats())")
            return finish()
        }
        controller.show()
        after(0.12) {
            self.controller.hide(restoreFocus: false)
            self.after(0.08) { self.benchOpen(count: count, iteration: iteration + 1) }
        }
    }

    private func benchTyping() {
        let words = ["pritunl", "print centre", "visual studio", "terminal", "xcode", "safari", "zzz", ":heart", ":thumbs up", ":fire"]
        var steps: [String] = []
        for _ in 0..<3 {
            for word in words {
                steps.append(contentsOf: (1...word.count).map { String(word.prefix($0)) })
            }
        }
        controller.show()
        controller.metrics.reset()
        func step(_ i: Int) {
            guard i < steps.count else {
                emit("keystroke (query set -> results rendered and displayed): \(controller.metrics.stats[.keystroke] ?? LatencyStats())")
                return finish()
            }
            controller.type(steps[i])
            after(0.03) { step(i + 1) }
        }
        step(0)
    }

    /// Each run builds a bundle in `staging`, then renames it into the first watched root.
    private func benchInstall(staging: String) {
        guard let root = catalog.roots.first?.path else { return finish("no root") }
        var openStats = LatencyStats(), freshStats = LatencyStats(), watcherStats = LatencyStats()
        let runs = Int(args.dropFirst().first ?? "") ?? 20

        func install(_ name: String) -> TimeInterval {
            let staged = (staging as NSString).appendingPathComponent("\(name).app")
            try? FileManager.default.removeItem(atPath: staged)
            Bench.makeFixtureBundle(at: staged, name: name)
            try? FileManager.default.moveItem(atPath: staged, toPath: (root as NSString).appendingPathComponent("\(name).app"))
            return ProcessInfo.processInfo.systemUptime
        }

        func firstName() -> String? {
            if case .app(let result)? = controller.model.items.first { return result.record.displayName }
            return nil
        }

        func run(_ i: Int) {
            guard i < runs * 2 else {
                emit("install -> visible, panel open with the query typed: \(openStats)")
                emit("install -> visible, panel opened and query typed right after install: \(freshStats)")
                emit("install -> FSEvents callback: \(watcherStats)")
                return finish()
            }
            let name = "Benchfixture\(i)"
            let query = "benchfixture\(i)"
            if i.isMultiple(of: 2) {
                controller.show()
                controller.type(query)
                var installedAt: TimeInterval = 0
                catalogWaiters.append { change in
                    // The catalog change has already re-run the live query and redrawn the rows.
                    let now = ProcessInfo.processInfo.systemUptime
                    if firstName() == name {
                        openStats.add((now - installedAt) * 1000)
                        if let received = change.eventReceivedAt { watcherStats.add((received - installedAt) * 1000) }
                    } else {
                        self.emit("run \(i): not visible after first change")
                    }
                    self.controller.hide(restoreFocus: false)
                    self.after(0.1) { run(i + 1) }
                }
                installedAt = install(name)
            } else {
                controller.hide(restoreFocus: false)
                let installedAt = install(name)
                controller.show()
                controller.type(query)
                func poll() {
                    if firstName() == name {
                        freshStats.add((ProcessInfo.processInfo.systemUptime - installedAt) * 1000)
                        controller.hide(restoreFocus: false)
                        after(0.1) { run(i + 1) }
                    } else {
                        DispatchQueue.main.async(execute: poll)
                    }
                }
                poll()
            }
        }
        run(0)
    }

    private func benchSelect(query: String, times: Int, iteration: Int = 0) {
        guard iteration < times else { return after(1.5) { self.finish() } }
        controller.show()
        controller.type(query)
        if case .app(let result)? = controller.model.selectedItem {
            emit("select \(query) -> \(result.record.displayName)")
        }
        controller.activate(index: controller.model.selectedIndex)
        after(1.2) { self.benchSelect(query: query, times: times, iteration: iteration + 1) }
    }

    private func benchQuery(_ queries: [String]) {
        controller.show(activate: false)
        for query in queries {
            controller.type(query)
            let names = controller.model.items.prefix(3).compactMap { item -> String? in
                switch item {
                case .answer(let answer): return "= \(answer.title)"
                case .app(let result): return result.record.displayName
                case .emoji(let result): return result.entry.emoji
                case .command(let result): return "[\(result.command.name)]"
                case .web(let result): return result.title
                case .file(let result): return "file:\(result.hit.name)"
                case .action(let action): return action.title
                case .workflow(let result): return "wf:\(result.title)"
                }
            }
            emit("query \(query) -> \(names.joined(separator: ", "))")
        }
        controller.hide(restoreFocus: false)
        finish()
    }

    /// Opens the panel with a query and keeps it up, printing its frame in screen
    /// coordinates (top-left origin) for `screencapture -R`.
    /// `state` is "actions" to list the selection's actions or "armed" to arm it.
    private func benchHold(query: String, seconds: TimeInterval, down: Int, state: String) {
        controller.show(activate: false)
        controller.type(query)
        if down > 0 { controller.model.moveSelection(by: down) }
        if state == "actions", let item = controller.model.selectedItem {
            controller.model.showActions(ItemAction.actions(for: item, isRunning: true))
        }
        if state == "armed", let item = controller.model.selectedItem {
            controller.model.perform(item) { _ in }
        }
        if state == "run" {
            controller.activate(index: controller.model.selectedIndex)
        }
        if let modifier = WorkflowModifier(rawValue: state) {
            controller.model.setHeldModifier(modifier)
        }
        if state == "quicklook" {
            controller.toggleQuickLook()
            after(0.6) { self.emit("preview window \(QLPreviewPanel.shared().windowNumber)") }
        }
        after(0.4) {
            let frame = self.controller.panel.frame
            let primaryHeight = NSScreen.screens[0].frame.height
            self.emit("frame \(Int(frame.minX - 40)),\(Int(primaryHeight - frame.maxY - 40)),\(Int(frame.width + 80)),\(Int(frame.height + 80)) window \(self.controller.panel.windowNumber)")
            self.after(seconds) {
                self.controller.hide(restoreFocus: false)
                self.finish()
            }
        }
    }

    private func benchMotion() {
        for reduce in [false, true] {
            controller.reduceMotionOverride = reduce
            controller.show()
            emit("reduceMotion=\(reduce) slide=\(controller.lastAnimationUsedMotion) keyOnFirstFrame=\(controller.panel.isKeyWindow)")
            controller.hide(restoreFocus: false)
        }
        controller.reduceMotionOverride = nil
        finish()
    }

    // MARK: - Helpers

    static func makeFixtureBundle(at path: String, name: String) {
        let macOS = (path as NSString).appendingPathComponent("Contents/MacOS")
        try? FileManager.default.createDirectory(atPath: macOS, withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleExecutable": name, "CFBundleIdentifier": "test.latch.\(name.lowercased())",
            "CFBundleName": name, "CFBundlePackageType": "APPL",
        ]
        let data = try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        FileManager.default.createFile(atPath: (path as NSString).appendingPathComponent("Contents/Info.plist"), contents: data)
        try? FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: (macOS as NSString).appendingPathComponent(name))
    }

    private func emit(_ line: String) {
        FileHandle.standardOutput.write(Data("BENCH \(line)\n".utf8))
    }

    private func finish(_ error: String? = nil) {
        if let error { emit("error: \(error)") }
        after(0.2) { NSApp.terminate(nil) }
    }

    private func after(_ seconds: TimeInterval, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
