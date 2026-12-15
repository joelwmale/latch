import AppKit
import LatchCore
import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, search, widgets, workflows, permissions

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .search: "magnifyingglass"
        case .widgets: "square.grid.2x2"
        case .workflows: "point.3.connected.trianglepath.dotted"
        case .permissions: "lock.shield"
        }
    }
}

private enum Palette {
    static let background = Color(Aura.black)
    static let sidebar = Color(NSColor(hex: 0x100F15))
    static let card = Color.white.opacity(0.035)
    static let stroke = Color.white.opacity(0.07)
    static let field = Color.white.opacity(0.05)
    static let text = Color(Aura.white)
    static let muted = Color(Aura.white).opacity(0.5)
    static let green = Color(Aura.green)
    static let orange = Color(Aura.orange)
    static let red = Color(Aura.red)
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @State private var page = SettingsView.initialPage
    static var initialPage: SettingsPage = .general

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(model: model, page: $page)
                .frame(width: 220)
            Rectangle().fill(Palette.stroke).frame(width: 1)
            VStack(spacing: 0) {
                header
                Rectangle().fill(Palette.stroke).frame(height: 1)
                ScrollView {
                    content
                        .padding(28)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(Palette.background)
        }
        .frame(minWidth: 860, minHeight: 620)
        .ignoresSafeArea()
        .tint(Color(model.accent.color))
        .preferredColorScheme(.dark)
        .onChange(of: model.requestedPage) { _, requested in
            if let requested { page = requested }
            model.requestedPage = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshPasteAccess()
            model.refreshSpotlightConflict()
        }
    }

    private var header: some View {
        HStack {
            Text(page.title)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Palette.text)
            Spacer()
            if page == .widgets {
                AddWidgetMenu(model: model)
            }
            if page == .workflows {
                HStack(spacing: 10) {
                    Button("Open Folder") { model.onOpenWorkflowsFolder?() }
                        .buttonStyle(QuietButtonStyle())
                    Button {
                        model.onWorkflowImport?()
                    } label: {
                        Label("Import", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(ProminentButtonStyle(accent: Color(model.accent.color)))
                }
            }
        }
        .padding(.horizontal, 28)
        .frame(height: 64)
        .padding(.top, 8)
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .general: GeneralPage(model: model)
        case .search: SearchPage(model: model)
        case .widgets: WidgetsPage(model: model)
        case .workflows: WorkflowsPage(model: model)
        case .permissions: PermissionsPage(model: model)
        }
    }
}

// MARK: - Sidebar

private struct Sidebar: View {
    @ObservedObject var model: SettingsModel
    @Binding var page: SettingsPage

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("Latch")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(Palette.text)
                        Pill(text: "v\(version)", color: Palette.muted, monospaced: true)
                    }
                    Text(model.shortcut.displayString)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Palette.muted)
                        .accessibilityLabel("Shortcut \(model.shortcut.displayString)")
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 20)

            ForEach(SettingsPage.allCases) { item in
                SidebarItem(page: item, selected: page == item, badge: badge(for: item), accent: Color(model.accent.color)) {
                    page = item
                }
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.top, 52)
        .padding(.bottom, 16)
        .background(Palette.sidebar)
    }

    private func badge(for page: SettingsPage) -> (String, Color)? {
        switch page {
        case .permissions: model.pasteAccess ? nil : ("1", Palette.orange)
        case .widgets: model.widgetSnapshots.values.contains { $0.error != nil } ? ("!", Palette.orange) : nil
        case .general: model.blockedBySpotlight ? ("!", Palette.orange) : nil
        case .workflows: model.brokenWorkflows.isEmpty ? nil : ("!", Palette.orange)
        case .search: nil
        }
    }
}

