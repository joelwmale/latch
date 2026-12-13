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

            Section("Widgets") {
                ForEach($model.widgets) { $widget in
                    WidgetEditor(widget: $widget, model: model)
                }
                Menu("Add Widget") {
                    Button("Weather") { model.addWidget(.weather(city: "")) }
                    Button("GitHub Activity") { model.addWidget(.gitActivity()) }
                    Button("Pulsewise") { model.addWidget(.pulsewise()) }
                    Button("Custom…") { model.addWidget(WidgetConfig(kind: .custom, name: "Custom")) }
                }
                .fixedSize()
                .disabled(model.widgets.count >= WidgetConfig.maxCount)
                Text("Shown above suggestions when the search is empty, up to \(WidgetConfig.maxCount).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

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

struct WidgetEditor: View {
    @Binding var widget: WidgetConfig
    @ObservedObject var model: SettingsModel

    private var key: Binding<String> {
        Binding(get: { model.widgetKey(widget.id) }, set: { model.setWidgetKey($0, for: widget.id) })
    }

    var body: some View {
        switch widget.kind {
        case .weather:
            row("Weather") {
                TextField("City", text: $widget.city, prompt: Text("City"))
                    .labelsHidden()
                    .frame(width: 200)
            }
        case .gitActivity:
            row("GitHub activity") {
                SecureField("Token", text: key, prompt: Text("Token, or your gh login"))
                    .labelsHidden()
                    .frame(width: 200)
            }
        case .custom:
            DisclosureGroup {
                TextField("Name", text: $widget.name)
                TextField("URL", text: $widget.url, prompt: Text("https://example.com/api/status"))
                HStack {
                    TextField("Key header", text: $widget.keyHeader)
                    TextField("Key prefix", text: $widget.keyPrefix)
                        .frame(width: 140)
                }
                SecureField("API key", text: key)
                TextField("Value", text: $widget.valueTemplate, prompt: Text("{data.up}/{data.total} up"))
                TextField("Detail", text: $widget.detailTemplate, prompt: Text("{data.headline}"))
                TextField("Status", text: $widget.statusTemplate, prompt: Text("{data.state}"))
                HStack {
                    TextField("Green when", text: $widget.okValue, prompt: Text("ok"))
                    TextField("Amber when", text: $widget.warnValue, prompt: Text("warning"))
                }
                TextField("Opens", text: $widget.openURL, prompt: Text("{data.dashboard_url}"))
                Stepper("Refresh every \(widget.refreshMinutes) min", value: $widget.refreshMinutes, in: 1...120)
                Text("{path} reads a JSON value, such as {data.sites.0.name}. {count:data.sites} counts a list, and {count:data.sites[online=true]} counts matching items. The key is kept in your Keychain.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } label: {
                HStack {
                    Text(widget.name.isEmpty ? "Custom" : widget.name)
                    Spacer()
                    removeButton
                }
            }
        }
    }

    private func row(_ title: String, @ViewBuilder field: () -> some View) -> some View {
        HStack {
            Text(title)
            Spacer()
            field()
            removeButton
        }
    }

    private var removeButton: some View {
        Button { model.removeWidget(widget.id) } label: { Image(systemName: "minus.circle") }
            .buttonStyle(.borderless)
            .accessibilityLabel("Remove \(widget.name)")
    }
}
