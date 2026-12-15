import XCTest
@testable import LatchCore

final class WorkflowTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("latch-workflow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    static let dispatchJSON = """
    {
      "id": "dispatch",
      "name": "Dispatch",
      "secrets": [{"key": "DISPATCH_TOKEN", "label": "API token"}],
      "variables": {"DISPATCH_URL": "https://dispatch.test"},
      "nodes": [
        {"id": "new", "type": "keyword", "keyword": "dispatch new", "title": "New ticket", "argument": "optional"},
        {"id": "form", "type": "form", "fields": [
          {"name": "title", "type": "text", "required": true, "default": "{query}"},
          {"name": "priority", "type": "picker", "options": ["low", {"title": "Urgent", "value": "urgent"}]}
        ]},
        {"id": "create", "type": "script", "script": "create.sh"},
        {"id": "copy", "type": "copy"},
        {"id": "notify", "type": "notify", "title": "Created {query}", "text": "{var:title}"},
        {"id": "search", "type": "scriptFilter", "keyword": "dispatch", "title": "Search Dispatch", "script": "search.sh"},
        {"id": "open", "type": "openURL", "url": "{var:url}"},
        {"id": "copykey", "type": "copy"},
        {"id": "timer", "type": "script", "script": "timer.sh"}
      ],
      "connections": [
        {"from": "new", "to": "form"},
        {"from": "form", "to": "create"},
        {"from": "create", "to": "copy"},
        {"from": "create", "to": "notify"},
        {"from": "search", "to": "open"},
        {"from": "search", "to": "copykey", "modifier": "cmd"},
        {"from": "search", "to": "timer", "modifier": "alt"}
      ]
    }
    """

    private func manifest(_ json: String = WorkflowTests.dispatchJSON) throws -> WorkflowManifest {
        try JSONDecoder().decode(WorkflowManifest.self, from: Data(json.utf8))
    }

    private func dispatch(enabled: Bool = true) throws -> Workflow {
        Workflow(manifest: try manifest(), folder: root, isEnabled: enabled)
    }

    // MARK: - Manifest

    func testDispatchManifestIsValid() throws {
        let manifest = try manifest()
        XCTAssertEqual(manifest.problems(), [])
        XCTAssertEqual(manifest.node("form")?.fields?[1].options, [WorkflowFormOption(title: "low", value: "low"),
                                                                    WorkflowFormOption(title: "Urgent", value: "urgent")])
        XCTAssertEqual(manifest.node("search")?.argumentMode, .optional)
        XCTAssertEqual(manifest.node("copy")?.argumentMode, WorkflowNode.Argument.none)
    }

    func testScriptsOutsideTheFolderAreProblems() throws {
        var manifest = try manifest()
        manifest.nodes[2].script = "../../evil.sh"
        manifest.nodes[5].script = "/bin/rm"
        manifest.connections.append(WorkflowConnection(from: "new", to: "missing"))
        let problems = manifest.problems()
        XCTAssertEqual(problems.count, 3, "\(problems)")
    }

    func testScriptURLRefusesSymlinksOutOfTheFolder() throws {
        let outside = root.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString).sh")
        try "echo hi".write(to: outside, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("escape.sh"), withDestinationURL: outside)
        try "echo ok".write(to: root.appendingPathComponent("inside.sh"), atomically: true, encoding: .utf8)
        let workflow = try dispatch()
        XCTAssertNil(workflow.scriptURL("escape.sh"))
        XCTAssertNotNil(workflow.scriptURL("inside.sh"))
    }

    // MARK: - Templates and output

    func testTemplatesEncodeValuesInsideURLsButNotWholeURLs() {
        let input = WorkflowInput(query: "a b&c", variables: ["url": "https://x.test/PIX-1?a=b"])
        XCTAssertEqual(WorkflowTemplate.expand("https://x.test/search?q={query}", input: input, encodeForURL: true),
                       "https://x.test/search?q=a%20b%26c")
        XCTAssertEqual(WorkflowTemplate.expand("{var:url}", input: input, encodeForURL: true), "https://x.test/PIX-1?a=b")
        XCTAssertEqual(WorkflowTemplate.expand("Created {query} {var:missing}{literal}", input: input), "Created a b&c {literal}")
    }

    func testParsesAlfredScriptFilterJSON() throws {
        let output = try WorkflowOutputParser.filterOutput("""
        {"variables": {"page": 2}, "items": [
          {"uid": "PIX-1", "title": "Fix login", "subtitle": "In progress", "arg": "PIX-1",
           "mods": {"cmd": {"arg": "copy", "subtitle": "Copy key"}, "alt": {"valid": false}, "hyper": {}},
           "variables": {"url": "https://d.test/PIX-1"}, "icon": {"path": "icon.png"}},
          {"title": "Nothing", "valid": false, "autocomplete": "dispatch "},
          {"subtitle": "no title, skipped"}
        ]}
        """)
        XCTAssertEqual(output.variables, ["page": "2"])
        XCTAssertEqual(output.items.count, 2)
        let first = output.items[0]
        XCTAssertTrue(first.valid)
        XCTAssertEqual(first.subtitle(holding: .cmd), "Copy key")
        XCTAssertEqual(first.subtitle(holding: .shift), "In progress")
        XCTAssertFalse(first.isValid(holding: .alt))
        XCTAssertEqual(first.mods.count, 2)
        XCTAssertFalse(output.items[1].valid)
        XCTAssertThrowsError(try WorkflowOutputParser.filterOutput("not json"))
    }

    func testScriptOutputSetsQueryAndVariables() {
        let input = WorkflowInput(query: "in", variables: ["a": "1"])
        XCTAssertEqual(WorkflowOutputParser.scriptOutput(" PIX-9\n", input: input), WorkflowInput(query: "PIX-9", variables: ["a": "1"]))
        XCTAssertEqual(WorkflowOutputParser.scriptOutput(#"{"arg": "PIX-9", "variables": {"b": "2"}}"#, input: input),
                       WorkflowInput(query: "PIX-9", variables: ["a": "1", "b": "2"]))
        XCTAssertEqual(WorkflowOutputParser.scriptOutput(#"{"alfredworkflow": {"variables": {"a": "3"}}}"#, input: input),
                       WorkflowInput(query: "in", variables: ["a": "3"]))
        XCTAssertEqual(WorkflowOutputParser.scriptOutput(#"{"other": 1}"#, input: input).query, #"{"other": 1}"#)
    }

    func testFormOptionsAcceptSeveralShapes() {
        XCTAssertEqual(WorkflowOutputParser.formOptions(#"[{"title": "Pixel", "value": "12"}, "b"]"#).map(\.value), ["12", "b"])
        XCTAssertEqual(WorkflowOutputParser.formOptions(#"{"items": [{"title": "Pixel", "arg": 12}]}"#),
                       [WorkflowFormOption(title: "Pixel", value: "12")])
        XCTAssertEqual(WorkflowOutputParser.formOptions("one\ntwo").map(\.title), ["one", "two"])
    }

    // MARK: - Matching

    func testKeywordsAndFilters() throws {
        let index = WorkflowIndex(usage: UsageStore(storeURL: nil))
        index.update([try dispatch()])

        XCTAssertEqual(index.activeFilter(for: "dispatch login"), WorkflowFilterRequest(workflowID: "dispatch", nodeID: "search", argument: "login"))
        XCTAssertEqual(index.activeFilter(for: "Dispatch")?.argument, "")
        XCTAssertNil(index.activeFilter(for: "dispatchy"))
        XCTAssertNil(index.activeFilter(for: "dispatch new Fix it"), "the longer keyword input wins")

        let typed = index.search("dispatch new Fix it")
        XCTAssertEqual(typed.first?.kind, .keyword(argument: "Fix it"))

        let partial = index.search("disp")
        let trigger = try XCTUnwrap(partial.first { $0.kind == .filterTrigger })
        XCTAssertEqual(trigger.autocomplete, "dispatch ")
        XCTAssertTrue(partial.contains { $0.nodeID == "new" })
    }

    func testDisabledWorkflowsMatchNothing() throws {
        let index = WorkflowIndex(usage: UsageStore(storeURL: nil))
        index.update([try dispatch(enabled: false)])
        XCTAssertNil(index.activeFilter(for: "dispatch login"))
        XCTAssertEqual(index.search("dispatch new"), [])
    }

    func testModelShowsOnlyTheFilterRowsInFilterMode() throws {
        let usage = UsageStore(storeURL: nil)
        let index = WorkflowIndex(usage: usage)
        index.update([try dispatch()])
        let filter = FakeFilter()
        let model = LauncherModel(engine: SearchEngine(usage: usage), emoji: nil, workflows: index, workflowFilter: filter)
        model.catalogDidChange(records: Fixtures.apps)

        model.setQuery("dispatch log")
        XCTAssertEqual(filter.requests.last?.argument, "log")
        guard case .workflow(let loading) = model.items.first else { return XCTFail("\(model.items)") }
        XCTAssertEqual(loading.kind, .loading)

        filter.complete(WorkflowFilterOutput(items: [WorkflowItem(uid: "PIX-1", title: "Fix login", arg: "PIX-1")]))
        XCTAssertEqual(model.items.count, 1)
        guard case .workflow(let row) = model.items.first else { return XCTFail() }
        XCTAssertEqual(row.title, "Fix login")
        XCTAssertEqual(row.usageKey, "workflow:dispatch:search:PIX-1")

        // A stale answer for an earlier query is dropped.
        model.setQuery("dispatch logi")
        filter.complete(WorkflowFilterOutput(items: [WorkflowItem(title: "Old")]), request: filter.requests[0])
        XCTAssertNotEqual((model.items.first.flatMap { if case .workflow(let r) = $0 { r.title } else { nil } }), "Old")

        model.setQuery("dispatch n")
        XCTAssertTrue(model.items.contains { if case .workflow(let r) = $0 { r.nodeID == "new" } else { false } })

        model.setQuery("Safari")
        XCTAssertFalse(model.isFilteringWithWorkflow)
        XCTAssertTrue(filter.cancelled)
    }

    // MARK: - Running

    func testModifierPicksTheConnection() throws {
        let workflow = try dispatch()
        let effects = FakeEffects()
        let executor = WorkflowExecutor(effects: effects)
        let item = WorkflowItem(uid: "PIX-1", title: "Fix login", arg: "PIX-1",
                                mods: [.cmd: .init(arg: "PIX-1-key")], variables: ["url": "https://d.test/PIX-1"])

        XCTAssertTrue(executor.start(workflow, from: "search", modifier: nil,
                                     input: WorkflowExecutor.input(for: item, filterVariables: [:], workflow: workflow, modifier: nil)))
        XCTAssertEqual(effects.opened, [URL(string: "https://d.test/PIX-1")!])
        XCTAssertEqual(effects.copied, [])

        executor.start(workflow, from: "search", modifier: .cmd,
                       input: WorkflowExecutor.input(for: item, filterVariables: [:], workflow: workflow, modifier: .cmd))
        XCTAssertEqual(effects.copied, ["PIX-1-key"])
        XCTAssertEqual(effects.opened.count, 1)

        XCTAssertFalse(executor.start(workflow, from: "search", modifier: .shift, input: WorkflowInput(query: "x")))
    }

    func testFormThenScriptThenOutputs() throws {
        try "".write(to: root.appendingPathComponent("create.sh"), atomically: true, encoding: .utf8)
        let workflow = try dispatch()
        let effects = FakeEffects()
        effects.formValues = ["title": "Fix login", "priority": "urgent"]
        effects.scriptOutput = #"{"arg": "PIX-640", "variables": {"url": "https://d.test/PIX-640"}}"#
        let executor = WorkflowExecutor(effects: effects)

        executor.start(workflow, from: "new", modifier: nil, input: WorkflowInput(query: "Fix", variables: workflow.variables))
        XCTAssertEqual(effects.formsShown, ["form"])
        XCTAssertEqual(effects.scriptInputs.first?.variables["priority"], "urgent")
        XCTAssertEqual(effects.scriptInputs.first?.variables["DISPATCH_URL"], "https://dispatch.test")
        XCTAssertEqual(effects.copied, ["PIX-640"])
        XCTAssertEqual(effects.notifications.first?.title, "Created PIX-640")
        XCTAssertEqual(effects.notifications.first?.text, "Fix login")
    }

    func testCancelledFormStopsTheRun() throws {
        let effects = FakeEffects()
        effects.formValues = nil
        WorkflowExecutor(effects: effects).start(try dispatch(), from: "new", modifier: nil, input: WorkflowInput(query: ""))
        XCTAssertEqual(effects.scriptInputs, [])
        XCTAssertEqual(effects.copied, [])
    }

    func testCyclesRunEachNodeOnce() throws {
        let manifest = WorkflowManifest(id: "loop", name: "Loop", nodes: [
            WorkflowNode(id: "k", type: .keyword, keyword: "loop"),
            WorkflowNode(id: "a", type: .copy),
            WorkflowNode(id: "b", type: .copy, text: "b"),
        ], connections: [
            WorkflowConnection(from: "k", to: "a"), WorkflowConnection(from: "a", to: "b"), WorkflowConnection(from: "b", to: "a"),
        ])
        let effects = FakeEffects()
        WorkflowExecutor(effects: effects).start(Workflow(manifest: manifest, folder: root), from: "k", modifier: nil, input: WorkflowInput(query: "q"))
        XCTAssertEqual(effects.copied, ["q", "b"])
    }

    // MARK: - Scripts

    private func runScript(_ body: String, name: String = "s.sh", input: WorkflowInput, secrets: [String: String] = [:],
                           timeout: TimeInterval = 5) throws -> Result<String, WorkflowError> {
        try body.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        let workflow = try dispatch()
        let done = expectation(description: "script")
        var result: Result<String, WorkflowError>?
        ScriptRunner().run(root.appendingPathComponent(name), workflow: workflow, input: input, secrets: secrets, timeout: timeout) {
            result = $0
            done.fulfill()
        }
        wait(for: [done], timeout: timeout + 5)
        return try XCTUnwrap(result)
    }

    func testScriptsGetTheQueryVariablesSecretsAndStdin() throws {
        let result = try runScript(#"printf '%s|%s|%s|' "$1" "$priority" "$DISPATCH_TOKEN"; cat"#,
                                   input: WorkflowInput(query: "fix login", variables: ["priority": "high", "bad name": "x"]),
                                   secrets: ["DISPATCH_TOKEN": "secret"])
        let output = try result.get()
        XCTAssertTrue(output.hasPrefix("fix login|high|secret|"), output)
        let stdin = try JSONSerialization.jsonObject(with: Data(output.split(separator: "|").last!.utf8)) as? [String: Any]
        XCTAssertEqual(stdin?["query"] as? String, "fix login")
    }

    func testFailingScriptsReportTheirLastErrorLine() throws {
        let result = try runScript("echo first >&2; echo 'token rejected' >&2; exit 3", input: WorkflowInput(query: ""))
        XCTAssertEqual(result, .failure(.scriptFailed("token rejected")))
    }

    func testSlowScriptsTimeOut() throws {
        let result = try runScript("sleep 5", input: WorkflowInput(query: ""), timeout: 0.3)
        XCTAssertEqual(result, .failure(.timedOut))
    }

    // MARK: - Library

    private func unpacked(_ json: String = WorkflowTests.dispatchJSON) throws -> URL {
        let folder = root.appendingPathComponent("download-\(UUID().uuidString)/Dispatch", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try json.write(to: folder.appendingPathComponent(WorkflowManifest.fileName), atomically: true, encoding: .utf8)
        try "echo hi".write(to: folder.appendingPathComponent("search.sh"), atomically: true, encoding: .utf8)
        return folder.deletingLastPathComponent()
    }

    private func library() -> WorkflowLibrary {
        WorkflowLibrary(directory: root.appendingPathComponent("Workflows"), settingsURL: root.appendingPathComponent("settings.json"))
    }

    func testImportedWorkflowsStartTurnedOff() throws {
        let library = library()
        let id = try library.install(from: try unpacked())
        XCTAssertEqual(id, "dispatch")
        let installed = try XCTUnwrap(library.workflow("dispatch"))
        XCTAssertFalse(installed.isEnabled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: installed.folder.appendingPathComponent("search.sh").path))

        let index = WorkflowIndex(usage: UsageStore(storeURL: nil))
        index.update(library.workflows)
        XCTAssertNil(index.activeFilter(for: "dispatch x"), "an imported workflow runs nothing until turned on")

        library.setEnabled(true, for: "dispatch")
        XCTAssertTrue(try XCTUnwrap(library.workflow("dispatch")).isEnabled)
        XCTAssertTrue(self.library().workflow("dispatch")?.isEnabled == true, "the setting persists")

        XCTAssertThrowsError(try library.install(from: try unpacked())) { error in
            XCTAssertEqual(error as? WorkflowLibrary.ImportError, .alreadyInstalled(id: "dispatch", name: "Dispatch"))
        }
        try library.install(from: try unpacked(), replacing: true)
        XCTAssertFalse(try XCTUnwrap(library.workflow("dispatch")).isEnabled, "a replaced workflow is turned off again")
    }

    func testImportRefusesScriptsOutsideTheWorkflow() throws {
        let evil = Self.dispatchJSON.replacingOccurrences(of: "\"search.sh\"", with: "\"../../../usr/bin/evil\"")
        XCTAssertThrowsError(try library().install(from: try unpacked(evil))) { error in
            guard case .invalid = error as? WorkflowLibrary.ImportError else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(library().workflows, [])
    }

    func testBrokenManifestsAreListedNotLoaded() throws {
        let folder = root.appendingPathComponent("Workflows/bad", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #"{"id": "bad", "name": "Bad", "nodes": []}"#.write(to: folder.appendingPathComponent("workflow.json"), atomically: true, encoding: .utf8)
        let library = library()
        XCTAssertEqual(library.workflows, [])
        XCTAssertEqual(library.broken.first?.problems, [#"workflow.json is missing "connections""#])
    }
}

private final class FakeFilter: WorkflowFiltering {
    var requests: [WorkflowFilterRequest] = []
    var completions: [(Result<WorkflowFilterOutput, WorkflowError>) -> Void] = []
    var cancelled = false

    func filter(_ request: WorkflowFilterRequest, completion: @escaping (Result<WorkflowFilterOutput, WorkflowError>) -> Void) {
        requests.append(request)
        completions.append(completion)
    }

    func cancel() { cancelled = true }

    func complete(_ output: WorkflowFilterOutput, request: WorkflowFilterRequest? = nil) {
        let index = request.flatMap { requests.firstIndex(of: $0) } ?? completions.count - 1
        completions[index](.success(output))
    }
}

private final class FakeEffects: WorkflowEffects {
    var opened: [URL] = []
    var copied: [String] = []
    var pasted: [String] = []
    var notifications: [(title: String, text: String?)] = []
    var formsShown: [String] = []
    var formValues: [String: String]? = [:]
    var scriptOutput = ""
    var scriptInputs: [WorkflowInput] = []
    var errors: [WorkflowError] = []

    func runScript(_ script: URL, workflow: Workflow, input: WorkflowInput, completion: @escaping (Result<String, WorkflowError>) -> Void) {
        scriptInputs.append(input)
        completion(.success(scriptOutput))
    }

    func showForm(_ node: WorkflowNode, workflow: Workflow, input: WorkflowInput, completion: @escaping ([String: String]?) -> Void) {
        formsShown.append(node.id)
        completion(formValues)
    }

    func openURL(_ url: URL) { opened.append(url) }
    func copy(_ text: String) { copied.append(text) }
    func paste(_ text: String) { pasted.append(text) }
    func notify(title: String, text: String?) { notifications.append((title, text)) }
    func largeType(_ text: String) {}
    func report(_ error: WorkflowError, workflow: Workflow, node: WorkflowNode) { errors.append(error) }
}