private struct SidebarItem: View {
    let page: SettingsPage
    let selected: Bool
    let badge: (String, Color)?
    let accent: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: page.symbol)
                    .font(.system(size: 14))
                    .frame(width: 20)
                    .foregroundStyle(selected ? accent : Palette.muted)
                Text(page.title)
                    .font(.system(size: 14, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Palette.text : Palette.text.opacity(0.8))
                Spacer()
                if let badge {
                    Pill(text: badge.0, color: badge.1)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(selected ? accent.opacity(0.16) : (hovering ? Color.white.opacity(0.04) : .clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(selected ? accent.opacity(0.45) : .clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Pages

private struct GeneralPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Card(title: "Shortcut") {
                CardRow("Open Latch") {
                    ShortcutRecorder(shortcut: model.shortcut, accent: model.accent.color,
                                     onChange: model.setShortcut,
                                     onRecordingChange: { model.onRecordingChange?($0) })
                        .frame(width: 150, height: 30)
                }
                if let error = model.shortcutError {
                    Notice(text: error, color: Palette.red)
                }
                if model.blockedBySpotlight {
                    SpotlightConflict(model: model)
                }
            }
            Card(title: "Appearance") {
                CardRow("Panel width") {
                    Segmented(options: [(false, "Standard"), (true, "Compact")], selection: $model.compact,
                              accent: Color(model.accent.color))
                }
                RowDivider()
                CardRow("Show on") {
                    Segmented(options: [(false, "Mouse screen"), (true, "Active window")], selection: $model.followsActiveWindow,
                              accent: Color(model.accent.color))
                }
                RowDivider()
                CardRow("Accent") {
                    HStack(spacing: 10) {
                        ForEach(Accent.allCases) { accent in
                            Button { model.accent = accent } label: {
                                Circle()
                                    .fill(Color(accent.color))
                                    .frame(width: 18, height: 18)
                                    .padding(3)
                                    .overlay(Circle().strokeBorder(Palette.text.opacity(model.accent == accent ? 0.9 : 0), lineWidth: 1.5))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(accent.name)
                            .accessibilityAddTraits(model.accent == accent ? .isSelected : [])
                        }
                    }
                }
            }
            Card(title: "Startup") {
                CardRow("Launch at login") {
                    Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: model.setLaunchAtLogin))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                if let error = model.launchAtLoginError {
                    Notice(text: error, color: Palette.red)
                }
                RowDivider()
                CardRow("Welcome tour") {
                    Button("Show") { model.onShowTour?() }
                        .buttonStyle(QuietButtonStyle())
                }
            }
        }
    }
}

private struct SearchPage: View {
    @ObservedObject var model: SettingsModel
    @State private var confirmReset = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Card(title: "Aliases", trailing: {
                Button {
                    model.aliases.append(Alias(text: "", key: model.apps.first?.key ?? ""))
                } label: { Label("Add", systemImage: "plus") }
                    .buttonStyle(QuietButtonStyle())
            }) {
                if model.aliases.isEmpty {
                    Text("None yet").font(.system(size: 13)).foregroundStyle(Palette.muted)
                } else {
                    TableHeader(columns: [("ALIAS", 140), ("APP", nil)])
                    ForEach($model.aliases) { $alias in
                        HStack(spacing: 12) {
                            AuraTextField(placeholder: "Alias", text: $alias.text, monospaced: true)
                                .frame(width: 140)
                            Picker("App", selection: $alias.key) {
                                ForEach(model.apps, id: \.path) { app in
                                    Text(app.displayName).tag(app.key)
                                }
                            }
                            .labelsHidden()
                            RemoveButton(label: "Remove alias") { model.aliases.removeAll { $0.id == alias.id } }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .onChange(of: model.aliases) { model.commitAliases() }

            Card(title: "Sound outputs", subtitle: "Typing \"sound\" switches to any output switched on here.") {
                if model.audioOutputs.isEmpty {
                    Text("No outputs found").font(.system(size: 13)).foregroundStyle(Palette.muted)
                }
                ForEach(Array(model.audioOutputs.enumerated()), id: \.element.id) { index, output in
                    if index > 0 { RowDivider() }
                    CardRow(output.isConnected ? output.name : "\(output.name) (not connected)") {
                        Toggle(output.name, isOn: Binding(get: { !output.isHidden },
                                                          set: { model.onOutputHidden?(output, !$0) }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                }
            }

            Card(title: "Web searches",
                 subtitle: "Type the keyword, a space and your search. {query} in the URL is replaced with it.",
                 trailing: {
                     Button {
                         model.webSearches.append(WebSearch(keyword: "", name: "", url: "https://example.com/?q={query}"))
                     } label: { Label("Add", systemImage: "plus") }
                         .buttonStyle(QuietButtonStyle())
                 }) {
                TableHeader(columns: [("KEYWORD", 72), ("NAME", 110), ("URL", nil), ("FALLBACK", 64)])
                ForEach($model.webSearches) { $search in
                    HStack(spacing: 12) {
                        AuraTextField(placeholder: "g", text: $search.keyword, monospaced: true).frame(width: 72)
                        AuraTextField(placeholder: "Name", text: $search.name).frame(width: 110)
                        AuraTextField(placeholder: "https://", text: $search.url, monospaced: true)
                        Toggle("Fallback", isOn: $search.isFallback)
                            .labelsHidden()
                            .toggleStyle(.checkbox)
                            .frame(width: 64)
                            .help("Offered when nothing else matches")
                        RemoveButton(label: "Remove search") { model.webSearches.removeAll { $0.id == search.id } }
                    }
                    .padding(.vertical, 3)
                }
            }
            .onChange(of: model.webSearches) { model.onWebSearchesChange?(model.webSearches) }

            Card(title: "History",
                 subtitle: "Latch learns which apps and emoji you use and what you pick for each search. It stays on this Mac.") {
                CardRow("Usage history") {
                    Button("Reset…") { confirmReset = true }
                        .buttonStyle(QuietButtonStyle(destructive: true))
                        .confirmationDialog("Reset usage history?", isPresented: $confirmReset) {
                            Button("Reset", role: .destructive) { model.onResetUsage?() }
                        } message: {
                            Text("Latch forgets which apps and emoji you use most. This cannot be undone.")
                        }
                }
            }
        }
    }
}

private struct WidgetsPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if model.widgets.isEmpty {
                Card(title: "No widgets") {
                    Text("Up to \(WidgetConfig.maxCount) tiles show above the suggestions while the search is empty.")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.muted)
                }
            }
            ForEach($model.widgets) { $widget in
                WidgetCard(widget: $widget, model: model, snapshot: model.widgetSnapshots[widget.id])
            }
            .animation(.easeOut(duration: 0.2), value: model.widgets.map(\.id))
        }
    }
}

private struct WorkflowsPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if model.workflows.isEmpty && model.brokenWorkflows.isEmpty {
                Card(title: "No workflows") {
                    Text("Import a .latchworkflow file, or put a folder with a workflow.json in the workflows folder.")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.muted)
                }
            }
            ForEach(model.workflows, id: \.id) { workflow in
                WorkflowCard(workflow: workflow, model: model)
            }
            ForEach(model.brokenWorkflows, id: \.folder) { broken in
                Card(title: broken.name ?? broken.folder.lastPathComponent, trailing: {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([broken.folder]) }
                        .buttonStyle(QuietButtonStyle())
                }) {
                    Notice(text: broken.problems.joined(separator: "\n"), color: Palette.orange)
                }
            }
        }
    }
}

