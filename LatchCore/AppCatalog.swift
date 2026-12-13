import Foundation

/// The live index of installed apps: loaded from disk, reconciled against the filesystem,
/// and kept current from FSEvents. All filesystem work runs on a private serial queue;
/// changes are published on `callbackQueue`.
public final class AppCatalog {
    public enum Trigger: String, Sendable {
        case loaded, reconcile, fileEvent, retry
    }

    public struct Change: Sendable {
        public let records: [AppRecord]
        public let added: Set<String>
        public let removed: Set<String>
        public let updated: Set<String>
        public let trigger: Trigger
        /// When the FSEvents batch behind this change arrived (systemUptime), if any.
        public let eventReceivedAt: TimeInterval?
        /// When the index finished applying it (systemUptime).
        public let indexedAt: TimeInterval
    }

    public let roots: [ScanRoot]
    /// System Settings panes live here. Read during reconcile only: the folder is on the
    /// sealed system volume and changes only with an OS update.
    public let settingsDirectory: String?
    public var onChange: ((Change) -> Void)?

    private let queue = DispatchQueue(label: "latch.catalog", qos: .userInitiated)
    private let callbackQueue: DispatchQueue
    private let storeURL: URL?
    private let preferences: [String]
    private var records: [String: AppRecord] = [:]
    private var watcher: FSEventWatcher?
    private var retryAttempts: [String: Int] = [:]
    private var ignored: [String: BundleFingerprint] = [:]
    private var persistScheduled = false
    private var reconcileTimer: DispatchSourceTimer?

    static let retryDelays: [TimeInterval] = [0.02, 0.05, 0.1, 0.2, 0.4, 0.8, 1.6, 3.2, 6.4, 12.8, 30]

    public static let systemSettingsDirectory = "/System/Library/ExtensionKit/Extensions"

    public init(roots: [ScanRoot] = ScanRoot.standard, settingsDirectory: String? = AppCatalog.systemSettingsDirectory,
                storeURL: URL?, preferences: [String] = LocalizationPreferences.current, callbackQueue: DispatchQueue = .main) {
        self.roots = roots
        self.settingsDirectory = settingsDirectory
        self.storeURL = storeURL
        self.preferences = preferences
        self.callbackQueue = callbackQueue
    }

    deinit {
        watcher?.stop()
        reconcileTimer?.cancel()
    }

    /// Loads the persisted index and publishes it, then reconciles and starts watching.
    public func start(reconcileInterval: TimeInterval = 30 * 60) {
        queue.async { [self] in
            if let loaded = loadPersisted() {
                records = Dictionary(loaded.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
                publish(added: Set(records.keys), removed: [], updated: [], trigger: .loaded, receivedAt: nil)
            }
            watcher = FSEventWatcher(paths: roots.map(\.realPath), queue: queue) { [weak self] events in
                self?.handle(events, receivedAt: ProcessInfo.processInfo.systemUptime)
            }
            watcher?.start()
            reconcileNow(trigger: .reconcile)

            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + reconcileInterval, repeating: reconcileInterval)
            timer.setEventHandler { [weak self] in self?.reconcileNow(trigger: .reconcile) }
            timer.resume()
            reconcileTimer = timer
        }
    }

    /// Full pass over every root. Cheap when nothing changed: one stat per bundle.
    public func reconcile() {
        queue.async { self.reconcileNow(trigger: .reconcile) }
    }

    public func snapshot() -> [AppRecord] {
        queue.sync { sortedRecords() }
    }

    /// Blocks until queued work has run. For tests and benchmarks.
    public func drain() {
        queue.sync {}
    }

    // MARK: - Queue-confined work

    private func reconcileNow(trigger: Trigger) {
        var found = AppScanner.bundlePaths(in: roots)
        if let settingsDirectory {
            found += ((try? FileManager.default.contentsOfDirectory(atPath: settingsDirectory)) ?? [])
                .filter { $0.hasSuffix(".appex") }
                .map { (settingsDirectory as NSString).appendingPathComponent($0) }
        }
        var added = Set<String>(), updated = Set<String>(), removed = Set<String>()
        for path in found {
            apply(path: path, added: &added, updated: &updated, removed: &removed)
        }
        let foundSet = Set(found)
        for path in records.keys where !foundSet.contains(path) {
            records[path] = nil
            removed.insert(path)
        }
        if !(added.isEmpty && updated.isEmpty && removed.isEmpty) || trigger == .reconcile {
            publish(added: added, removed: removed, updated: updated, trigger: trigger, receivedAt: nil)
        }
    }

