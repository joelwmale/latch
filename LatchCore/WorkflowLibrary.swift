import Foundation

/// The workflows folder: one subfolder per workflow, each with a `workflow.json`. Which ones
/// are on, and the values the user set, live beside it in Latch's own settings, so a folder
/// can be shared without them.
public final class WorkflowLibrary {
    public struct Broken: Sendable, Equatable {
        public let folder: URL
        public let name: String?
        public let problems: [String]
    }

    struct Settings: Codable {
        var disabled: [String] = []
        var variables: [String: [String: String]] = [:]
    }

    public let directory: URL
    private let settingsURL: URL
    private var settings: Settings
    public private(set) var workflows: [Workflow] = []
    public private(set) var broken: [Broken] = []

    public static var defaultDirectory: URL { Storage.directory.appendingPathComponent("Workflows", isDirectory: true) }

    public init(directory: URL = WorkflowLibrary.defaultDirectory,
                settingsURL: URL = Storage.directory.appendingPathComponent("workflow-settings.json")) {
        self.directory = directory
        self.settingsURL = settingsURL
        settings = JSONFile.read(Settings.self, from: settingsURL) ?? Settings()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        reload()
    }

    public func reload() {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey],
                                                                    options: [.skipsHiddenFiles])) ?? []
        var loaded: [Workflow] = []
        var broken: [Broken] = []
        var ids = Set<String>()
        for folder in folders.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            let manifestURL = folder.appendingPathComponent(WorkflowManifest.fileName)
            guard FileManager.default.fileExists(atPath: manifestURL.path) else { continue }
            switch Self.readManifest(manifestURL) {
            case .failure(let error):
                broken.append(Broken(folder: folder, name: nil, problems: [error.message]))
            case .success(let manifest):
                var problems = manifest.problems()
                if ids.contains(manifest.id) { problems.append("Another workflow already uses the id \"\(manifest.id)\".") }
                guard problems.isEmpty else {
                    broken.append(Broken(folder: folder, name: manifest.name, problems: problems))
                    continue
                }
                ids.insert(manifest.id)
                loaded.append(Workflow(manifest: manifest, folder: folder, isEnabled: !settings.disabled.contains(manifest.id),
                                       userVariables: settings.variables[manifest.id] ?? [:]))
            }
        }
        workflows = loaded
        self.broken = broken
    }

    public func workflow(_ id: String) -> Workflow? { workflows.first { $0.id == id } }

    public func setEnabled(_ enabled: Bool, for id: String) {
        settings.disabled.removeAll { $0 == id }
        if !enabled { settings.disabled.append(id) }
        save()
    }

    public func setVariable(_ name: String, to value: String, for id: String) {
        settings.variables[id, default: [:]][name] = value
        save()
    }

    private func save() {
        JSONFile.write(settings, to: settingsURL)
        reload()
    }

    static func readManifest(_ url: URL) -> Result<WorkflowManifest, WorkflowError> {
        guard let data = try? Data(contentsOf: url) else { return .failure(.cannotRun("Can't read workflow.json")) }
        do {
            return .success(try JSONDecoder().decode(WorkflowManifest.self, from: data))
        } catch let DecodingError.keyNotFound(key, context) {
            return .failure(.badOutput("workflow.json is missing \"\((context.codingPath + [key]).map(\.stringValue).joined(separator: "."))\""))
        } catch let DecodingError.dataCorrupted(context) {
            return .failure(.badOutput("workflow.json isn't valid: \(context.debugDescription)"))
        } catch let DecodingError.typeMismatch(_, context) {
            return .failure(.badOutput("workflow.json has the wrong type at \"\(context.codingPath.map(\.stringValue).joined(separator: "."))\""))
        } catch {
            return .failure(.badOutput("workflow.json isn't valid"))
        }
    }

    // MARK: - Import

    public enum ImportError: Error, Equatable {
        case noManifest
        case invalid([String])
        case alreadyInstalled(id: String, name: String)

        public var message: String {
            switch self {
            case .noManifest: "This isn't a Latch workflow: there's no workflow.json in it."
            case .invalid(let problems): problems.joined(separator: "\n")
            case .alreadyInstalled(_, let name): "\(name) is already installed."
            }
        }
    }

    /// Finds the workflow in an unpacked export: `workflow.json` at the top or one folder down.
    public static func manifestFolder(in unpacked: URL) -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: unpacked.appendingPathComponent(WorkflowManifest.fileName).path) { return unpacked }
        let children = (try? fm.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return children.first { fm.fileExists(atPath: $0.appendingPathComponent(WorkflowManifest.fileName).path) }
    }

    /// Copies an unpacked workflow into the library, turned off until the user has looked at
    /// what it runs. Returns its id.
    @discardableResult
    public func install(from unpacked: URL, replacing: Bool = false) throws -> String {
        guard let source = Self.manifestFolder(in: unpacked) else { throw ImportError.noManifest }
        let manifest: WorkflowManifest
        switch Self.readManifest(source.appendingPathComponent(WorkflowManifest.fileName)) {
        case .failure(let error): throw ImportError.invalid([error.message])
        case .success(let read): manifest = read
        }
        let problems = manifest.problems()
        guard problems.isEmpty else { throw ImportError.invalid(problems) }
        let fm = FileManager.default
        let destination = directory.appendingPathComponent(manifest.id, isDirectory: true)
        let existing = workflow(manifest.id)?.folder
        if existing != nil || fm.fileExists(atPath: destination.path) {
            guard replacing else { throw ImportError.alreadyInstalled(id: manifest.id, name: manifest.name) }
            if let existing { try fm.removeItem(at: existing) }
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        }
        try fm.copyItem(at: source, to: destination)
        settings.disabled.removeAll { $0 == manifest.id }
        settings.disabled.append(manifest.id)
        save()
        return manifest.id
    }

    public func remove(_ id: String) throws {
        guard let workflow = workflow(id) else { return }
        try FileManager.default.trashItem(at: workflow.folder, resultingItemURL: nil)
        settings.disabled.removeAll { $0 == id }
        settings.variables[id] = nil
        save()
    }
}