private struct WorkflowCard: View {
    let workflow: Workflow
    @ObservedObject var model: SettingsModel
    @State private var confirmingRemove = false

    private var keywords: [String] {
        workflow.manifest.nodes.filter(\.isTrigger).compactMap(\.keyword)
    }

    private var enabled: Binding<Bool> {
        Binding(get: { workflow.isEnabled }, set: { model.onWorkflowEnabled?(workflow.id, $0) })
    }

    var body: some View {
        Card(title: workflow.name, subtitle: workflow.manifest.description, trailing: {
            Toggle("", isOn: enabled)
                .toggleStyle(.switch)
                .labelsHidden()
                .accessibilityLabel("Turn on \(workflow.name)")
        }) {
            HStack(spacing: 6) {
                ForEach(keywords, id: \.self) { Pill(text: $0, color: Palette.text.opacity(0.75), monospaced: true) }
            }
            if !workflow.isEnabled {
                Notice(text: "Turning it on lets its scripts run on your Mac with your permissions. Check them first if someone sent it to you.",
                       color: Palette.orange)
            }
            ForEach(workflow.manifest.secrets ?? [], id: \.key) { secret in
                FieldRow(secret.label ?? secret.key, labelWidth: 150) {
                    SecretField(workflowID: workflow.id, key: secret.key)
                }
            }
            ForEach((workflow.manifest.variables ?? [:]).keys.sorted(), id: \.self) { name in
                FieldRow(name, labelWidth: 150) {
                    VariableField(value: workflow.variables[name] ?? "") { model.onWorkflowVariable?(workflow.id, name, $0) }
                }
            }
            HStack(spacing: 10) {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([workflow.folder]) }
                Button("Export…") { model.onWorkflowExport?(workflow.id) }
                Spacer()
                Button("Remove…") { confirmingRemove = true }
            }
            .buttonStyle(QuietButtonStyle())
            .padding(.top, 2)
        }
        .confirmationDialog("Remove \(workflow.name)?", isPresented: $confirmingRemove) {
            Button("Move to Trash", role: .destructive) { model.onWorkflowRemove?(workflow.id) }
        } message: {
            Text("Its folder goes to the Trash. Its secrets stay in your Keychain.")
        }
    }
}

