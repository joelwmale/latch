import Foundation

/// "time in london", "3pm london" (London's 3pm in your time), and
/// "3pm sydney in london" or "3pm to london" (from one place to another).
public enum TimeZoneConversion {
    public struct Place: Equatable {
        public let name: String
        public let zone: TimeZone
    }

    public struct Result: Equatable {
        /// The source time when one was given: "3:00 PM Sydney".
        public let expression: String?
        public let title: String
        public let detail: String
        /// The converted time alone, for copying.
        public let time: String
    }

    public static func answer(_ query: String, now: Date = Date(), local: TimeZone = .current) -> Result? {
        let text = query.lowercased().trimmingCharacters(in: .whitespaces).replacing(/\s+/, with: " ")
        let here = Place(name: cityName(local), zone: local)

        if let match = text.firstMatch(of: /^(?:time|now|what time is it) (?:in |at )?(.+)$/) ?? text.firstMatch(of: /^(.+) time$/),
           let place = place(String(match.1)) {
            return result(at: now, from: nil, to: place, here: here)
        }

        guard let match = text.firstMatch(of: /^(\d{1,2}(?::\d{2})?\s*(?:am|pm|a|p)?|noon|midnight)\s+(.+)$/),
              let clock = clock(String(match.1)) else { return nil }
        let rest = String(match.2)

        if let sides = rest.firstMatch(of: /^(.+?) (?:in|to) (.+)$/), let from = place(String(sides.1)), let to = place(String(sides.2)) {
            guard let date = date(clock, in: from.zone, near: now) else { return nil }
            return result(at: date, from: from, to: to, here: here)
        }
        if let target = rest.firstMatch(of: /^(?:in|to) (.+)$/), let to = place(String(target.1)) {
            guard let date = date(clock, in: local, near: now) else { return nil }
            return result(at: date, from: here, to: to, here: here)
        }
        if let from = place(rest) {
            guard let date = date(clock, in: from.zone, near: now) else { return nil }
            return result(at: date, from: from, to: here, here: here)
        }
        return nil
    }

    private static func result(at date: Date, from: Place?, to: Place, here: Place) -> Result {
        let time = format(date, in: to.zone)
        var title = "\(time) \(to.name)"
        let reference = from?.zone ?? here.zone
        if let day = dayShift(date, from: reference, to: to.zone) { title += " (\(day))" }
        let other = to.zone == here.zone ? (from ?? here) : here
        return Result(
            expression: from.map { "\(format(date, in: $0.zone)) \($0.name)" },
            title: title,
            detail: offset(of: to, from: other, at: date),
            time: time
        )
    }

    /// "10 hours behind Brisbane", "5.5 hours ahead of Brisbane", "Same time as Brisbane".
    static func offset(of place: Place, from other: Place, at date: Date) -> String {
        let seconds = place.zone.secondsFromGMT(for: date) - other.zone.secondsFromGMT(for: date)
        guard seconds != 0 else { return "Same time as \(other.name)" }
        let hours = Double(abs(seconds)) / 3600
        let amount = hours == hours.rounded() ? String(Int(hours)) : String(format: "%g", hours)
        let unit = hours == 1 ? "hour" : "hours"
        return seconds > 0 ? "\(amount) \(unit) ahead of \(other.name)" : "\(amount) \(unit) behind \(other.name)"
    }

    private static func dayShift(_ date: Date, from: TimeZone, to: TimeZone) -> String? {
        var a = Calendar(identifier: .gregorian)
        a.timeZone = from
        var b = a
        b.timeZone = to
        let start = a.dateComponents([.year, .month, .day], from: date)
        let end = b.dateComponents([.year, .month, .day], from: date)
        guard let first = a.date(from: start), let second = a.date(from: end),
              let days = a.dateComponents([.day], from: first, to: second).day, days != 0 else { return nil }
        return days > 0 ? "next day" : "previous day"
    }

    private static func format(_ date: Date, in zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = zone
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter.string(from: date)
    }

