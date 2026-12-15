import Foundation

/// Runs a workflow's scripts as separate processes: the query as the first argument, the
/// variables and secrets as environment variables, and `{"query", "variables"}` on stdin.
public final class ScriptRunner: @unchecked Sendable {
    public final class Handle: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        func attach(_ process: Process) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !cancelled else { return false }
            self.process = process
            return true
        }

        public func cancel() {
            lock.lock()
            cancelled = true
            let process = process
            lock.unlock()
            if let process, process.isRunning { process.terminate() }
        }

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }
    }

    public static let defaultTimeout: TimeInterval = 10
    static let maxOutput = 4 * 1024 * 1024
    public static let fallbackPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    private let pathLock = NSLock()
    private var _path: String

    public init(path: String = ScriptRunner.fallbackPath) {
        _path = path
    }

    /// The PATH scripts see. Apps started from the Dock get a bare one, so Latch asks the
    /// login shell for the user's.
    public var path: String {
        get { pathLock.lock(); defer { pathLock.unlock() }; return _path }
        set { pathLock.lock(); _path = newValue; pathLock.unlock() }
    }

    /// Reads the PATH an interactive login shell sets up. Slow: call off the main thread.
    public static func loginShellPath() -> String? {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-i", "-l", "-c", "printf '__LATCH_PATH__%s__END__' \"$PATH\""]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: deadline)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        guard let text = String(data: data, encoding: .utf8),
              let start = text.range(of: "__LATCH_PATH__"), let end = text.range(of: "__END__", range: start.upperBound..<text.endIndex) else { return nil }
        let path = String(text[start.upperBound..<end.lowerBound])
        return path.isEmpty ? nil : path
    }

    /// Interpreter and arguments for a script, chosen by its extension so scripts need no
    /// executable bit or shebang.
    func command(for script: URL) -> (executable: URL, arguments: [String])? {
        let interpreters = ["py": "python3", "js": "node", "mjs": "node", "php": "php", "rb": "ruby", "pl": "perl"]
        switch script.pathExtension.lowercased() {
        case "sh", "bash": return (URL(fileURLWithPath: "/bin/bash"), [script.path])
        case "zsh": return (URL(fileURLWithPath: "/bin/zsh"), [script.path])
        case let ext where interpreters[ext] != nil:
            guard let interpreter = which(interpreters[ext]!) else { return nil }
            return (interpreter, [script.path])
        default:
            if FileManager.default.isExecutableFile(atPath: script.path) { return (script, []) }
            return (URL(fileURLWithPath: "/bin/zsh"), [script.path])
        }
    }

    func which(_ name: String) -> URL? {
        for directory in path.split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(directory)).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    /// Runs `script` and calls `completion` on the main queue with its stdout. A cancelled run
    /// never calls back.
    @discardableResult
    public func run(_ script: URL, workflow: Workflow, input: WorkflowInput, secrets: [String: String],
                    timeout: TimeInterval = ScriptRunner.defaultTimeout,
                    completion: @escaping (Result<String, WorkflowError>) -> Void) -> Handle {
        let handle = Handle()
        guard let command = command(for: script) else {
            let name = script.pathExtension
            DispatchQueue.main.async { completion(.failure(.cannotRun("Can't find an interpreter for .\(name) scripts on your PATH"))) }
            return handle
        }
        let environment = environment(workflow: workflow, input: input, secrets: secrets)
        let stdin = (try? JSONSerialization.data(withJSONObject: ["query": input.query, "variables": input.variables])) ?? Data()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Self.execute(command, query: input.query, environment: environment, stdin: stdin,
                                      directory: workflow.folder, timeout: timeout, handle: handle)
            guard !handle.isCancelled else { return }
            DispatchQueue.main.async {
                guard !handle.isCancelled else { return }
                completion(result)
            }
        }
        return handle
    }

    func environment(workflow: Workflow, input: WorkflowInput, secrets: [String: String]) -> [String: String] {
        let inherited = ProcessInfo.processInfo.environment
        var environment: [String: String] = [:]
        for key in ["HOME", "USER", "LOGNAME", "LANG", "TMPDIR", "SHELL"] { environment[key] = inherited[key] }
        environment["LANG"] = environment["LANG"] ?? "en_US.UTF-8"
        environment["PATH"] = path
        for (key, value) in input.variables where Self.isEnvironmentName(key) { environment[key] = value }
        for (key, value) in secrets where Self.isEnvironmentName(key) { environment[key] = value }
        let data = Storage.directory.appendingPathComponent("WorkflowData/\(workflow.id)", isDirectory: true)
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        environment["LATCH_QUERY"] = input.query
        environment["LATCH_WORKFLOW_ID"] = workflow.id
        environment["LATCH_WORKFLOW_DIR"] = workflow.folder.path
        environment["LATCH_WORKFLOW_DATA"] = data.path
        return environment
    }

    static func isEnvironmentName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, first == "_" || CharacterSet.letters.contains(first) else { return false }
        return name.unicodeScalars.allSatisfy { $0 == "_" || ($0.isASCII && CharacterSet.alphanumerics.contains($0)) }
    }

    private static func execute(_ command: (executable: URL, arguments: [String]), query: String, environment: [String: String],
                                stdin: Data, directory: URL, timeout: TimeInterval, handle: Handle) -> Result<String, WorkflowError> {
        let process = Process()
        process.executableURL = command.executable
        process.arguments = command.arguments + [query]
        process.environment = environment
        process.currentDirectoryURL = directory
        let output = Pipe(), errors = Pipe(), input = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = input
        guard handle.attach(process) else { return .failure(.cannotRun("Cancelled")) }
        do {
            try process.run()
        } catch {
            return .failure(.cannotRun("Can't start \(command.executable.lastPathComponent): \(error.localizedDescription)"))
        }
        try? input.fileHandleForWriting.write(contentsOf: stdin)
        try? input.fileHandleForWriting.close()

        var timedOut = false
        let deadline = DispatchWorkItem {
            guard process.isRunning else { return }
            timedOut = true
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)

        let group = DispatchGroup()
        var stdout = Data(), stderr = Data()
        group.enter()
        DispatchQueue.global().async {
            stdout = readCapped(output.fileHandleForReading)
            group.leave()
        }
        group.enter()
        DispatchQueue.global().async {
            stderr = readCapped(errors.fileHandleForReading)
            group.leave()
        }
        process.waitUntilExit()
        group.wait()
        deadline.cancel()

        if timedOut { return .failure(.timedOut) }
        guard process.terminationStatus == 0 else {
            let message = String(decoding: stderr, as: UTF8.self)
                .split(whereSeparator: \.isNewline).last.map { String($0.prefix(200)) } ?? ""
            return .failure(.scriptFailed(message.isEmpty ? "The script exited with code \(process.terminationStatus)" : message))
        }
        return .success(String(decoding: stdout, as: UTF8.self))
    }

    private static func readCapped(_ handle: FileHandle) -> Data {
        var data = Data()
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            if data.count < maxOutput { data.append(chunk.prefix(maxOutput - data.count)) }
        }
        return data
    }
}