/// A Keychain-backed field: saved when you press Return or leave it.
private struct SecretField: View {
    let workflowID: String
    let key: String
    @State private var value = ""
    @State private var loaded = false

    var body: some View {
        SecureField("Not set", text: $value)
            .textFieldStyle(.plain)
            .font(.system(size: 13, design: .monospaced))
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 7).fill(Palette.field))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Palette.stroke, lineWidth: 1))
            .onAppear {
                guard !loaded else { return }
                value = WorkflowSecrets.read(key, workflow: workflowID) ?? ""
                loaded = true
            }
            .onSubmit(save)
            .onDisappear(perform: save)
            .onChange(of: value) { _, _ in save() }
    }

    private func save() {
        guard loaded else { return }
        WorkflowSecrets.write(value.trimmingCharacters(in: .whitespacesAndNewlines), key: key, workflow: workflowID)
    }
}

private struct VariableField: View {
    let value: String
    let onCommit: (String) -> Void
    @State private var text = ""

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 7).fill(Palette.field))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Palette.stroke, lineWidth: 1))
            .onAppear { text = value }
            .onSubmit { onCommit(text) }
            .onDisappear { if text != value { onCommit(text) } }
    }
}

private struct PermissionsPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Card(title: "Accessibility",
                 subtitle: "Lets Latch paste emoji into the app you were using and lock the screen. Without it, emoji are copied for you to paste.") {
                CardRow("Status") {
                    HStack(spacing: 10) {
                        if model.pasteAccess {
                            Pill(text: "Allowed", color: Palette.green)
                        } else {
                            Pill(text: "Not allowed", color: Palette.orange)
                            Button("Allow…") { model.onRequestPasteAccess?() }
                                .buttonStyle(QuietButtonStyle())
                        }
                    }
                }
            }
            Card(title: "Automation",
                 subtitle: "Empty Trash asks Finder, and Toggle Dark Mode asks System Events. macOS asks you once for each.") {
                CardRow("Manage") {
                    Button("Open Automation…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
                    }
                    .buttonStyle(QuietButtonStyle())
                }
            }
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in model.refreshPasteAccess() }
    }
}

// MARK: - Widgets

private struct AddWidgetMenu: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Menu {
            Button("Weather") { model.addWidget(.weather(city: "")) }
            Button("GitHub Activity") { model.addWidget(.gitActivity()) }
            Button("Pulsewise") { model.addWidget(.pulsewise()) }
            Button("Custom…") { model.addWidget(WidgetConfig(kind: .custom, name: "Custom")) }
        } label: {
            Label("Add Widget", systemImage: "plus")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
        .buttonStyle(ProminentButtonStyle(accent: Color(model.accent.color)))
        .disabled(model.widgets.count >= WidgetConfig.maxCount)
        .help(model.widgets.count >= WidgetConfig.maxCount ? "Up to \(WidgetConfig.maxCount) widgets" : "")
    }
}

private struct WidgetCard: View {
    @Binding var widget: WidgetConfig
    @ObservedObject var model: SettingsModel
    let snapshot: WidgetSnapshot?
    @State private var expanded = false

    private var key: Binding<String> {
        Binding(get: { model.widgetKey(widget.id) }, set: { model.setWidgetKey($0, for: widget.id) })
    }

    private var symbol: String {
        switch widget.kind {
        case .weather: "cloud.sun"
        case .gitActivity: "arrow.triangle.pull"
        case .custom: "curlybraces"
        }
    }

    private var kindName: String {
        switch widget.kind {
        case .weather: "Weather"
        case .gitActivity: "GitHub activity"
        case .custom: widget.url.isEmpty ? "Custom JSON" : (URL(string: widget.url)?.host ?? "Custom JSON")
        }
    }