    /// Today in that zone at the given time.
    private static func date(_ clock: (hour: Int, minute: Int), in zone: TimeZone, near now: Date) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var parts = calendar.dateComponents([.year, .month, .day], from: now)
        parts.hour = clock.hour
        parts.minute = clock.minute
        return calendar.date(from: parts)
    }

    /// A clock time needs am/pm or minutes, so a bare number never reads as a time.
    static func clock(_ text: String) -> (hour: Int, minute: Int)? {
        if text == "noon" { return (12, 0) }
        if text == "midnight" { return (0, 0) }
        guard let match = text.firstMatch(of: /^(\d{1,2})(?::(\d{2}))?\s*(am|pm|a|p)?$/),
              var hour = Int(match.1) else { return nil }
        let minute = match.2.flatMap { Int($0) } ?? 0
        let meridiem = match.3.map(String.init)
        guard meridiem != nil || match.2 != nil, minute < 60 else { return nil }
        if let meridiem {
            guard (1...12).contains(hour) else { return nil }
            if meridiem.hasPrefix("p"), hour != 12 { hour += 12 }
            if meridiem.hasPrefix("a"), hour == 12 { hour = 0 }
        } else {
            guard hour < 24 else { return nil }
        }
        return (hour, minute)
    }

    static func place(_ name: String) -> Place? {
        let key = name.trimmingCharacters(in: .whitespaces)
        if let alias = aliases[key], let zone = TimeZone(identifier: alias.identifier) {
            return Place(name: alias.name, zone: zone)
        }
        if let identifier = cities[key], let zone = TimeZone(identifier: identifier) {
            return Place(name: cityName(zone), zone: zone)
        }
        if (3...5).contains(key.count), key.allSatisfy(\.isLetter), let zone = TimeZone(abbreviation: key.uppercased()) {
            return Place(name: key.uppercased(), zone: zone)
        }
        return nil
    }

    static func cityName(_ zone: TimeZone) -> String {
        if zone.identifier == "UTC" || zone.identifier == "GMT" { return zone.identifier }
        return zone.identifier.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? zone.identifier
    }

    /// "london" -> "Europe/London", from every zone macOS knows.
    private static let cities: [String: String] = {
        var map: [String: String] = [:]
        for identifier in TimeZone.knownTimeZoneIdentifiers where identifier.contains("/") && !identifier.hasPrefix("Etc/") {
            guard let city = identifier.split(separator: "/").last else { continue }
            let key = city.replacingOccurrences(of: "_", with: " ").lowercased()
            if map[key] == nil { map[key] = identifier }
        }
        return map
    }()

    private static let aliases: [String: (name: String, identifier: String)] = {
        let groups: [(String, String, [String])] = [
            ("New York", "America/New_York", ["nyc", "ny", "new york city", "boston", "washington", "dc", "miami", "atlanta", "philadelphia", "eastern"]),
            ("Los Angeles", "America/Los_Angeles", ["la", "san francisco", "sf", "seattle", "portland", "san diego", "pacific", "california"]),
            ("Chicago", "America/Chicago", ["dallas", "houston", "austin", "central"]),
            ("London", "Europe/London", ["uk", "england", "britain", "manchester", "edinburgh"]),
            ("Paris", "Europe/Paris", ["france"]),
            ("Berlin", "Europe/Berlin", ["germany", "munich", "frankfurt"]),
            ("Amsterdam", "Europe/Amsterdam", ["netherlands"]),
            ("Madrid", "Europe/Madrid", ["spain", "barcelona"]),
            ("Rome", "Europe/Rome", ["italy", "milan"]),
            ("Kolkata", "Asia/Kolkata", ["india", "delhi", "new delhi", "mumbai", "bangalore", "bengaluru"]),
            ("Shanghai", "Asia/Shanghai", ["china", "beijing", "shenzhen"]),
            ("Tokyo", "Asia/Tokyo", ["japan"]),
            ("Seoul", "Asia/Seoul", ["korea"]),
            ("Dubai", "Asia/Dubai", ["uae", "abu dhabi"]),
            ("Bangkok", "Asia/Bangkok", ["thailand"]),
            ("Manila", "Asia/Manila", ["philippines"]),
            ("Bali", "Asia/Makassar", ["bali"]),
            ("Sydney", "Australia/Sydney", ["canberra"]),
            ("Brisbane", "Australia/Brisbane", ["gold coast", "queensland"]),
            ("Auckland", "Pacific/Auckland", ["nz", "new zealand", "wellington", "christchurch"]),
            ("Honolulu", "Pacific/Honolulu", ["hawaii"]),
            ("UTC", "UTC", ["utc", "gmt", "zulu"]),
        ]
        var map: [String: (String, String)] = [:]
        for (name, identifier, keys) in groups {
            for key in keys { map[key] = (name, identifier) }
        }
        return map
    }()
}
