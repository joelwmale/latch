import Foundation

/// Keeps widget configs and their last snapshots, and refreshes them in the background so
/// the panel always opens on cached values. Main-thread only; `onChange` runs on the main thread.
public final class WidgetCenter {
    public private(set) var configs: [WidgetConfig]
    public private(set) var snapshots: [UUID: WidgetSnapshot]
    public var onChange: (() -> Void)?
    /// Further listeners, such as Settings, notified after `onChange`.
    public var observers: [() -> Void] = []

    /// The custom widget's key, or a GitHub token, from the Keychain.
    private let secret: (WidgetConfig) -> String?
    private let session: URLSession
    private let directory: URL?
    private var places: [String: Weather.Place]
    private var inFlight: Set<UUID> = []
    private var githubLogin: String?

    private struct Cache: Codable {
        var snapshots: [UUID: WidgetSnapshot]
        var places: [String: Weather.Place]
    }

    public init(directory: URL?, session: URLSession = .shared, secret: @escaping (WidgetConfig) -> String?) {
        self.directory = directory
        self.session = session
        self.secret = secret
        configs = directory.flatMap { JSONFile.read([WidgetConfig].self, from: $0.appendingPathComponent("widgets.json")) } ?? []
        let cache = directory.flatMap { JSONFile.read(Cache.self, from: $0.appendingPathComponent("widget-cache.json")) }
        snapshots = cache?.snapshots ?? [:]
        places = cache?.places ?? [:]
    }

    public func setConfigs(_ new: [WidgetConfig]) {
        let changed = Set(new.filter { !configs.contains($0) }.map(\.id))
        configs = Array(new.prefix(WidgetConfig.maxCount))
        snapshots = snapshots.filter { id, _ in configs.contains { $0.id == id } && !changed.contains(id) }
        if let directory { JSONFile.write(configs, to: directory.appendingPathComponent("widgets.json")) }
        saveCache()
        onChange?()
        observers.forEach { $0() }
        for config in configs where changed.contains(config.id) { refresh(config) }
    }

    public func refreshIfStale(now: Date = Date()) {
        for config in configs {
            let age = snapshots[config.id].map { now.timeIntervalSince($0.updated) } ?? .infinity
            if age >= TimeInterval(max(1, config.refreshMinutes) * 60) { refresh(config) }
        }
    }

    public func refresh(id: UUID) {
        configs.first { $0.id == id }.map(refresh)
    }

    public func refreshAll() {
        configs.forEach(refresh)
    }

    private func refresh(_ config: WidgetConfig) {
        guard !inFlight.contains(config.id) else { return }
        inFlight.insert(config.id)
        let done: (Result<WidgetSnapshot, WidgetError>) -> Void = { [weak self] result in
            DispatchQueue.main.async { self?.finish(config, result) }
        }
        switch config.kind {
        case .weather: refreshWeather(config, done)
        case .gitActivity: refreshGit(config, done)
        case .custom: refreshCustom(config, done)
        }
    }

    private func finish(_ config: WidgetConfig, _ result: Result<WidgetSnapshot, WidgetError>) {
        inFlight.remove(config.id)
        guard configs.contains(where: { $0.id == config.id }) else { return }
        switch result {
        case .success(let snapshot):
            snapshots[config.id] = snapshot
        case .failure(let error):
            var snapshot = snapshots[config.id] ?? WidgetSnapshot(value: "", detail: "", updated: .distantPast)
            snapshot.error = error.message
            // Try again at the next refresh tick rather than after a full interval.
            snapshot.updated = snapshots[config.id] == nil ? .distantPast : snapshot.updated
            snapshots[config.id] = snapshot
        }
        saveCache()
        onChange?()
        observers.forEach { $0() }
    }

    private func saveCache() {
        guard let directory else { return }
        JSONFile.write(Cache(snapshots: snapshots, places: places), to: directory.appendingPathComponent("widget-cache.json"))
    }

    // MARK: - Fetching

    struct WidgetError: Error {
        let message: String
    }

