import Foundation

/// A tile shown above the suggestions when the search is empty.
public struct WidgetConfig: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case weather, gitActivity, custom }

    public var id = UUID()
    public var kind: Kind
    public var name: String
    /// Weather: the city to show.
    public var city = ""
    /// Custom: the JSON endpoint, fetched with GET.
    public var url = ""
    /// Custom: the header the key is sent in, and what goes before it ("Bearer ").
    public var keyHeader = "Authorization"
    public var keyPrefix = "Bearer "
    /// Custom: templates over the JSON, such as "{data.sites_up}/{data.sites_total} up".
    public var valueTemplate = ""
    public var detailTemplate = ""
    /// Custom: green when this template renders to `okValue`, amber for `warnValue`, red
    /// otherwise; blank for no dot.
    public var statusTemplate = ""
    public var okValue = ""
    public var warnValue = ""
    /// Custom: opened on click. May use templates too.
    public var openURL = ""
    public var refreshMinutes = 5
    /// Custom: short text beside the status dot, such as "13/14 up".
    public var badgeTemplate = ""
    /// Custom: a JSON list shown as lines under the value in place of the detail, each line
    /// rendered from the item ("{site}", "{message}") with its own status dot.
    public var listPath = ""
    public var itemTemplate = ""
    public var itemDetailTemplate = ""
    public var itemStatusTemplate = ""

    public init(kind: Kind, name: String) {
        self.kind = kind
        self.name = name
        refreshMinutes = kind == .weather ? 30 : 5
    }

    public static let maxCount = 3

    /// Fields added later decode to their defaults, so older widgets.json files still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? c.decode(T.self, forKey: key)) ?? fallback }
        id = get(.id, UUID())
        kind = try c.decode(Kind.self, forKey: .kind)
        name = get(.name, "")
        city = get(.city, "")
        url = get(.url, "")
        keyHeader = get(.keyHeader, "Authorization")
        keyPrefix = get(.keyPrefix, "Bearer ")
        valueTemplate = get(.valueTemplate, "")
        detailTemplate = get(.detailTemplate, "")
        statusTemplate = get(.statusTemplate, "")
        okValue = get(.okValue, "")
        warnValue = get(.warnValue, "")
        openURL = get(.openURL, "")
        refreshMinutes = get(.refreshMinutes, 5)
        badgeTemplate = get(.badgeTemplate, "")
        listPath = get(.listPath, "")
        itemTemplate = get(.itemTemplate, "")
        itemDetailTemplate = get(.itemDetailTemplate, "")
        itemStatusTemplate = get(.itemStatusTemplate, "")
        // Pulsewise widgets added before the list existed pick it up.
        if url == Self.pulsewiseURL, listPath.isEmpty {
            let preset = Self.pulsewise()
            badgeTemplate = preset.badgeTemplate
            listPath = preset.listPath
            itemTemplate = preset.itemTemplate
            itemDetailTemplate = preset.itemDetailTemplate
            itemStatusTemplate = preset.itemStatusTemplate
        }
    }

    public static func weather(city: String) -> WidgetConfig {
        var config = WidgetConfig(kind: .weather, name: "Weather")
        config.city = city
        return config
    }

    public static func gitActivity() -> WidgetConfig {
        WidgetConfig(kind: .gitActivity, name: "GitHub")
    }

    /// Pulsewise's widget summary endpoint; each user supplies their own API key.
    public static func pulsewise() -> WidgetConfig {
        var config = WidgetConfig(kind: .custom, name: "Pulsewise")
        config.url = pulsewiseURL
        config.valueTemplate = "{data.value}"
        config.detailTemplate = "{data.headline}"
        config.statusTemplate = "{data.state}"
        config.okValue = "ok"
        config.warnValue = "warning"
        config.openURL = "{data.dashboard_url}"
        config.refreshMinutes = 2
        config.badgeTemplate = "{data.sites_up}/{data.sites_total} up"
        config.listPath = "data.signals"
        config.itemTemplate = "{site}"
        config.itemDetailTemplate = "{message}"
        config.itemStatusTemplate = "{severity}"
        return config
    }

    static let pulsewiseURL = "https://pulsewise.app/api/v1/summary"
}

public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable { case ok, warn, bad, none }

    public var value: String
    public var detail: String
    public var status: Status = .none
    /// SF Symbol shown beside the value, such as the weather condition.
    public var symbol: String?
    public var openURL: String?
    public var updated: Date
    /// Set when the last refresh failed; the previous value stays on screen.
    public var error: String?
    /// A GitHub API URL whose "title" should replace the value; resolved before display.
    public var titleSource: URL?
    public var badge: String?
    /// Shown in place of the detail when present.
    public var lines: [Line] = []
    /// Items past the shown lines.
    public var moreLines = 0

    public struct Line: Codable, Equatable, Sendable {
        public var title: String
        public var detail: String
        public var status: Status
    }

    public static let maxLines = 3

    public init(value: String, detail: String, status: Status = .none, symbol: String? = nil,
                openURL: String? = nil, updated: Date = Date(), error: String? = nil) {
        self.value = value
        self.detail = detail
        self.status = status
        self.symbol = symbol
        self.openURL = openURL
        self.updated = updated
        self.error = error
    }
}

