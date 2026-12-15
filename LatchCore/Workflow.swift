import Foundation

/// A key held with Return, choosing which connection out of a trigger runs.
public enum WorkflowModifier: String, Codable, Sendable, CaseIterable {
    case cmd, alt, ctrl, shift
}

public struct WorkflowSecret: Codable, Sendable, Equatable {
    public var key: String
    public var label: String?

    public init(key: String, label: String? = nil) {
        self.key = key
        self.label = label
    }
}

public struct WorkflowFormOption: Codable, Sendable, Equatable {
    public var title: String
    public var value: String

    public init(title: String, value: String) {
        self.title = title
        self.value = value
    }

    /// Either a bare string or `{"title", "value"}`.
    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let text = try? single.decode(String.self) {
            title = text
            value = text
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let value = try container.decodeIfPresent(String.self, forKey: .value)
        let title = try container.decodeIfPresent(String.self, forKey: .title)
        guard let resolved = value ?? title else {
            throw DecodingError.dataCorruptedError(forKey: .value, in: container, debugDescription: "An option needs a title or a value")
        }
        self.value = resolved
        self.title = title ?? resolved
    }
}

public struct WorkflowFormField: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case text, multiline, picker
    }

    public var name: String
    public var label: String?
    public var type: Kind
    public var required: Bool?
    public var placeholder: String?
    /// May use `{query}` and `{var:name}`.
    public var `default`: String?
    public var options: [WorkflowFormOption]?
    /// A script in the workflow's folder that prints the options as JSON.
    public var optionsScript: String?

    public init(name: String, label: String? = nil, type: Kind = .text, required: Bool? = nil, placeholder: String? = nil,
                default: String? = nil, options: [WorkflowFormOption]? = nil, optionsScript: String? = nil) {
        self.name = name
        self.label = label
        self.type = type
        self.required = required
        self.placeholder = placeholder
        self.default = `default`
        self.options = options
        self.optionsScript = optionsScript
    }

    public var isRequired: Bool { required ?? false }
    public var displayLabel: String { label ?? name.capitalized }
}

public struct WorkflowNode: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// Inputs, typed in the panel.
        case keyword, scriptFilter
        /// Steps.
        case form, script
        /// Outputs.
        case openURL, copy, paste, notify, largeType
    }

    public enum Argument: String, Codable, Sendable {
        case none, optional, required
    }

    public var id: String
    public var type: Kind
    public var keyword: String?
    public var title: String?
    public var subtitle: String?
    public var argument: Argument?
    public var script: String?
    public var url: String?
    public var text: String?
    public var placeholder: String?
    public var fields: [WorkflowFormField]?

    public init(id: String, type: Kind, keyword: String? = nil, title: String? = nil, subtitle: String? = nil,
                argument: Argument? = nil, script: String? = nil, url: String? = nil, text: String? = nil,
                placeholder: String? = nil, fields: [WorkflowFormField]? = nil) {
        self.id = id
        self.type = type
        self.keyword = keyword
        self.title = title
        self.subtitle = subtitle
        self.argument = argument
        self.script = script
        self.url = url
        self.text = text
        self.placeholder = placeholder
        self.fields = fields
    }

    public var isTrigger: Bool { type == .keyword || type == .scriptFilter }

    /// A keyword with no argument setting takes none; a script filter takes an optional one.
    public var argumentMode: Argument {
        argument ?? (type == .scriptFilter ? .optional : .none)
    }
}

public struct WorkflowConnection: Codable, Sendable, Equatable {
    public var from: String
    public var to: String
    public var modifier: WorkflowModifier?

    public init(from: String, to: String, modifier: WorkflowModifier? = nil) {
        self.from = from
        self.to = to
        self.modifier = modifier
    }
}

/// `workflow.json` at the top of a workflow's folder.
public struct WorkflowManifest: Codable, Sendable, Equatable {
    public static let fileName = "workflow.json"

    public var id: String
    public var name: String
    public var description: String?
    public var version: String?
    public var secrets: [WorkflowSecret]?
    /// Settings the user can change, with their defaults. Passed to scripts as environment
    /// variables and to templates as `{var:name}`.
    public var variables: [String: String]?
    public var nodes: [WorkflowNode]
    public var connections: [WorkflowConnection]

    public init(id: String, name: String, description: String? = nil, version: String? = nil, secrets: [WorkflowSecret]? = nil,
                variables: [String: String]? = nil, nodes: [WorkflowNode], connections: [WorkflowConnection]) {
        self.id = id
        self.name = name
        self.description = description
        self.version = version
        self.secrets = secrets
        self.variables = variables
        self.nodes = nodes
        self.connections = connections
    }

    public func node(_ id: String) -> WorkflowNode? { nodes.first { $0.id == id } }