/// A row for a workflow in the panel.
public struct WorkflowResult: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// A keyword input. `argument` is what was typed after the keyword.
        case keyword(argument: String)
        /// A script filter's keyword, not yet typed in full: Return completes it.
        case filterTrigger
        /// A row a script filter printed.
        case filterItem(WorkflowItem)
        case loading
        case failed(String)
    }

    public let workflowID: String
    public let workflowName: String
    public let nodeID: String
    public let kind: Kind
    public let title: String
    public let subtitle: String?
    public let score: Double
    public let iconURL: URL?
    /// What Return types into the field, for rows that complete a keyword.
    public let autocomplete: String?
    /// Variables the script filter printed for all its rows.
    public let filterVariables: [String: String]

    public init(workflowID: String, workflowName: String, nodeID: String, kind: Kind, title: String, subtitle: String?,
                score: Double = 0, iconURL: URL? = nil, autocomplete: String? = nil, filterVariables: [String: String] = [:]) {
        self.workflowID = workflowID
        self.workflowName = workflowName
        self.nodeID = nodeID
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.score = score
        self.iconURL = iconURL
        self.autocomplete = autocomplete
        self.filterVariables = filterVariables
    }

    public var id: String {
        switch kind {
        case .filterItem(let item): "workflow:\(workflowID):\(nodeID):item:\(item.uid ?? item.title)"
        default: "workflow:\(workflowID):\(nodeID)"
        }
    }

    /// Usage is learned for inputs, and for script filter rows that carry a `uid`, as Alfred does.
    public var usageKey: String? {
        switch kind {
        case .keyword, .filterTrigger: "workflow:\(workflowID):\(nodeID)"
        case .filterItem(let item): item.uid.map { "workflow:\(workflowID):\(nodeID):\($0)" }
        case .loading, .failed: nil
        }
    }
}

public struct WorkflowFilterRequest: Sendable, Equatable {
    public let workflowID: String
    public let nodeID: String
    public let argument: String

    public init(workflowID: String, nodeID: String, argument: String) {
        self.workflowID = workflowID
        self.nodeID = nodeID
        self.argument = argument
    }
}

public protocol WorkflowFiltering: AnyObject {
    func filter(_ request: WorkflowFilterRequest, completion: @escaping (Result<WorkflowFilterOutput, WorkflowError>) -> Void)
    func cancel()
}

/// Matches typed text to workflow inputs. Main-thread only.
public final class WorkflowIndex {
    private struct Trigger {
        let workflow: Workflow
        let node: WorkflowNode
        let keyword: String
        let normalizedKeyword: NormalizedText
        let normalizedTitle: NormalizedText?
    }

    private let usage: UsageStore
    private let memory: QueryMemory?
    private var triggers: [Trigger] = []
    public private(set) var workflows: [Workflow] = []

    public init(usage: UsageStore, memory: QueryMemory? = nil) {
        self.usage = usage
        self.memory = memory
    }

    public func update(_ workflows: [Workflow]) {
        self.workflows = workflows
        triggers = workflows.filter(\.isEnabled).flatMap { workflow in
            workflow.manifest.nodes.filter(\.isTrigger).compactMap { node -> Trigger? in
                let keyword = (node.keyword ?? "").trimmingCharacters(in: .whitespaces).lowercased()
                guard !keyword.isEmpty else { return nil }
                return Trigger(workflow: workflow, node: node, keyword: keyword, normalizedKeyword: NormalizedText(keyword),
                               normalizedTitle: node.title.map(NormalizedText.init))
            }
        }
    }

    public func workflow(_ id: String) -> Workflow? { workflows.first { $0.id == id && $0.isEnabled } }

