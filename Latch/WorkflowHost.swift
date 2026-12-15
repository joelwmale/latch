import AppKit
import LatchCore
import Security

/// Workflow secrets live in the login Keychain, never in the workflow's folder, so exporting a
/// workflow can't leak them.
enum WorkflowSecrets {
    private static let service = "com.joelmale.Latch.workflow"
    private static var cache: [String: [String: String]] = [:]

    private static func account(_ workflowID: String, _ key: String) -> String { "\(workflowID)/\(key)" }

    static func read(_ key: String, workflow: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account(workflow, key), kSecReturnData as String: true]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ value: String, key: String, workflow: String) {
        delete(key, workflow: workflow)
        cache[workflow] = nil
        guard !value.isEmpty else { return }
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account(workflow, key), kSecValueData as String: Data(value.utf8),
                                   kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        SecItemAdd(item as CFDictionary, nil)
    }

    static func delete(_ key: String, workflow: String) {
        cache[workflow] = nil
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account(workflow, key)]
        SecItemDelete(query as CFDictionary)
    }

    /// Every secret the workflow declares that has a value. Cached, so a script filter doesn't
    /// read the Keychain on every keystroke.
    static func all(for workflow: Workflow) -> [String: String] {
        if let cached = cache[workflow.id] { return cached }
        var values: [String: String] = [:]
        for secret in workflow.manifest.secrets ?? [] {
            if let value = read(secret.key, workflow: workflow.id), !value.isEmpty { values[secret.key] = value }
        }
        cache[workflow.id] = values
        return values
    }
}

/// Runs script filters as the query changes: waits for a short pause in typing and stops the
/// previous run, so a slow API doesn't pile up processes.
final class WorkflowFilterRunner: WorkflowFiltering {
    static let typingPause: TimeInterval = 0.12

    private let runner: ScriptRunner
    private let lookup: (String) -> Workflow?
    private var pending: DispatchWorkItem?
    private var running: ScriptRunner.Handle?

    init(runner: ScriptRunner, lookup: @escaping (String) -> Workflow?) {
        self.runner = runner
        self.lookup = lookup
    }

    func filter(_ request: WorkflowFilterRequest, completion: @escaping (Result<WorkflowFilterOutput, WorkflowError>) -> Void) {
        cancel()
        guard let workflow = lookup(request.workflowID), let node = workflow.manifest.node(request.nodeID),
              let script = node.script, let url = workflow.scriptURL(script) else {
            completion(.failure(.cannotRun("The script must be inside the workflow's folder")))
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let input = WorkflowInput(query: request.argument, variables: workflow.variables)
            running = runner.run(url, workflow: workflow, input: input, secrets: WorkflowSecrets.all(for: workflow)) { result in
                completion(result.flatMap { text in Result { try WorkflowOutputParser.filterOutput(text) }
                    .mapError { $0 as? WorkflowError ?? .badOutput("\($0)") } })
            }
        }
        pending = work
        // The keyword alone runs at once; typing after it waits for a pause.
        DispatchQueue.main.asyncAfter(deadline: .now() + (request.argument.isEmpty ? 0 : Self.typingPause), execute: work)
    }

    func cancel() {
        pending?.cancel()
        pending = nil
        running?.cancel()
        running = nil
    }
}

/// Packs a workflow's folder into a `.latchworkflow` file (a zip) and unpacks one.
enum WorkflowArchive {
    static let fileExtension = "latchworkflow"

    static func export(_ workflow: Workflow, to destination: URL, completion: @escaping (Bool) -> Void) {
        run("/usr/bin/ditto", ["-c", "-k", "--norsrc", "--keepParent", workflow.folder.path, destination.path], completion: completion)
    }

    /// Unpacks into a new temporary folder.
    static func unpack(_ archive: URL, completion: @escaping (URL?) -> Void) {
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("latch-import-\(UUID().uuidString)", isDirectory: true)
        run("/usr/bin/ditto", ["-x", "-k", archive.path, destination.path]) { ok in
            completion(ok ? destination : nil)
        }
    }

    private static func run(_ tool: String, _ arguments: [String], completion: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let ok = (try? process.run()) != nil && { process.waitUntilExit(); return process.terminationStatus == 0 }()
            DispatchQueue.main.async { completion(ok) }
        }
    }
}

/// Owns the workflows: the library on disk, matching, running scripts, and what their
/// outputs do in the app.
final class WorkflowHost: WorkflowEffects {
    let library: WorkflowLibrary
    let index: WorkflowIndex
    let runner = ScriptRunner()
    private(set) lazy var filter = WorkflowFilterRunner(runner: runner) { [weak self] in self?.index.workflow($0) }
    private(set) lazy var executor = WorkflowExecutor(effects: self)
    weak var controller: LauncherController?
    var onChange: (() -> Void)?
    private var watcher: FSEventWatcher?
    private var reloadPending = false

    init(usage: UsageStore, memory: QueryMemory?) {
        library = WorkflowLibrary()
        index = WorkflowIndex(usage: usage, memory: memory)
        index.update(library.workflows)
        DispatchQueue.global(qos: .utility).async { [runner] in
            if let path = ScriptRunner.loginShellPath() { runner.path = path }
        }
        watcher = FSEventWatcher(paths: [library.directory.path], latency: 0.3, queue: .main) { [weak self] _ in
            self?.scheduleReload()
        }
        _ = watcher?.start()
    }