    var body: some View {
        Card {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 15))
                    .foregroundStyle(Color(model.accent.color))
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Palette.field))
                VStack(alignment: .leading, spacing: 2) {
                    Text(widget.name.isEmpty ? kindName : widget.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Palette.text)
                    if !widget.name.isEmpty, widget.name != kindName {
                        Text(kindName)
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.muted)
                    }
                }
                Spacer()
                status
                if widget.kind == .custom {
                    Button { expanded.toggle() } label: {
                        Image(systemName: "chevron.down")
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(QuietButtonStyle(compact: true))
                    .accessibilityLabel(expanded ? "Hide details" : "Edit")
                }
                if model.widgets.count > 1 {
                    let index = model.widgets.firstIndex { $0.id == widget.id } ?? 0
                    HStack(spacing: 2) {
                        MoveButton(symbol: "chevron.up", label: "Move \(widget.name) left", enabled: index > 0) {
                            model.moveWidget(widget.id, by: -1)
                        }
                        MoveButton(symbol: "chevron.down", label: "Move \(widget.name) right", enabled: index < model.widgets.count - 1) {
                            model.moveWidget(widget.id, by: 1)
                        }
                    }
                }
                RemoveButton(label: "Remove \(widget.name)") { model.removeWidget(widget.id) }
            }
            switch widget.kind {
            case .weather:
                RowDivider()
                CardRow("City") {
                    AuraTextField(placeholder: "Brisbane", text: $widget.city).frame(width: 240)
                }
            case .gitActivity:
                RowDivider()
                CardRow("Token") {
                    AuraSecureField(placeholder: "Uses your gh login if empty", text: key).frame(width: 240)
                }
            case .custom where expanded:
                RowDivider()
                CustomWidgetFields(widget: $widget, key: key)
            case .custom:
                EmptyView()
            }
        }
        .onAppear { expanded = widget.kind == .custom && widget.url.isEmpty }
    }

    @ViewBuilder private var status: some View {
        if let error = snapshot?.error {
            Pill(text: error, color: Palette.orange)
        } else if let snapshot, !snapshot.value.isEmpty {
            HStack(spacing: 6) {
                if snapshot.status != .none {
                    Circle()
                        .fill(snapshot.status == .ok ? Palette.green : snapshot.status == .warn ? Palette.orange : Palette.red)
                        .frame(width: 7, height: 7)
                }
                Text(snapshot.value.count > 28 ? snapshot.value.prefix(27) + "…" : snapshot.value)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.text.opacity(0.85))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }
}

private struct CustomWidgetFields: View {
    @Binding var widget: WidgetConfig
    let key: Binding<String>

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            FieldRow("Name") { AuraTextField(placeholder: "Status", text: $widget.name) }
            FieldRow("URL") { AuraTextField(placeholder: "https://example.com/api/status", text: $widget.url, monospaced: true) }
            FieldRow("Key header") {
                HStack(spacing: 8) {
                    AuraTextField(placeholder: "Authorization", text: $widget.keyHeader, monospaced: true)
                    AuraTextField(placeholder: "Bearer ", text: $widget.keyPrefix, monospaced: true).frame(width: 100)
                }
            }
            FieldRow("API key") { AuraSecureField(placeholder: "Kept in your Keychain", text: key) }
            FieldRow("Value") { AuraTextField(placeholder: "{data.up}/{data.total} up", text: $widget.valueTemplate, monospaced: true) }
            FieldRow("Detail") { AuraTextField(placeholder: "{data.headline}", text: $widget.detailTemplate, monospaced: true) }
            FieldRow("Status") {
                HStack(spacing: 8) {
                    AuraTextField(placeholder: "{data.state}", text: $widget.statusTemplate, monospaced: true)
                    AuraTextField(placeholder: "Green: ok", text: $widget.okValue, monospaced: true).frame(width: 110)
                    AuraTextField(placeholder: "Amber: warning", text: $widget.warnValue, monospaced: true).frame(width: 130)
                }
            }
            FieldRow("Badge") { AuraTextField(placeholder: "{data.sites_up}/{data.sites_total} up", text: $widget.badgeTemplate, monospaced: true) }
            FieldRow("List") { AuraTextField(placeholder: "data.signals", text: $widget.listPath, monospaced: true) }
            FieldRow("Each item") {
                HStack(spacing: 8) {
                    AuraTextField(placeholder: "{site}", text: $widget.itemTemplate, monospaced: true)
                    AuraTextField(placeholder: "{message}", text: $widget.itemDetailTemplate, monospaced: true)
                    AuraTextField(placeholder: "{severity}", text: $widget.itemStatusTemplate, monospaced: true).frame(width: 130)
                }
            }
            FieldRow("Opens") { AuraTextField(placeholder: "{data.dashboard_url}", text: $widget.openURL, monospaced: true) }
            FieldRow("Refresh") {
                Stepper("Every \(widget.refreshMinutes) min", value: $widget.refreshMinutes, in: 1...120)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.text)
            }
            Text("{path} reads a JSON value, such as {data.sites.0.name}. {count:data.sites} counts a list, and {count:data.sites[online=true]} counts matching items. A list shows up to 3 items in place of the detail; each item's templates read from the item, and its status uses the same green and amber values.")
                .font(.system(size: 12))
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 96)
        }
    }
}