// MARK: - Templates

/// Fills `{path}` placeholders from decoded JSON. A path is dot-separated keys and array
/// indexes (`data.sites.0.name`). `{count:path}` counts an array and
/// `{count:path[field=value]}` counts the items whose field equals value. Missing values
/// render empty.
public enum JSONTemplate {
    public static func render(_ template: String, json: Any) -> String {
        var output = ""
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            output += rest[..<open]
            output += evaluate(String(rest[rest.index(after: open)..<close]), json: json)
            rest = rest[rest.index(after: close)...]
        }
        return output + rest
    }

    static func evaluate(_ expression: String, json: Any) -> String {
        let trimmed = expression.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("count:") else { return text(value(at: trimmed, in: json)) }
        var path = String(trimmed.dropFirst(6))
        var filter: (field: String, value: String)?
        if let match = path.firstMatch(of: /^(.*)\[([^=\]]+)=([^\]]*)\]$/) {
            path = String(match.1)
            filter = (String(match.2), String(match.3))
        }
        guard let items = value(at: path, in: json) as? [Any] else { return "" }
        guard let filter else { return String(items.count) }
        return String(items.filter { text(value(at: filter.field, in: $0)) == filter.value }.count)
    }

    static func value(at path: String, in json: Any) -> Any? {
        var current: Any? = json
        for key in path.split(separator: ".").map(String.init) where !key.isEmpty {
            if let object = current as? [String: Any] {
                current = object[key]
            } else if let array = current as? [Any], let index = Int(key), array.indices.contains(index) {
                current = array[index]
            } else {
                return nil
            }
        }
        return current
    }

    static func text(_ value: Any?) -> String {
        switch value {
        case let string as String: return string
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
            let double = number.doubleValue
            return double == double.rounded() && abs(double) < 1e15 ? String(Int64(double)) : String(double)
        default: return ""
        }
    }

    public static func snapshot(for config: WidgetConfig, json: Any, now: Date = Date()) -> WidgetSnapshot {
        func status(_ template: String, in json: Any) -> WidgetSnapshot.Status {
            guard !template.isEmpty else { return .none }
            let rendered = render(template, json: json)
            return rendered == config.okValue ? .ok : (!config.warnValue.isEmpty && rendered == config.warnValue ? .warn : .bad)
        }
        let open = render(config.openURL, json: json)
        var snapshot = WidgetSnapshot(value: render(config.valueTemplate, json: json),
                                      detail: render(config.detailTemplate, json: json),
                                      status: status(config.statusTemplate, in: json),
                                      openURL: open.isEmpty ? nil : open, updated: now)
        let badge = render(config.badgeTemplate, json: json)
        // Over missing fields a template renders to just its literal text ("/ up").
        snapshot.badge = badge == render(config.badgeTemplate, json: [String: Any]()) ? nil : badge
        if !config.listPath.isEmpty, let items = value(at: config.listPath, in: json) as? [Any] {
            let lines = items.map { item in
                WidgetSnapshot.Line(title: render(config.itemTemplate, json: item),
                                    detail: render(config.itemDetailTemplate, json: item),
                                    status: status(config.itemStatusTemplate, in: item))
            }.filter { !$0.title.isEmpty || !$0.detail.isEmpty }
            snapshot.lines = Array(lines.prefix(WidgetSnapshot.maxLines))
            snapshot.moreLines = max(0, lines.count - WidgetSnapshot.maxLines)
        }
        return snapshot
    }
}

// MARK: - Weather

/// Open-Meteo (open-meteo.com): free, no key, CC BY 4.0 data.
public enum Weather {
    public struct Place: Codable, Equatable, Sendable {
        public let name: String
        public let latitude: Double
        public let longitude: Double
    }

    static func geocodeURL(_ city: String) -> URL? {
        var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")
        components?.queryItems = [URLQueryItem(name: "name", value: city), URLQueryItem(name: "count", value: "1")]
        return components?.url
    }

