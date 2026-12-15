import AppKit
import LatchCore
import SwiftUI

/// A workflow's form, shown in the panel in place of the results.
final class WorkflowFormModel: ObservableObject {
    let node: WorkflowNode
    let workflow: Workflow
    let input: WorkflowInput
    @Published var values: [String: String] = [:]
    @Published private(set) var options: [String: [WorkflowFormOption]] = [:]
    @Published private(set) var loadingOptions: Set<String> = []
    @Published private(set) var optionErrors: [String: String] = [:]
    var onSubmit: (([String: String]) -> Void)?
    var onCancel: (() -> Void)?

    private let runner: ScriptRunner
    private var handles: [ScriptRunner.Handle] = []
    /// Options scripts usually list things that rarely change, like projects: reuse them for a
    /// few minutes so the form opens filled.
    private static var cache: [String: (options: [WorkflowFormOption], at: Date)] = [:]
    private static let cacheLife: TimeInterval = 300

    init(node: WorkflowNode, workflow: Workflow, input: WorkflowInput, runner: ScriptRunner) {
        self.node = node
        self.workflow = workflow
        self.input = input
        self.runner = runner
        for field in fields {
            values[field.name] = field.default.map { WorkflowTemplate.expand($0, input: input) } ?? ""
            if let static_ = field.options {
                options[field.name] = static_
            }
        }
        loadOptions()
        for field in fields where field.type == .picker {
            if values[field.name]?.isEmpty != false, let first = options[field.name]?.first { values[field.name] = first.value }
        }
    }

    var fields: [WorkflowFormField] { node.fields ?? [] }
    var title: String { node.title ?? workflow.name }

    var canSubmit: Bool {
        fields.allSatisfy { !$0.isRequired || !(values[$0.name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    func submit() {
        guard canSubmit else { return NSSound.beep() }
        cancelScripts()
        onSubmit?(values)
    }

    func cancel() {
        cancelScripts()
        onCancel?()
    }

    private func cancelScripts() {
        handles.forEach { $0.cancel() }
        handles = []
    }

    private func loadOptions() {
        for field in fields {
            guard let script = field.optionsScript else { continue }
            let key = "\(workflow.id)/\(script)"
            if let cached = Self.cache[key], Date().timeIntervalSince(cached.at) < Self.cacheLife {
                options[field.name] = cached.options
                continue
            }
            guard let url = workflow.scriptURL(script) else {
                optionErrors[field.name] = "The options script must be inside the workflow's folder"
                continue
            }
            loadingOptions.insert(field.name)
            let handle = runner.run(url, workflow: workflow, input: input, secrets: WorkflowSecrets.all(for: workflow)) { [weak self] result in
                guard let self else { return }
                loadingOptions.remove(field.name)
                switch result {
                case .success(let text):
                    let parsed = WorkflowOutputParser.formOptions(text)
                    options[field.name] = parsed
                    Self.cache[key] = (parsed, Date())
                    if values[field.name]?.isEmpty != false, let first = parsed.first { values[field.name] = first.value }
                case .failure(let error):
                    optionErrors[field.name] = error.message
                }
            }
            handles.append(handle)
        }
    }

    func binding(_ name: String) -> Binding<String> {
        Binding(get: { self.values[name] ?? "" }, set: { self.values[name] = $0 })
    }

    func options(for field: WorkflowFormField) -> [WorkflowFormOption] { options[field.name] ?? [] }
    func isLoading(_ field: WorkflowFormField) -> Bool { loadingOptions.contains(field.name) }
    func error(for field: WorkflowFormField) -> String? { optionErrors[field.name] }
}

struct WorkflowFormView: View {
    @ObservedObject var model: WorkflowFormModel
    let accent: Color
    @FocusState private var focus: String?

    private static let fieldFill = Color.white.opacity(0.06)
    private static let stroke = Color.white.opacity(0.09)
    private static let muted = Color(Aura.white).opacity(0.55)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)
                Text(model.title)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color(Aura.white))
                Spacer()
                Text(model.workflow.name)
                    .font(.system(size: 12))
                    .foregroundStyle(Self.muted)
            }
            .padding(.bottom, 2)

            ForEach(model.fields, id: \.name) { field in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 4) {
                        Text(field.displayLabel)
                        if field.isRequired { Text("Required").foregroundStyle(Self.muted.opacity(0.8)) }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Self.muted)
                    control(for: field)
                }
            }

            HStack(spacing: 12) {
                Spacer()
                Button("Cancel") { model.cancel() }
                    .buttonStyle(AuraButtonStyle(prominent: false))
                    .keyboardShortcut(.cancelAction)
                Button {
                    model.submit()
                } label: {
                    HStack(spacing: 8) {
                        Text("Submit")
                        Text("⌘↩").opacity(0.6)
                    }
                }
                .buttonStyle(AuraButtonStyle())
                .disabled(!model.canSubmit)
                .opacity(model.canSubmit ? 1 : 0.5)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .onAppear {
            // After the panel has made the form first responder, or the first control in the
            // key view loop takes focus instead.
            DispatchQueue.main.async { focus = model.fields.first?.name }
        }
        .onExitCommand { model.cancel() }
    }

    @ViewBuilder
    private func control(for field: WorkflowFormField) -> some View {
        switch field.type {
        case .text:
            TextField("", text: model.binding(field.name), prompt: field.placeholder.map { Text($0).foregroundColor(Self.muted.opacity(0.6)) })
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .foregroundStyle(Color(Aura.white))
                .focused($focus, equals: field.name)
                .onSubmit { advance(from: field) }
                .modifier(FieldChrome(focused: focus == field.name, accent: accent))
                .accessibilityLabel(field.displayLabel)
        case .multiline:
            TextEditor(text: model.binding(field.name))
                .scrollContentBackground(.hidden)
                .font(.system(size: 14))
                .foregroundStyle(Color(Aura.white))
                .frame(height: 84)
                .focused($focus, equals: field.name)
                .modifier(FieldChrome(focused: focus == field.name, accent: accent))
                .accessibilityLabel(field.displayLabel)
        case .picker:
            OptionPicker(field: field, model: model, accent: accent, focus: $focus)
        }
    }

    /// Return in a text field moves to the next field, or submits from the last one.
    private func advance(from field: WorkflowFormField) {
        guard let index = model.fields.firstIndex(where: { $0.name == field.name }) else { return }
        if let next = model.fields.dropFirst(index + 1).first {
            focus = next.name
        } else {
            model.submit()
        }
    }
}

