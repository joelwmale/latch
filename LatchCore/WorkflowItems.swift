import Foundation

/// One row a script filter prints, in Alfred's Script Filter JSON format so existing scripts
/// work unchanged: `{"items": [{"title", "subtitle", "arg", "uid", "valid", "autocomplete",
/// "icon": {"path"}, "mods": {"cmd": {"arg", "subtitle", "valid", "variables"}}, "variables"}],
/// "variables": {}}`.
public struct WorkflowItem: Sendable, Equatable {
    public struct Override: Sendable, Equatable {
        public var arg: String?
        public var subtitle: String?
        public var valid: Bool?
        public var variables: [String: String]

        public init(arg: String? = nil, subtitle: String? = nil, valid: Bool? = nil, variables: [String: String] = [:]) {
            self.arg = arg
            self.subtitle = subtitle
            self.valid = valid
            self.variables = variables
        }
    }

    public var uid: String?
    public var title: String
    public var subtitle: String?
    public var arg: String?
    public var valid: Bool
    public var autocomplete: String?
    public var iconPath: String?
    public var mods: [WorkflowModifier: Override]
    public var variables: [String: String]

    public init(uid: String? = nil, title: String, subtitle: String? = nil, arg: String? = nil, valid: Bool = true,
                autocomplete: String? = nil, iconPath: String? = nil, mods: [WorkflowModifier: Override] = [:],
                variables: [String: String] = [:]) {
        self.uid = uid
        self.title = title
        self.subtitle = subtitle
        self.arg = arg
        self.valid = valid
        self.autocomplete = autocomplete
        self.iconPath = iconPath
        self.mods = mods
        self.variables = variables
    }

    public func subtitle(holding modifier: WorkflowModifier?) -> String? {
        guard let modifier, let override = mods[modifier], let subtitle = override.subtitle else { return subtitle }
        return subtitle
    }

    public func isValid(holding modifier: WorkflowModifier?) -> Bool {
        guard let modifier, let valid = mods[modifier]?.valid else { return valid }
        return valid
    }
}

public struct WorkflowFilterOutput: Sendable, Equatable {
    public var items: [WorkflowItem]
    public var variables: [String: String]

    public init(items: [WorkflowItem], variables: [String: String] = [:]) {
        self.items = items
        self.variables = variables
    }
}

public enum WorkflowOutputParser {
    public static let maxItems = 50

    public static func filterOutput(_ text: String) throws -> WorkflowFilterOutput {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let rawItems = object["items"] as? [Any] else {
            throw WorkflowError.badOutput("The script filter didn't print {\"items\": [...]}")
        }
        let items = rawItems.prefix(maxItems).compactMap { ($0 as? [String: Any]).flatMap(item) }
        return WorkflowFilterOutput(items: items, variables: variables(object["variables"]))
    }

    /// What a Run Script node passes on: plain text becomes the query; JSON with `arg` or
    /// `variables` (or Alfred's `{"alfredworkflow": {...}}`) sets them.
    public static func scriptOutput(_ text: String, input: WorkflowInput) -> WorkflowInput {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), var object = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [String: Any] else {
            return WorkflowInput(query: trimmed, variables: input.variables)
        }
        if let inner = object["alfredworkflow"] as? [String: Any] { object = inner }
        guard object["arg"] != nil || object["variables"] != nil else {
            return WorkflowInput(query: trimmed, variables: input.variables)
        }
        let merged = input.variables.merging(variables(object["variables"])) { _, new in new }
        return WorkflowInput(query: scalar(object["arg"]) ?? input.query, variables: merged)
    }

    /// Picker options: `["a", "b"]`, `[{"title", "value"}]` or Alfred-style `{"items": [...]}`
    /// with `title` and `arg`.
    public static func formOptions(_ text: String) -> [WorkflowFormOption] {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else {
            return text.split(whereSeparator: \.isNewline).map { WorkflowFormOption(title: String($0), value: String($0)) }
        }
        let list = (object as? [Any]) ?? ((object as? [String: Any])?["items"] as? [Any]) ?? []
        return list.compactMap { entry in
            if let text = entry as? String { return WorkflowFormOption(title: text, value: text) }
            guard let dict = entry as? [String: Any] else { return nil }
            let title = scalar(dict["title"])
            guard let value = scalar(dict["value"]) ?? scalar(dict["arg"]) ?? title else { return nil }
            return WorkflowFormOption(title: title ?? value, value: value)
        }
    }

    static func item(_ dict: [String: Any]) -> WorkflowItem? {
        guard let title = scalar(dict["title"]), !title.isEmpty else { return nil }
        var mods: [WorkflowModifier: WorkflowItem.Override] = [:]
        for (key, value) in (dict["mods"] as? [String: Any]) ?? [:] {
            guard let modifier = WorkflowModifier(rawValue: key), let mod = value as? [String: Any] else { continue }
            mods[modifier] = WorkflowItem.Override(arg: scalar(mod["arg"]), subtitle: scalar(mod["subtitle"]),
                                                   valid: mod["valid"] as? Bool, variables: variables(mod["variables"]))
        }
        return WorkflowItem(uid: scalar(dict["uid"]), title: title, subtitle: scalar(dict["subtitle"]), arg: scalar(dict["arg"]),
                            valid: (dict["valid"] as? Bool) ?? true, autocomplete: scalar(dict["autocomplete"]),
                            iconPath: scalar((dict["icon"] as? [String: Any])?["path"]), mods: mods,
                            variables: variables(dict["variables"]))
    }

    static func variables(_ value: Any?) -> [String: String] {
        guard let dict = value as? [String: Any] else { return [:] }
        return dict.compactMapValues(scalar)
    }

    static func scalar(_ value: Any?) -> String? {
        switch value {
        case let text as String: text
        case let number as NSNumber: number.stringValue
        case let list as [Any]: list.compactMap(scalar).joined(separator: "\t")
        default: nil
        }
    }
}