    static func forecastURL(_ place: Place, fahrenheit: Bool) -> URL? {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
        components?.queryItems = [
            URLQueryItem(name: "latitude", value: String(place.latitude)),
            URLQueryItem(name: "longitude", value: String(place.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code,is_day"),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min"),
            URLQueryItem(name: "forecast_days", value: "1"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "temperature_unit", value: fahrenheit ? "fahrenheit" : "celsius"),
        ]
        return components?.url
    }

    static func place(from json: Any) -> Place? {
        guard let first = (json as? [String: Any])?["results"] as? [[String: Any]], let result = first.first,
              let name = result["name"] as? String, let latitude = result["latitude"] as? Double,
              let longitude = result["longitude"] as? Double else { return nil }
        return Place(name: name, latitude: latitude, longitude: longitude)
    }

    public static func snapshot(from json: Any, place: Place, now: Date = Date()) -> WidgetSnapshot? {
        guard let object = json as? [String: Any], let current = object["current"] as? [String: Any],
              let temperature = (current["temperature_2m"] as? NSNumber)?.doubleValue,
              let code = (current["weather_code"] as? NSNumber)?.intValue else { return nil }
        let isDay = (current["is_day"] as? NSNumber)?.intValue != 0
        let daily = object["daily"] as? [String: Any]
        let high = ((daily?["temperature_2m_max"] as? [NSNumber])?.first)?.doubleValue
        let low = ((daily?["temperature_2m_min"] as? [NSNumber])?.first)?.doubleValue
        let condition = condition(for: code, isDay: isDay)
        var detail = place.name
        if let high, let low { detail += "  H \(Int(high.rounded()))° L \(Int(low.rounded()))°" }
        return WidgetSnapshot(value: "\(Int(temperature.rounded()))°", detail: detail, symbol: condition.symbol, updated: now)
    }

    /// WMO weather interpretation codes, as Open-Meteo reports them.
    static func condition(for code: Int, isDay: Bool) -> (text: String, symbol: String) {
        switch code {
        case 0: ("Clear", isDay ? "sun.max.fill" : "moon.stars.fill")
        case 1, 2: ("Partly cloudy", isDay ? "cloud.sun.fill" : "cloud.moon.fill")
        case 3: ("Cloudy", "cloud.fill")
        case 45, 48: ("Fog", "cloud.fog.fill")
        case 51...57: ("Drizzle", "cloud.drizzle.fill")
        case 61...67, 80...82: ("Rain", "cloud.rain.fill")
        case 71...77, 85, 86: ("Snow", "cloud.snow.fill")
        case 95...99: ("Thunderstorms", "cloud.bolt.rain.fill")
        default: ("Unknown", "thermometer.medium")
        }
    }
}

// MARK: - GitHub activity

/// The most recent push, merged or opened pull request, or release from your public and
/// private GitHub activity.
public enum GitActivity {
    public static func snapshot(fromEvents json: Any, now: Date = Date()) -> WidgetSnapshot? {
        guard let events = json as? [[String: Any]] else { return nil }
        for event in events {
            guard let type = event["type"] as? String,
                  let repo = (event["repo"] as? [String: Any])?["name"] as? String,
                  let payload = event["payload"] as? [String: Any] else { continue }
            let created = (event["created_at"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) } ?? now
            let shortRepo = repo.split(separator: "/").last.map(String.init) ?? repo
            let when = relative(created, now: now)
            switch type {
            case "PushEvent":
                let branch = (payload["ref"] as? String)?.replacingOccurrences(of: "refs/heads/", with: "") ?? ""
                let commits = payload["commits"] as? [[String: Any]] ?? []
                let message = (commits.last?["message"] as? String)?.split(separator: "\n").first.map(String.init)
                let sha = (payload["head"] as? String) ?? (commits.last?["sha"] as? String)
                return WidgetSnapshot(value: message ?? "Pushed to \(branch)", detail: "\(shortRepo) \(branch), \(when)",
                                      symbol: "arrow.up.circle.fill",
                                      openURL: sha.map { "https://github.com/\(repo)/commit/\($0)" } ?? "https://github.com/\(repo)",
                                      updated: now)
            case "PullRequestEvent":
                let action = payload["action"] as? String
                guard let pull = payload["pull_request"] as? [String: Any] else { continue }
                let merged = (pull["merged"] as? Bool) == true
                guard action == "opened" || (action == "closed" && merged) else { continue }
                let number = (pull["number"] as? Int) ?? (payload["number"] as? Int) ?? 0
                // The events feed may leave out the title; the caller fetches it from `titleSource`.
                let title = pull["title"] as? String
                var snapshot = WidgetSnapshot(value: title ?? "Pull request #\(number)",
                                              detail: "\(merged ? "Merged" : "Opened") \(shortRepo) #\(number), \(when)",
                                              symbol: merged ? "arrow.triangle.merge" : "arrow.triangle.pull",
                                              openURL: pull["html_url"] as? String ?? "https://github.com/\(repo)/pull/\(number)",
                                              updated: now)
                if title == nil { snapshot.titleSource = URL(string: "https://api.github.com/repos/\(repo)/pulls/\(number)") }
                return snapshot
            case "ReleaseEvent":
                guard let release = payload["release"] as? [String: Any] else { continue }
                let name = (release["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? release["tag_name"] as? String ?? "Release"
                return WidgetSnapshot(value: name, detail: "Released in \(shortRepo), \(when)", symbol: "shippingbox.fill",
                                      openURL: release["html_url"] as? String, updated: now)
            default:
                continue
            }
        }
        return nil
    }

    static func relative(_ date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<60: return "just now"
        case ..<3600: return "\(Int(seconds / 60))m ago"
        case ..<86_400: return "\(Int(seconds / 3600))h ago"
        default: return "\(Int(seconds / 86_400))d ago"
        }
    }
}