    /// Every way the manifest can't run, for Settings to show.
    public func problems() -> [String] {
        var problems: [String] = []
        if !Self.isValidID(id) { problems.append("The id \"\(id)\" may only use letters, digits, dots, dashes and underscores.") }
        var seen = Set<String>()
        for node in nodes where !seen.insert(node.id).inserted {
            problems.append("Two nodes share the id \"\(node.id)\".")
        }
        for node in nodes {
            switch node.type {
            case .keyword, .scriptFilter:
                if (node.keyword ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
                    problems.append("\"\(node.id)\" needs a keyword.")
                }
            case .form:
                if (node.fields ?? []).isEmpty { problems.append("The form \"\(node.id)\" has no fields.") }
            case .openURL:
                if (node.url ?? "").isEmpty { problems.append("\"\(node.id)\" needs a url.") }
            default:
                break
            }
            if node.type == .scriptFilter || node.type == .script {
                guard let script = node.script, !script.isEmpty else {
                    problems.append("\"\(node.id)\" needs a script.")
                    continue
                }
                if !Self.isContainedPath(script) { problems.append("The script of \"\(node.id)\" must be inside the workflow's folder.") }
            }
            for field in node.fields ?? [] {
                if let script = field.optionsScript, !Self.isContainedPath(script) {
                    problems.append("The options script of \"\(field.name)\" must be inside the workflow's folder.")
                }
            }
        }
        for connection in connections {
            if node(connection.from) == nil || node(connection.to) == nil {
                problems.append("A connection from \"\(connection.from)\" to \"\(connection.to)\" names a node that doesn't exist.")
            }
        }
        return problems
    }

    static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && !id.hasPrefix(".")
            && id.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0) }
    }

    /// A relative path that can't climb out of the folder.
    static func isContainedPath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("~") else { return false }
        return !path.split(separator: "/").contains("..")
    }
}

/// A workflow on disk: its manifest, folder and whether the user has turned it on.
public struct Workflow: Sendable, Equatable {
    public let manifest: WorkflowManifest
    public let folder: URL
    public let isEnabled: Bool
    /// Values the user set in Settings, over the manifest's defaults.
    public let userVariables: [String: String]

    public init(manifest: WorkflowManifest, folder: URL, isEnabled: Bool = true, userVariables: [String: String] = [:]) {
        self.manifest = manifest
        self.folder = folder
        self.isEnabled = isEnabled
        self.userVariables = userVariables
    }

    public var id: String { manifest.id }
    public var name: String { manifest.name }

    public var variables: [String: String] {
        (manifest.variables ?? [:]).merging(userVariables) { _, user in user }
    }

    /// A script's URL, or nil when it would resolve outside the folder (for example through a
    /// symlink).
    public func scriptURL(_ path: String) -> URL? {
        guard WorkflowManifest.isContainedPath(path) else { return nil }
        let base = folder.resolvingSymlinksInPath().standardizedFileURL.path
        let url = folder.appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL
        guard url.path.hasPrefix(base + "/") else { return nil }
        return url
    }

    public var iconURL: URL? {
        let url = folder.appendingPathComponent("icon.png")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

/// What flows along a connection: the text a node passes on and the variables gathered so far.
public struct WorkflowInput: Sendable, Equatable {
    public var query: String
    public var variables: [String: String]

    public init(query: String, variables: [String: String] = [:]) {
        self.query = query
        self.variables = variables
    }
}

public enum WorkflowTemplate {
    /// Replaces `{query}` and `{var:name}`. In a URL, values are percent-encoded unless the
    /// placeholder is the whole template, which then holds a complete URL.
    public static func expand(_ template: String, input: WorkflowInput, encodeForURL: Bool = false) -> String {
        let trimmed = template.trimmingCharacters(in: .whitespaces)
        let isWholeValue = trimmed == "{query}" || (trimmed.hasPrefix("{var:") && trimmed.hasSuffix("}") && !trimmed.dropFirst().contains("{"))
        let encode = encodeForURL && !isWholeValue
        func value(_ raw: String) -> String {
            encode ? (raw.addingPercentEncoding(withAllowedCharacters: urlValueAllowed) ?? raw) : raw
        }
        var result = ""
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "{") {
            result += rest[..<open]
            guard let close = rest[open...].firstIndex(of: "}") else {
                result += rest[open...]
                return result
            }
            let name = rest[rest.index(after: open)..<close]
            if name == "query" {
                result += value(input.query)
            } else if name.hasPrefix("var:") {
                result += value(input.variables[String(name.dropFirst(4))] ?? "")
            } else {
                result += rest[open...close]
            }
            rest = rest[rest.index(after: close)...]
        }
        return result + rest
    }

    private static let urlValueAllowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&+=?#/")
        return set
    }()
}

public enum WorkflowError: Error, Equatable, Sendable {
    case scriptFailed(String)
    case timedOut
    case cannotRun(String)
    case badOutput(String)

    public var message: String {
        switch self {
        case .scriptFailed(let detail): detail.isEmpty ? "The script failed" : detail
        case .timedOut: "The script took too long"
        case .cannotRun(let detail): detail
        case .badOutput(let detail): detail
        }
    }
}