// MARK: - Building blocks

private struct Card<Content: View, Trailing: View>: View {
    var title: String?
    var subtitle: String?
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    init(title: String? = nil, subtitle: String? = nil,
         @ViewBuilder trailing: () -> Trailing = { EmptyView() }, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if title != nil || subtitle != nil {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        if let title {
                            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.text)
                        }
                        if let subtitle {
                            Text(subtitle).font(.system(size: 12.5)).foregroundStyle(Palette.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer()
                    trailing
                }
                .padding(.bottom, 2)
            }
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.stroke, lineWidth: 1))
    }
}

private struct CardRow<Control: View>: View {
    let label: String
    @ViewBuilder var control: Control

    init(_ label: String, @ViewBuilder control: () -> Control) {
        self.label = label
        self.control = control()
    }

    var body: some View {
        HStack {
            Text(label).font(.system(size: 13.5)).foregroundStyle(Palette.text)
            Spacer()
            control
        }
        .frame(minHeight: 30)
    }
}

private struct FieldRow<Control: View>: View {
    let label: String
    var labelWidth: CGFloat = 84
    @ViewBuilder var control: Control

    init(_ label: String, labelWidth: CGFloat = 84, @ViewBuilder control: () -> Control) {
        self.label = label
        self.labelWidth = labelWidth
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.system(size: 12.5))
                .foregroundStyle(Palette.muted)
                .frame(width: labelWidth, alignment: .leading)
            control
        }
    }
}

private struct RowDivider: View {
    var body: some View { Rectangle().fill(Palette.stroke).frame(height: 1) }
}

private struct TableHeader: View {
    let columns: [(String, CGFloat?)]

    var body: some View {
        HStack(spacing: 12) {
            ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                let label = Text(column.0)
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(Palette.muted)
                if let width = column.1 {
                    label.frame(width: width, alignment: .leading)
                } else {
                    label.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Color.clear.frame(width: 22)
        }
        .padding(.bottom, 2)
    }
}

private struct Pill: View {
    let text: String
    let color: Color
    var monospaced = false

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: monospaced ? .monospaced : .default))
            .foregroundStyle(color)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(RoundedRectangle(cornerRadius: 5).fill(color.opacity(0.14)))
    }
}

private struct Notice: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle")
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12.5))
        .foregroundStyle(color)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(color.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(color.opacity(0.25), lineWidth: 1))
    }
}

private struct Segmented<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    let accent: Color

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let selected = option.0 == selection
                Button { selection = option.0 } label: {
                    Text(option.1)
                        .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Palette.text : Palette.muted)
                        .padding(.horizontal, 14)
                        .frame(height: 26)
                        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? accent.opacity(0.28) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8).fill(Palette.field))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.stroke, lineWidth: 1))
    }
}

private struct AuraTextField: View {
    let placeholder: String
    @Binding var text: String
    var monospaced = false

    var body: some View {
        TextField(placeholder, text: $text, prompt: Text(placeholder).foregroundStyle(Palette.muted.opacity(0.7)))
            .textFieldStyle(.plain)
            .font(.system(size: 12.5, design: monospaced ? .monospaced : .default))
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7).fill(Palette.field))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Palette.stroke, lineWidth: 1))
    }
}

private struct AuraSecureField: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        SecureField(placeholder, text: $text, prompt: Text(placeholder).foregroundStyle(Palette.muted.opacity(0.7)))
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7).fill(Palette.field))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Palette.stroke, lineWidth: 1))
    }
}

private struct MoveButton: View {
    let symbol: String
    let label: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 22, height: 22)
                .foregroundStyle(Palette.muted.opacity(enabled ? 1 : 0.35))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

private struct RemoveButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 22, height: 22)
                .foregroundStyle(Palette.muted)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct QuietButtonStyle: ButtonStyle {
    var destructive = false
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(destructive ? Palette.red : Palette.text)
            .padding(.horizontal, compact ? 0 : 12)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(configuration.isPressed ? 0.1 : 0.05)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Palette.stroke, lineWidth: 1))
    }
}

struct ProminentButtonStyle: ButtonStyle {
    let accent: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color(Aura.black))
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 8).fill(accent.opacity(configuration.isPressed ? 0.8 : 1)))
    }
}