    private func scheduleReload() {
        guard !reloadPending else { return }
        reloadPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.reloadPending = false
            self?.reload()
        }
    }

    func reload() {
        library.reload()
        index.update(library.workflows)
        onChange?()
    }

    // MARK: - Import

    /// Unpacks and installs a `.latchworkflow`, asking before it replaces one installed. Calls
    /// back with the installed id.
    func importArchive(_ url: URL, completion: @escaping (String?) -> Void) {
        WorkflowArchive.unpack(url) { [weak self] folder in
            guard let self, let folder else {
                Self.alert("Couldn't open \(url.lastPathComponent)", "The file may be damaged.")
                return completion(nil)
            }
            defer { try? FileManager.default.removeItem(at: folder) }
            do {
                let id = try library.install(from: folder)
                reload()
                completion(id)
            } catch WorkflowLibrary.ImportError.alreadyInstalled(_, let name) {
                let alert = NSAlert()
                alert.messageText = "Replace \(name)?"
                alert.informativeText = "The installed copy is moved to the Trash. Its settings and secrets are kept."
                alert.addButton(withTitle: "Replace")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn, let id = try? library.install(from: folder, replacing: true) else {
                    return completion(nil)
                }
                reload()
                completion(id)
            } catch let error as WorkflowLibrary.ImportError {
                Self.alert("Couldn't import \(url.lastPathComponent)", error.message)
                completion(nil)
            } catch {
                Self.alert("Couldn't import \(url.lastPathComponent)", error.localizedDescription)
                completion(nil)
            }
        }
    }

    static func alert(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    // MARK: - Effects

    func runScript(_ script: URL, workflow: Workflow, input: WorkflowInput, completion: @escaping (Result<String, WorkflowError>) -> Void) {
        runner.run(script, workflow: workflow, input: input, secrets: WorkflowSecrets.all(for: workflow), completion: completion)
    }

    func showForm(_ node: WorkflowNode, workflow: Workflow, input: WorkflowInput, completion: @escaping ([String: String]?) -> Void) {
        guard let controller else { return completion(nil) }
        let model = WorkflowFormModel(node: node, workflow: workflow, input: input, runner: runner)
        controller.showForm(model, completion: completion)
    }

    func openURL(_ url: URL) {
        controller?.hide(restoreFocus: false)
        NSWorkspace.shared.open(url)
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func paste(_ text: String) {
        controller?.pasteFromWorkflow(text)
    }

    func notify(title: String, text: String?) {
        ToastWindow.show(title: title, text: text)
    }

    func largeType(_ text: String) {
        controller?.hide(restoreFocus: false)
        LargeTypeWindow.show(text, on: ActiveScreen.current())
    }

    func report(_ error: WorkflowError, workflow: Workflow, node: WorkflowNode) {
        NSLog("Latch workflow %@ (%@): %@", workflow.id, node.id, error.message)
        ToastWindow.show(title: "\(workflow.name) failed", text: error.message, isError: true)
    }
}

/// A short message at the top of the active screen, for workflow notifications. Needs no
/// notification permission and fades on its own.
final class ToastWindow: NSPanel {
    private static var current: ToastWindow?
    private var dismissal: DispatchWorkItem?

    static func show(title: String, text: String?, isError: Bool = false) {
        current?.orderOut(nil)
        let toast = ToastWindow(title: title, text: text, isError: isError)
        current = toast
        toast.present()
    }

    private init(title: String, text: String?, isError: Bool) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isReleasedWhenClosed = false

        let theme = Theme.current
        let box = NSView()
        box.wantsLayer = true
        box.layer?.backgroundColor = Aura.black.cgColor
        box.layer?.cornerRadius = 12
        box.layer?.borderWidth = 1
        box.layer?.borderColor = (isError ? Aura.orange : theme.accent).withAlphaComponent(0.6).cgColor

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = isError ? Aura.orange : theme.primaryText
        titleLabel.lineBreakMode = .byTruncatingTail
        let textLabel = NSTextField(wrappingLabelWithString: text ?? "")
        textLabel.font = .systemFont(ofSize: 13)
        textLabel.textColor = theme.secondaryText
        textLabel.maximumNumberOfLines = 3
        textLabel.isHidden = (text ?? "").isEmpty

        let stack = NSStackView(views: [titleLabel, textLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            stack.topAnchor.constraint(equalTo: box.topAnchor),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            box.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
            box.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
        ])
        contentView = box
        box.setAccessibilityRole(.group)
        box.setAccessibilityLabel([title, text].compactMap { $0 }.joined(separator: ". "))
    }

    private func present() {
        guard let content = contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        let screen = ActiveScreen.current().visibleFrame
        setFrame(NSRect(x: screen.midX - size.width / 2, y: screen.maxY - size.height - 24, width: size.width, height: size.height), display: true)
        alphaValue = 0
        orderFrontRegardless()
        NSAccessibility.post(element: content, notification: .announcementRequested,
                             userInfo: [.announcement: content.accessibilityLabel() ?? "", .priority: NSAccessibilityPriorityLevel.high.rawValue])
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; animator().alphaValue = 1 }
        let work = DispatchWorkItem { [weak self] in self?.fade() }
        dismissal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    override func mouseDown(with event: NSEvent) { fade() }

    private func fade() {
        dismissal?.cancel()
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; animator().alphaValue = 0 }) { [weak self] in
            self?.orderOut(nil)
            if ToastWindow.current === self { ToastWindow.current = nil }
        }
    }
}