    /// The script filter whose keyword the query starts with, and what follows it. A longer
    /// keyword input the query also starts with ("dispatch new" over "dispatch") wins.
    public func activeFilter(for query: String) -> WorkflowFilterRequest? {
        let lowered = query.lowercased()
        guard let longest = triggers.compactMap({ trigger -> (Trigger, String)? in
            guard let argument = Self.argument(in: lowered, original: query, keyword: trigger.keyword, mode: trigger.node.argumentMode) else { return nil }
            return (trigger, argument)
        }).max(by: { $0.0.keyword.count < $1.0.keyword.count }),
              longest.0.node.type == .scriptFilter else { return nil }
        return WorkflowFilterRequest(workflowID: longest.0.workflow.id, nodeID: longest.0.node.id, argument: longest.1)
    }

    /// Text after `keyword` when the query is the keyword itself or the keyword and a space.
    static func argument(in lowered: String, original: String, keyword: String, mode: WorkflowNode.Argument) -> String? {
        guard mode != .none else { return nil }
        if lowered == keyword { return mode == .required ? nil : "" }
        guard lowered.hasPrefix(keyword + " ") else { return nil }
        let argument = String(original.dropFirst(keyword.count + 1))
        if mode == .required, argument.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
        return argument
    }

    /// Inputs matching the query, scored like commands.
    public func search(_ query: String) -> [WorkflowResult] {
        let normalized = NormalizedText(query)
        guard normalized.compact.count >= 2 else { return [] }
        let lowered = query.lowercased()
        let learned = memory?.scores(normalizedQuery: QueryMemory.normalize(query)) ?? [:]
        var results: [WorkflowResult] = []
        for trigger in triggers {
            let key = "workflow:\(trigger.workflow.id):\(trigger.node.id)"
            let boost = Ranking.usageBoost(usage.score(for: key)) + Ranking.queryBoost(learned[key] ?? 0)
            let argument = Self.argument(in: lowered, original: query, keyword: trigger.keyword,
                                         mode: trigger.node.type == .keyword ? trigger.node.argumentMode : .none)
            let score: Double
            if argument != nil {
                score = Matcher.match(trigger.normalizedKeyword, trigger.normalizedKeyword)?.score ?? 0
            } else {
                var best = Matcher.match(normalized, trigger.normalizedKeyword, isAlias: true)
                if let title = trigger.normalizedTitle, let match = Matcher.match(normalized, title), match.score > (best?.score ?? 0) {
                    best = match
                }
                guard let best else { continue }
                score = best.score
            }
            results.append(result(for: trigger, argument: argument ?? "", score: score + boost))
        }
        return results.sorted { $0.score > $1.score }
    }

    private func result(for trigger: Trigger, argument: String, score: Double) -> WorkflowResult {
        let input = WorkflowInput(query: argument, variables: trigger.workflow.variables)
        let node = trigger.node
        let title = WorkflowTemplate.expand(node.title ?? trigger.workflow.name, input: input)
        let subtitle = node.subtitle.map { WorkflowTemplate.expand($0, input: input) }
        let completesKeyword = node.type == .scriptFilter || (node.argumentMode == .required && argument.isEmpty)
        return WorkflowResult(workflowID: trigger.workflow.id, workflowName: trigger.workflow.name, nodeID: node.id,
                              kind: node.type == .scriptFilter ? .filterTrigger : .keyword(argument: argument),
                              title: title, subtitle: subtitle, score: score, iconURL: trigger.workflow.iconURL,
                              autocomplete: completesKeyword ? (node.keyword ?? trigger.keyword) + " " : nil)
    }

    /// Rows for a script filter's output.
    public func rows(for request: WorkflowFilterRequest, output: WorkflowFilterOutput) -> [WorkflowResult] {
        guard let workflow = workflow(request.workflowID) else { return [] }
        return output.items.map { item in
            WorkflowResult(workflowID: workflow.id, workflowName: workflow.name, nodeID: request.nodeID, kind: .filterItem(item),
                           title: item.title, subtitle: item.subtitle,
                           iconURL: item.iconPath.flatMap { workflow.scriptURL($0) } ?? workflow.iconURL,
                           autocomplete: item.autocomplete, filterVariables: output.variables)
        }
    }

    public func placeholder(for request: WorkflowFilterRequest, error: WorkflowError?) -> WorkflowResult? {
        guard let workflow = workflow(request.workflowID), let node = workflow.manifest.node(request.nodeID) else { return nil }
        let title = node.title ?? workflow.name
        if let error {
            return WorkflowResult(workflowID: workflow.id, workflowName: workflow.name, nodeID: node.id, kind: .failed(error.message),
                                  title: title, subtitle: error.message, iconURL: workflow.iconURL)
        }
        return WorkflowResult(workflowID: workflow.id, workflowName: workflow.name, nodeID: node.id, kind: .loading,
                              title: title, subtitle: node.placeholder ?? "Loading…", iconURL: workflow.iconURL)
    }
}