private struct FieldChrome: ViewModifier {
    let focused: Bool
    let accent: Color

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(focused ? accent : Color.white.opacity(0.09), lineWidth: focused ? 1.5 : 1))
    }
}

/// A picker that works from the keyboard: Tab focuses it, ↑ and ↓ change the choice, typing a
/// letter jumps to the first option starting with it. Clicking opens a menu.
private struct OptionPicker: View {
    let field: WorkflowFormField
    @ObservedObject var model: WorkflowFormModel
    let accent: Color
    var focus: FocusState<String?>.Binding

    private var options: [WorkflowFormOption] { model.options(for: field) }
    private var selectedIndex: Int? { options.firstIndex { $0.value == model.values[field.name] } }

    var body: some View {
        Menu {
            ForEach(options, id: \.value) { option in
                Button(option.title) { model.values[field.name] = option.value }
            }
        } label: {
            HStack {
                Text(label)
                    .font(.system(size: 15))
                    .foregroundStyle(model.error(for: field) == nil ? Color(Aura.white) : Color(Aura.orange))
                    .lineLimit(1)
                Spacer()
                if model.isLoading(field) {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(Aura.white).opacity(0.5))
                }
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .focusable()
        .focused(focus, equals: field.name)
        .onKeyPress(.downArrow) { step(1) }
        .onKeyPress(.upArrow) { step(-1) }
        .onKeyPress(phases: .down) { press in
            guard let letter = press.characters.first, letter.isLetter || letter.isNumber,
                  let match = options.first(where: { $0.title.lowercased().hasPrefix(String(letter).lowercased()) }) else { return .ignored }
            model.values[field.name] = match.value
            return .handled
        }
        .modifier(FieldChrome(focused: focus.wrappedValue == field.name, accent: accent))
        .accessibilityLabel(field.displayLabel)
        .accessibilityValue(label)
    }

    private var label: String {
        if let error = model.error(for: field) { return error }
        if let index = selectedIndex { return options[index].title }
        return model.isLoading(field) ? "Loading…" : "None"
    }

    private func step(_ delta: Int) -> KeyPress.Result {
        guard !options.isEmpty else { return .ignored }
        let next = max(0, min(options.count - 1, (selectedIndex ?? -1) + delta))
        model.values[field.name] = options[next].value
        return .handled
    }
}