    private func handle(_ events: [FileEvent], receivedAt: TimeInterval) {
        var bundles = Set<String>()
        var directories = Set<String>()
        var fullRescan = false

        for event in events {
            if event.needsRescan { fullRescan = true; continue }
            guard let root = roots.first(where: { $0.configuredPath(forReal: event.path) != nil }),
                  let path = root.configuredPath(forReal: event.path) else { continue }
            if let bundle = AppScanner.enclosingBundle(of: path, root: root) {
                bundles.insert(bundle)
            } else {
                directories.insert(path)
            }
        }
        if fullRescan {
            reconcileNow(trigger: .reconcile)
            return
        }

        var added = Set<String>(), updated = Set<String>(), removed = Set<String>()
        for directory in directories {
            rescan(directory: directory, added: &added, updated: &updated, removed: &removed)
        }
        for bundle in bundles where !added.contains(bundle) && !updated.contains(bundle) {
            apply(path: bundle, added: &added, updated: &updated, removed: &removed)
        }
        if !(added.isEmpty && updated.isEmpty && removed.isEmpty) {
            publish(added: added, removed: removed, updated: updated, trigger: .fileEvent, receivedAt: receivedAt)
        }
    }

    /// A folder changed (created, renamed, moved, deleted): diff the bundles under it.
    private func rescan(directory: String, added: inout Set<String>, updated: inout Set<String>, removed: inout Set<String>) {
        guard let root = roots.first(where: { directory == $0.path || directory.hasPrefix($0.path + "/") }) else { return }
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory) && isDirectory.boolValue
        let found = exists ? AppScanner.bundlePaths(under: directory, root: root) : []
        for path in found {
            apply(path: path, added: &added, updated: &updated, removed: &removed)
        }
        let foundSet = Set(found)
        let prefix = directory + "/"
        for path in records.keys where path.hasPrefix(prefix) && !foundSet.contains(path) {
            if FileManager.default.fileExists(atPath: path) { continue }
            records[path] = nil
            removed.insert(path)
        }
    }

    private func apply(path: String, added: inout Set<String>, updated: inout Set<String>, removed: inout Set<String>) {
        let existing = records[path]
        let fingerprint = AppMetadataReader.fingerprint(path: path)
        if let fingerprint, fingerprint == existing?.fingerprint ?? ignored[path] {
            return
        }
        switch AppMetadataReader.read(path: path, preferences: preferences) {
        case .valid(let record):
            retryAttempts[path] = nil
            ignored[path] = nil
            records[path] = record
            if existing == nil { added.insert(path) } else if existing != record { updated.insert(path) }
        case .missing, .ignored:
            retryAttempts[path] = nil
            ignored[path] = fingerprint
            if existing != nil {
                records[path] = nil
                removed.insert(path)
            }
        case .incomplete:
            // Keep a previously valid record while an update is being copied over it.
            scheduleRetry(path)
        }
    }

    private func scheduleRetry(_ path: String) {
        let attempt = retryAttempts[path, default: 0]
        guard attempt < Self.retryDelays.count else {
            retryAttempts[path] = nil
            return
        }
        retryAttempts[path] = attempt + 1
        queue.asyncAfter(deadline: .now() + Self.retryDelays[attempt]) { [weak self] in
            guard let self, self.retryAttempts[path] == attempt + 1 else { return }
            var added = Set<String>(), updated = Set<String>(), removed = Set<String>()
            self.apply(path: path, added: &added, updated: &updated, removed: &removed)
            if !(added.isEmpty && updated.isEmpty && removed.isEmpty) {
                self.publish(added: added, removed: removed, updated: updated, trigger: .retry, receivedAt: nil)
            }
        }
    }

    private func sortedRecords() -> [AppRecord] {
        records.values.sorted { $0.path < $1.path }
    }

    private func publish(added: Set<String>, removed: Set<String>, updated: Set<String>, trigger: Trigger, receivedAt: TimeInterval?) {
        let change = Change(
            records: sortedRecords(), added: added, removed: removed, updated: updated,
            trigger: trigger, eventReceivedAt: receivedAt, indexedAt: ProcessInfo.processInfo.systemUptime
        )
        callbackQueue.async { [weak self] in self?.onChange?(change) }
        schedulePersist()
    }

    private func schedulePersist() {
        guard storeURL != nil, !persistScheduled else { return }
        persistScheduled = true
        queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            self.persistScheduled = false
            self.persistNow()
        }
    }

    private func persistNow() {
        guard let storeURL else { return }
        JSONFile.write(PersistedIndex(version: PersistedIndex.currentVersion, records: sortedRecords()), to: storeURL)
    }

    private func loadPersisted() -> [AppRecord]? {
        guard let storeURL, let index = JSONFile.read(PersistedIndex.self, from: storeURL),
              index.version == PersistedIndex.currentVersion else { return nil }
        return index.records
    }
}

struct PersistedIndex: Codable {
    static let currentVersion = 3
    let version: Int
    let records: [AppRecord]
}
