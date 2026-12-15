import Foundation

/// What running a workflow does to the outside world. The app supplies the real ones; tests
/// record them.
public protocol WorkflowEffects: AnyObject {
    func runScript(_ script: URL, workflow: Workflow, input: WorkflowInput,
                   completion: @escaping (Result<String, WorkflowError>) -> Void)
    /// Shows the form and calls back with the field values, or nil if the user cancelled.
    func showForm(_ node: WorkflowNode, workflow: Workflow, input: WorkflowInput,
                  completion: @escaping ([String: String]?) -> Void)
    func openURL(_ url: URL)
    func copy(_ text: String)
    func paste(_ text: String)
    func notify(title: String, text: String?)
    func largeType(_ text: String)
    func report(_ error: WorkflowError, workflow: Workflow, node: WorkflowNode)
}

/// Walks a workflow's graph from the input the user activated. Main-thread only.
public final class WorkflowExecutor {
    private weak var effects: WorkflowEffects?

    public init(effects: WorkflowEffects) {
        self.effects = effects
    }

    /// Follows the connections out of `triggerID` that carry `modifier` (none for plain
    /// Return). False when there are none, so nothing happens.
    @discardableResult
    public func start(_ workflow: Workflow, from triggerID: String, modifier: WorkflowModifier?, input: WorkflowInput) -> Bool {
        let next = workflow.manifest.connections.filter { $0.from == triggerID && $0.modifier == modifier }
        guard !next.isEmpty else { return false }
        for connection in next {
            run(connection.to, in: workflow, input: input, visited: [triggerID])
        }
        return true
    }

    /// Input for activating a script filter row: its arg and variables, or those of the
    /// modifier held.
    public static func input(for item: WorkflowItem, filterVariables: [String: String], workflow: Workflow,
                             modifier: WorkflowModifier?) -> WorkflowInput {
        let override = modifier.flatMap { item.mods[$0] }
        var variables = workflow.variables.merging(filterVariables) { _, new in new }
        variables.merge(item.variables) { _, new in new }
        variables.merge(override?.variables ?? [:]) { _, new in new }
        return WorkflowInput(query: override?.arg ?? item.arg ?? item.title, variables: variables)
    }

    private func run(_ nodeID: String, in workflow: Workflow, input: WorkflowInput, visited: Set<String>) {
        // A cycle would run forever; each node runs at most once per activation path.
        guard !visited.contains(nodeID), let node = workflow.manifest.node(nodeID), let effects else { return }
        let visited = visited.union([nodeID])
        let next: (WorkflowInput) -> Void = { [weak self] output in
            for connection in workflow.manifest.connections where connection.from == nodeID {
                self?.run(connection.to, in: workflow, input: output, visited: visited)
            }
        }
        switch node.type {
        case .keyword, .scriptFilter:
            next(input)
        case .form:
            effects.showForm(node, workflow: workflow, input: input) { values in
                guard let values else { return }
                next(WorkflowInput(query: input.query, variables: input.variables.merging(values) { _, new in new }))
            }
        case .script:
            guard let path = node.script, let url = workflow.scriptURL(path) else {
                effects.report(.cannotRun("The script must be inside the workflow's folder"), workflow: workflow, node: node)
                return
            }
            effects.runScript(url, workflow: workflow, input: input) { [weak effects] result in
                switch result {
                case .success(let output): next(WorkflowOutputParser.scriptOutput(output, input: input))
                case .failure(let error): effects?.report(error, workflow: workflow, node: node)
                }
            }
        case .openURL:
            let text = WorkflowTemplate.expand(node.url ?? "{query}", input: input, encodeForURL: true)
            guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme != nil else {
                effects.report(.badOutput("\"\(text)\" isn't a URL"), workflow: workflow, node: node)
                return
            }
            effects.openURL(url)
            next(input)
        case .copy:
            effects.copy(WorkflowTemplate.expand(node.text ?? "{query}", input: input))
            next(input)
        case .paste:
            effects.paste(WorkflowTemplate.expand(node.text ?? "{query}", input: input))
            next(input)
        case .notify:
            let title = WorkflowTemplate.expand(node.title ?? workflow.name, input: input)
            let text = WorkflowTemplate.expand(node.text ?? "{query}", input: input)
            effects.notify(title: title, text: text.isEmpty ? nil : text)
            next(input)
        case .largeType:
            effects.largeType(WorkflowTemplate.expand(node.text ?? "{query}", input: input))
            next(input)
        }
    }
}
