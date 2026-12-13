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
    @Published var blockedBySpotlight = false
    @Published var accent = Accent.current {
        didSet { UserDefaults.standard.set(accent.rawValue, forKey: Accent.defaultsKey) }
    }
    @Published var compact = UserDefaults.standard.bool(forKey: LauncherController.compactKey) {
        didSet { UserDefaults.standard.set(compact, forKey: LauncherController.compactKey) }
    }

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

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Shortcut") {
                    ShortcutRecorder(shortcut: model.shortcut,
                                     onChange: model.setShortcut,
                                     onRecordingChange: { model.onRecordingChange?($0) })
                        .frame(width: 140, height: 24)
                }
                if let error = model.shortcutError {
                    Text(error).foregroundStyle(.red).font(.callout)
                }
                if model.blockedBySpotlight {
                    SpotlightConflict(model: model)
                }
                Picker("Panel width", selection: $model.compact) {
                    Text("Standard").tag(false)
                    Text("Compact").tag(true)
                }
                .pickerStyle(.segmented)
                LabeledContent("Accent") {
                    HStack(spacing: 10) {
                        ForEach(Accent.allCases) { accent in
                            Button { model.accent = accent } label: {
                                Circle()
                                    .fill(Color(accent.color))
                                    .frame(width: 16, height: 16)
                                    .padding(3)
                                    .overlay(Circle().strokeBorder(Color.auraWhite.opacity(model.accent == accent ? 0.9 : 0), lineWidth: 1.5))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(accent.name)
                            .accessibilityAddTraits(model.accent == accent ? .isSelected : [])
                        }
                    }
                }
                Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: model.setLaunchAtLogin))
                if let error = model.launchAtLoginError {
                    Text(error).foregroundStyle(.red).font(.callout)
                }
            }

            Section("Aliases") {
                ForEach($model.aliases) { $alias in
                    HStack {
                        TextField("Alias", text: $alias.text)
                            .labelsHidden()
                            .frame(width: 120)
                        Picker("App", selection: $alias.key) {
                            ForEach(model.apps, id: \.path) { app in
                                Text(app.displayName).tag(app.key)
                            }
                        }
                        .labelsHidden()
                        Button {
                            model.aliases.removeAll { $0.id == alias.id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove alias")
                    }
                }
                Button("Add Alias") {
                    model.aliases.append(Alias(text: "", key: model.apps.first?.key ?? ""))
                }
            }
            .onChange(of: model.aliases) { model.commitAliases() }

            Section("Web Searches") {
                ForEach($model.webSearches) { $search in
                    HStack {
                        TextField("Keyword", text: $search.keyword)
                            .labelsHidden()
                            .frame(width: 56)
                        TextField("Name", text: $search.name)
                            .labelsHidden()
                            .frame(width: 96)
                        TextField("URL", text: $search.url)
                            .labelsHidden()
                        Toggle("Fallback", isOn: $search.isFallback)
                            .toggleStyle(.checkbox)
                            .help("Offered when nothing else matches")
                        Button {
                            model.webSearches.removeAll { $0.id == search.id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove search")
                    }
                }
                Button("Add Search") {
                    model.webSearches.append(WebSearch(keyword: "", name: "", url: "https://example.com/?q={query}"))
                }
                Text("Type the keyword, a space and your search. {query} in the URL is replaced with it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .onChange(of: model.webSearches) { model.onWebSearchesChange?(model.webSearches) }

            Section("Emoji") {
                if model.pasteAccess {
                    LabeledContent("Paste into apps", value: "Allowed")
                } else {
                    LabeledContent("Paste into apps") {
                        Button("Allow in Accessibility…") { model.onRequestPasteAccess?() }
                    }
                    Text("Without Accessibility access, a chosen emoji is copied for you to paste.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Button("Reset Usage History…", role: .destructive) { confirmReset = true }
                    .confirmationDialog("Reset usage history?", isPresented: $confirmReset) {
                        Button("Reset", role: .destructive) { model.onResetUsage?() }
                    } message: {
                        Text("Latch forgets which apps and emoji you use most. This cannot be undone.")
                    }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Color.auraBlack)
        .tint(Color(model.accent.color))
        .preferredColorScheme(.dark)
        .frame(width: 600)
        .fixedSize(horizontal: false, vertical: true)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshPasteAccess()
            model.refreshSpotlightConflict()
        }
    }
}

struct SpotlightConflict: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(spacing: 8) {
            Text("Spotlight also uses ⌘Space. Turn off \"Show Spotlight search\" in Keyboard Shortcuts > Spotlight, or choose another shortcut.")
                .font(.callout)
                .foregroundStyle(Color(Aura.orange))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Keyboard Shortcuts…", action: model.openKeyboardShortcuts)
        }
    }
}

/// Click, then press the new combination. Escape cancels.
struct ShortcutRecorder: NSViewRepresentable {
    let shortcut: Shortcut
    let onChange: (Shortcut) -> Void
    let onRecordingChange: (Bool) -> Void

    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton()
        button.onChange = onChange
        button.onRecordingChange = onRecordingChange
        button.shortcut = shortcut
        return button
    }

    func updateNSView(_ button: RecorderButton, context: Context) {
        button.onChange = onChange
        button.onRecordingChange = onRecordingChange
        button.shortcut = shortcut
    }

    final class RecorderButton: NSButton {
        var onChange: ((Shortcut) -> Void)?
        var onRecordingChange: ((Bool) -> Void)?
        var shortcut: Shortcut? { didSet { refreshTitle() } }
        private var monitor: Any?

        init() {
            super.init(frame: .zero)
            bezelStyle = .rounded
            target = self
            action = #selector(toggleRecording)
            refreshTitle()
        }

        required init?(coder: NSCoder) { fatalError() }

        private var isRecording: Bool { monitor != nil }

        private func refreshTitle() {
            title = isRecording ? "Type shortcut" : (shortcut?.displayString ?? "")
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
