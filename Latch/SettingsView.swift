import AppKit
import LatchCore
import ServiceManagement
import SwiftUI

final class SettingsModel: ObservableObject {
    @Published var shortcut: Shortcut
    @Published var shortcutError: String?
    @Published var aliases: [Alias]
    @Published var apps: [AppRecord] = []
    @Published var launchAtLogin: Bool
    @Published var launchAtLoginError: String?
    @Published var pasteAccess: Bool
    @Published var webSearches: [WebSearch] = []
    @Published var widgets: [WidgetConfig] = [] {
        didSet { scheduleWidgetCommit() }
    }
    var onWidgetsChange: (([WidgetConfig]) -> Void)?
    var onWidgetKeyChange: ((UUID) -> Void)?
    private var widgetCommit: DispatchWorkItem?
    private var keyRefresh: [UUID: DispatchWorkItem] = [:]
    @Published var blockedBySpotlight = false
    @Published var widgetSnapshots: [UUID: WidgetSnapshot] = [:]
    var onShowTour: (() -> Void)?
    @Published var accent = Accent.current {
        didSet { UserDefaults.standard.set(accent.rawValue, forKey: Accent.defaultsKey) }
    }
    @Published var compact = UserDefaults.standard.bool(forKey: LauncherController.compactKey) {
        didSet { UserDefaults.standard.set(compact, forKey: LauncherController.compactKey) }
    }
    @Published var followsActiveWindow = UserDefaults.standard.bool(forKey: ActiveScreen.followsWindowKey) {
        didSet { UserDefaults.standard.set(followsActiveWindow, forKey: ActiveScreen.followsWindowKey) }
    }

    struct OutputRow: Identifiable, Equatable {
        let uid: String
        let name: String
        let isHidden: Bool
        let isConnected: Bool
        var id: String { uid }
    }
    @Published var audioOutputs: [OutputRow] = []
    var onOutputHidden: ((OutputRow, Bool) -> Void)?

    @Published var workflows: [Workflow] = []
    @Published var brokenWorkflows: [WorkflowLibrary.Broken] = []
    @Published var requestedPage: SettingsPage?
    var onWorkflowEnabled: ((String, Bool) -> Void)?
    var onWorkflowVariable: ((String, String, String) -> Void)?
    var onWorkflowExport: ((String) -> Void)?
    var onWorkflowRemove: ((String) -> Void)?
    var onWorkflowImport: (() -> Void)?
    var onOpenWorkflowsFolder: (() -> Void)?

    var onShortcutChange: ((Shortcut) -> Bool)?
    var onRecordingChange: ((Bool) -> Void)?
    var onAliasesChange: (([Alias]) -> Void)?
    var onResetUsage: (() -> Void)?
    var onRequestPasteAccess: (() -> Void)?
    var onWebSearchesChange: (([WebSearch]) -> Void)?

    init(shortcut: Shortcut, aliases: [Alias]) {
        self.shortcut = shortcut
        self.aliases = aliases
        launchAtLogin = SMAppService.mainApp.status == .enabled
        pasteAccess = AXIsProcessTrusted()
        blockedBySpotlight = shortcut.isBlockedBySpotlight
    }

    /// Typing a city or URL would otherwise fetch on every keystroke.
    private func scheduleWidgetCommit() {
        widgetCommit?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            onWidgetsChange?(widgets)
        }
        widgetCommit = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    func widgetKey(_ id: UUID) -> String { WidgetSecrets.read(id) ?? "" }

    func setWidgetKey(_ key: String, for id: UUID) {
        WidgetSecrets.write(key, for: id)
        objectWillChange.send()
        keyRefresh[id]?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.onWidgetKeyChange?(id) }
        keyRefresh[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    func addWidget(_ config: WidgetConfig) {
        guard widgets.count < WidgetConfig.maxCount else { return }
        widgets.append(config)
    }

    func moveWidget(_ id: UUID, by offset: Int) {
        guard let index = widgets.firstIndex(where: { $0.id == id }), widgets.indices.contains(index + offset) else { return }
        widgets.swapAt(index, index + offset)
    }

    func removeWidget(_ id: UUID) {
        WidgetSecrets.delete(id)
        widgets.removeAll { $0.id == id }
    }

    func refreshSpotlightConflict() {
        blockedBySpotlight = shortcut.isBlockedBySpotlight
    }

    func openKeyboardShortcuts() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
    }

    func setShortcut(_ new: Shortcut) {
        if onShortcutChange?(new) == true {
            shortcut = new
            shortcutError = nil
            refreshSpotlightConflict()
        } else {
            shortcutError = "\(new.displayString) is in use by macOS or another app. Choose another."
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = error.localizedDescription
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func refreshPasteAccess() {
        pasteAccess = AXIsProcessTrusted()
    }

    func commitAliases() {
        onAliasesChange?(aliases)
    }
}

struct SpotlightConflict: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Spotlight also uses ⌘Space. Turn off \"Show Spotlight search\" in Keyboard Shortcuts > Spotlight, or choose another shortcut.")
                .font(.system(size: 12.5))
                .foregroundStyle(Color(Aura.orange))
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Keyboard Shortcuts…", action: model.openKeyboardShortcuts)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(Aura.orange).opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(Aura.orange).opacity(0.25), lineWidth: 1))
    }
}

/// Click, then press the new combination. Escape cancels.
struct ShortcutRecorder: NSViewRepresentable {
    let shortcut: Shortcut
    var accent: NSColor = Aura.purple
    let onChange: (Shortcut) -> Void
    let onRecordingChange: (Bool) -> Void

    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton()
        button.onChange = onChange
        button.onRecordingChange = onRecordingChange
        button.accent = accent
        button.shortcut = shortcut
        return button
    }

    func updateNSView(_ button: RecorderButton, context: Context) {
        button.onChange = onChange
        button.onRecordingChange = onRecordingChange
        button.accent = accent
        button.shortcut = shortcut
    }

    final class RecorderButton: NSButton {
        var onChange: ((Shortcut) -> Void)?
        var onRecordingChange: ((Bool) -> Void)?
        var shortcut: Shortcut? { didSet { refreshTitle() } }
        var accent: NSColor = Aura.purple { didSet { refreshTitle() } }
        private var monitor: Any?

        init() {
            super.init(frame: .zero)
            isBordered = false
            wantsLayer = true
            layer?.cornerRadius = 8
            layer?.borderWidth = 1
            target = self
            action = #selector(toggleRecording)
            refreshTitle()
        }

        required init?(coder: NSCoder) { fatalError() }

        private var isRecording: Bool { monitor != nil }

        private func refreshTitle() {
            let text = isRecording ? "Type shortcut" : (shortcut?.displayString ?? "")
            attributedTitle = NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .medium),
                .foregroundColor: isRecording ? accent : Aura.white,
            ])
            layer?.backgroundColor = Aura.white.withAlphaComponent(isRecording ? 0.08 : 0.05).cgColor
            layer?.borderColor = (isRecording ? accent : Aura.white.withAlphaComponent(0.1)).cgColor
            setAccessibilityLabel(isRecording ? "Recording shortcut" : "Shortcut \(text)")
        }

        @objc private func toggleRecording() {
            isRecording ? stop() : start()
        }

        private func start() {
            onRecordingChange?(true)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                if event.keyCode == 53 { // Escape
                    self.stop()
                } else if let shortcut = Shortcut(event: event) {
                    self.stop()
                    self.onChange?(shortcut)
                } else {
                    NSSound.beep()
                }
                return nil
            }
            refreshTitle()
        }

        private func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            onRecordingChange?(false)
            refreshTitle()
        }
    }
}