    private func getJSON(_ request: URLRequest, _ completion: @escaping (Result<Any, WidgetError>) -> Void) {
        var request = request
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Latch", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        session.dataTask(with: request) { data, response, error in
            if let error { return completion(.failure(WidgetError(message: error.localizedDescription))) }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                let message = status == 401 || status == 403 ? "Check the API key" : "HTTP \(status)"
                return completion(.failure(WidgetError(message: message)))
            }
            guard let data, let json = try? JSONSerialization.jsonObject(with: data) else {
                return completion(.failure(WidgetError(message: "Not JSON")))
            }
            completion(.success(json))
        }.resume()
    }

    private func refreshWeather(_ config: WidgetConfig, _ done: @escaping (Result<WidgetSnapshot, WidgetError>) -> Void) {
        let city = config.city.trimmingCharacters(in: .whitespaces)
        guard !city.isEmpty else { return done(.failure(WidgetError(message: "Set a city in Settings"))) }
        let fahrenheit = Locale.current.measurementSystem == .us
        let forecast: (Weather.Place) -> Void = { [weak self] place in
            guard let self, let url = Weather.forecastURL(place, fahrenheit: fahrenheit) else { return }
            getJSON(URLRequest(url: url)) { result in
                done(result.flatMap { json in
                    Weather.snapshot(from: json, place: place).map { .success($0) } ?? .failure(WidgetError(message: "No forecast"))
                })
            }
        }
        if let place = places[city.lowercased()] { return forecast(place) }
        guard let url = Weather.geocodeURL(city) else { return done(.failure(WidgetError(message: "Bad city"))) }
        getJSON(URLRequest(url: url)) { [weak self] result in
            guard case .success(let json) = result, let place = Weather.place(from: json) else {
                return done(.failure(WidgetError(message: "City not found")))
            }
            DispatchQueue.main.async {
                self?.places[city.lowercased()] = place
                forecast(place)
            }
        }
    }

    private func refreshGit(_ config: WidgetConfig, _ done: @escaping (Result<WidgetSnapshot, WidgetError>) -> Void) {
        let secret = secret
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let token = secret(config), !token.isEmpty else {
                return done(.failure(WidgetError(message: "Sign in with gh auth login, or add a token")))
            }
            let authorize: (URL) -> URLRequest = { url in
                var request = URLRequest(url: url)
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
                return request
            }
            let events: (String) -> Void = { login in
                guard let url = URL(string: "https://api.github.com/users/\(login)/events?per_page=50") else { return }
                self?.getJSON(authorize(url)) { result in
                    guard case .success(let json) = result else {
                        return done(result.map { _ in WidgetSnapshot(value: "", detail: "") })
                    }
                    guard var snapshot = GitActivity.snapshot(fromEvents: json) else {
                        return done(.failure(WidgetError(message: "No recent activity")))
                    }
                    guard let source = snapshot.titleSource else { return done(.success(snapshot)) }
                    snapshot.titleSource = nil
                    self?.getJSON(authorize(source)) { pull in
                        if case .success(let body) = pull, let title = (body as? [String: Any])?["title"] as? String {
                            snapshot.value = title
                        }
                        done(.success(snapshot))
                    }
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if let login = self.githubLogin { return events(login) }
                self.getJSON(authorize(URL(string: "https://api.github.com/user")!)) { result in
                    guard case .success(let json) = result, let login = (json as? [String: Any])?["login"] as? String else {
                        return done(.failure(WidgetError(message: "Check the GitHub token")))
                    }
                    DispatchQueue.main.async {
                        self.githubLogin = login
                        events(login)
                    }
                }
            }
        }
    }

    private func refreshCustom(_ config: WidgetConfig, _ done: @escaping (Result<WidgetSnapshot, WidgetError>) -> Void) {
        guard let url = URL(string: config.url), url.scheme == "https" || url.host == "localhost" || url.host == "127.0.0.1" else {
            return done(.failure(WidgetError(message: "Use an https URL")))
        }
        var request = URLRequest(url: url)
        if let key = secret(config), !key.isEmpty, !config.keyHeader.isEmpty {
            request.setValue(config.keyPrefix + key, forHTTPHeaderField: config.keyHeader)
        }
        getJSON(request) { result in
            done(result.map { JSONTemplate.snapshot(for: config, json: $0) })
        }
    }
}
