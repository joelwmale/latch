import Foundation

public struct RunningApp: Sendable, Hashable {
    public let name: String
    public let bundleID: String?
    public let path: String?
    public let pid: Int32

    public init(name: String, bundleID: String?, path: String?, pid: Int32) {
        self.name = name
        self.bundleID = bundleID
        self.path = path
        self.pid = pid
    }
}

public struct SystemCommand: Sendable, Hashable {
    public enum Action: String, Sendable {
        case lock, sleep, sleepDisplays, screenSaver, restart, shutDown, logOut, emptyTrash, ejectAll
        case quitAll, quitApp, forceQuitApp
        case toggleDarkMode, hideOthers, hideAll, toggleMute
        case latchSettings, welcomeTour
    }

    /// Also the key usage and query memory are recorded under.
    public let id: String
    public let name: String
    public let keywords: [String]
    /// SF Symbol shown when there is no app icon to show.
    public let symbol: String
    public let action: Action
    public let target: RunningApp?

    /// Destructive or hard to undo: needs a second Return.
    public var needsConfirmation: Bool {
        switch action {
        case .restart, .shutDown, .logOut, .emptyTrash, .quitAll, .forceQuitApp: true
        default: false
        }
    }

    public init(id: String, name: String, keywords: [String] = [], symbol: String, action: Action, target: RunningApp? = nil) {
        self.id = id
        self.name = name
        self.keywords = keywords
        self.symbol = symbol
        self.action = action
        self.target = target
    }

    public static let builtIn: [SystemCommand] = [
        SystemCommand(id: "command:lock", name: "Lock", keywords: ["lock screen"], symbol: "lock.fill", action: .lock),
        SystemCommand(id: "command:sleep", name: "Sleep", symbol: "moon.fill", action: .sleep),
        SystemCommand(id: "command:sleepdisplays", name: "Sleep Displays", keywords: ["display off"], symbol: "display", action: .sleepDisplays),
        SystemCommand(id: "command:screensaver", name: "Start Screen Saver", keywords: ["screensaver"], symbol: "sparkles.tv", action: .screenSaver),
        SystemCommand(id: "command:restart", name: "Restart", keywords: ["reboot"], symbol: "arrow.clockwise", action: .restart),
        SystemCommand(id: "command:shutdown", name: "Shut Down", keywords: ["shutdown", "power off"], symbol: "power", action: .shutDown),
        SystemCommand(id: "command:logout", name: "Log Out", keywords: ["logout", "sign out"], symbol: "rectangle.portrait.and.arrow.right", action: .logOut),
        SystemCommand(id: "command:emptytrash", name: "Empty Trash", symbol: "trash", action: .emptyTrash),
        SystemCommand(id: "command:ejectall", name: "Eject All Disks", keywords: ["eject"], symbol: "eject.fill", action: .ejectAll),
        SystemCommand(id: "command:quitall", name: "Quit All Apps", symbol: "xmark.circle", action: .quitAll),
        SystemCommand(id: "command:darkmode", name: "Toggle Dark Mode", keywords: ["dark mode", "light mode", "appearance"], symbol: "circle.lefthalf.filled", action: .toggleDarkMode),
        SystemCommand(id: "command:hideothers", name: "Hide Other Apps", keywords: ["hide others"], symbol: "eye.slash", action: .hideOthers),
        SystemCommand(id: "command:hideall", name: "Hide All Apps", keywords: ["show desktop", "desktop"], symbol: "menubar.dock.rectangle", action: .hideAll),
        SystemCommand(id: "command:latchsettings", name: "Latch Settings", keywords: ["preferences", "latch preferences"], symbol: "gearshape.fill", action: .latchSettings),
        SystemCommand(id: "command:welcometour", name: "Latch Welcome Tour", keywords: ["onboarding"], symbol: "sparkles", action: .welcomeTour),
        SystemCommand(id: "command:mute", name: "Toggle Mute", keywords: ["mute", "unmute", "sound off"], symbol: "speaker.slash.fill", action: .toggleMute),
    ]
}

public struct CommandResult: Sendable, Equatable {
    public let command: SystemCommand
    public let score: Double
}

/// Ranks system commands with the same text tiers and learned boosts as apps.
/// "quit <app>" and "force quit <app>" list running apps. Main-thread only.
public final class CommandIndex {
    struct Prepared {
        let command: SystemCommand
        let name: NormalizedText
        let keywords: [NormalizedText]
    }

    private let usage: UsageStore
    private let memory: QueryMemory?
    private let runningApps: () -> [RunningApp]
    private let builtIn: [Prepared]

    public init(usage: UsageStore, memory: QueryMemory? = nil, commands: [SystemCommand] = SystemCommand.builtIn,
                runningApps: @escaping () -> [RunningApp]) {
        self.usage = usage
        self.memory = memory
        self.runningApps = runningApps
        builtIn = commands.map(Self.prepare)
    }

    static func prepare(_ command: SystemCommand) -> Prepared {
        Prepared(command: command, name: NormalizedText(command.name), keywords: command.keywords.map(NormalizedText.init))
    }

    public func search(_ text: String) -> [CommandResult] {
        let query = NormalizedText(text)
        guard query.compact.count >= 2 else { return [] }
        let learned = memory?.scores(normalizedQuery: QueryMemory.normalize(text)) ?? [:]
        var candidates = builtIn
        let lowered = text.lowercased().trimmingCharacters(in: .whitespaces)
        if lowered.hasPrefix("quit ") || lowered.hasPrefix("force") {
            candidates += appCommands(force: lowered.hasPrefix("force"))
        }
        var results: [CommandResult] = []
        for entry in candidates {
            var best = Matcher.match(query, entry.name)
            for keyword in entry.keywords {
                if let m = Matcher.match(query, keyword, isAlias: true), m.score > (best?.score ?? 0) { best = m }
            }
            guard let best else { continue }
            let id = entry.command.id
            let score = best.score + Ranking.usageBoost(usage.score(for: id)) + Ranking.queryBoost(learned[id] ?? 0)
            results.append(CommandResult(command: entry.command, score: score))
        }
        return results.sorted { $0.score > $1.score }
    }

    private func appCommands(force: Bool) -> [Prepared] {
        runningApps().map { app in
            let key = app.bundleID?.lowercased() ?? "\(app.pid)"
            let command = force
                ? SystemCommand(id: "command:forcequit:\(key)", name: "Force Quit \(app.name)", symbol: "xmark.octagon",
                                action: .forceQuitApp, target: app)
                : SystemCommand(id: "command:quit:\(key)", name: "Quit \(app.name)", symbol: "xmark.circle",
                                action: .quitApp, target: app)
            return Self.prepare(command)
        }
    }
}
