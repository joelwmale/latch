import Foundation

public enum BundleReadResult: Equatable {
    case valid(AppRecord)
    /// Present but not usable yet, usually because it is still being copied. Retried.
    case incomplete(String)
    /// Complete, but not something to list (a background-only app, a non-settings extension).
    case ignored(String)
    case missing
}

public enum AppMetadataReader {
    /// Finder stamps bundles it is still copying with this creation date.
    static let finderCopyInProgressDate = Date(timeIntervalSince1970: -188_352_000)

    public static func fingerprint(path: String) -> BundleFingerprint? {
        var bundleStat = stat()
        guard stat(path, &bundleStat) == 0 else { return nil }
        var plistStat = stat()
        let plistOK = stat(infoPlistPath(for: path), &plistStat) == 0
        return BundleFingerprint(
            bundleModified: timestamp(bundleStat.st_mtimespec),
            infoPlistModified: plistOK ? timestamp(plistStat.st_mtimespec) : 0,
            infoPlistSize: plistOK ? Int(plistStat.st_size) : -1,
            inode: UInt64(bundleStat.st_ino)
        )
    }

    public static func read(path: String, preferences: [String] = LocalizationPreferences.current) -> BundleReadResult {
        if path.hasSuffix(".appex") { return readSettingsPane(path: path, preferences: preferences) }
        guard let fingerprint = fingerprint(path: path) else { return .missing }
        let resolved = (path as NSString).resolvingSymlinksInPath
        let contents = (resolved as NSString).appendingPathComponent("Contents")

        if let created = try? URL(fileURLWithPath: resolved).resourceValues(forKeys: [.creationDateKey]).creationDate,
           abs(created.timeIntervalSince(finderCopyInProgressDate)) < 1 {
            return .incomplete("Finder copy in progress")
        }

        let wrapped = (resolved as NSString).appendingPathComponent("WrappedBundle")
        if !FileManager.default.fileExists(atPath: contents), FileManager.default.fileExists(atPath: wrapped) {
            return readWrapped(path: path, wrapped: wrapped, fingerprint: fingerprint, preferences: preferences)
        }

        guard let data = FileManager.default.contents(atPath: infoPlistPath(for: resolved)),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
            return .incomplete("Info.plist missing or unreadable")
        }
        if info["LSBackgroundOnly"] as? Bool == true || (info["LSBackgroundOnly"] as? String) == "1" {
            return .ignored("background-only")
        }
        guard let executable = info["CFBundleExecutable"] as? String else {
            return .incomplete("no CFBundleExecutable")
        }
        let executablePath = (contents as NSString).appendingPathComponent("MacOS/\(executable)")
        var exeStat = stat()
        guard stat(executablePath, &exeStat) == 0, exeStat.st_size > 0 else {
            return .incomplete("executable not present yet")
        }

        let resources = (contents as NSString).appendingPathComponent("Resources")
        let localized = localizedInfo(resources: resources, preferences: preferences, development: info["CFBundleDevelopmentRegion"] as? String)
        return .valid(makeRecord(path: path, info: info, localized: localized, fingerprint: fingerprint))
    }

    static let settingsExtensionPoint = "com.apple.Settings.extension.ui"
    /// Panes that exist for plumbing and have no page of their own.
    static let hiddenSettingsPanes: Set<String> = ["com.apple.FollowUpSettings.FollowUpSettingsExtension"]

    static let knownPaneNames: [String: [String]] = ["PowerPreferences": ["Battery", "Energy", "Power"]]

    /// A joined-up identifier such as "DisplaysExt" or "PowerPreferences", never a real pane title.
    static func isInternalPaneName(_ name: String) -> Bool {
        !name.contains(" ") && name.range(of: "[a-z][A-Z]", options: .regularExpression) != nil
    }

    /// A System Settings pane (an ExtensionKit extension). `.incomplete` when it is not one.
    static func readSettingsPane(path: String, preferences: [String]) -> BundleReadResult {
        guard let fingerprint = fingerprint(path: path) else { return .missing }
        guard let data = FileManager.default.contents(atPath: infoPlistPath(for: path)),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let attributes = info["EXAppExtensionAttributes"] as? [String: Any],
              attributes["EXExtensionPointIdentifier"] as? String == settingsExtensionPoint,
              let bundleID = info["CFBundleIdentifier"] as? String,
              !hiddenSettingsPanes.contains(bundleID) else {
            return .ignored("not a settings pane")
        }
        let settings = attributes["SettingsExtensionAttributes"] as? [String: Any]
        if settings?["allowsXAppleSystemPreferencesURLScheme"] as? Bool == false {
            return .ignored("pane cannot be opened by URL")
        }
        let resources = (path as NSString).appendingPathComponent("Contents/Resources")
        let localized = localizedInfo(resources: resources, preferences: preferences, development: info["CFBundleDevelopmentRegion"] as? String)
        // Some pane names are internal ("DisplaysExt", "HeadphoneSettingsExtension", "NetworkSearchGroups").
        // Fall back to a known name, then the search-terms name, then the executable, skipping internal ones.
        let internalName = info["CFBundleExecutable"] as? String
        var candidates = (localized.compactMap { $0["CFBundleDisplayName"] } + [info["CFBundleDisplayName"] as? String].compactMap { $0 })
            .filter { !isInternalPaneName($0) }
        if candidates.isEmpty {
            if let known = internalName.flatMap({ knownPaneNames[$0] }) {
                candidates = known
            } else {
                candidates = [settings?["searchTermsFileName"] as? String, internalName]
                    .compactMap { $0 }.filter { !isInternalPaneName($0) }.prefix(1).map { $0 }
            }
        }
        var names: [String] = []
        for name in candidates where !names.contains(name) {
            names.append(name)
        }
        guard let display = names.first else { return .ignored("pane has no display name") }
        return .valid(AppRecord(path: path, bundleID: bundleID, displayName: display, names: names, version: nil,
                                fingerprint: fingerprint, settingsURL: "x-apple.systempreferences:\(bundleID)"))
    }

    /// iOS apps installed on Apple silicon: a wrapper folder holding the real bundle.
    static func readWrapped(path: String, wrapped: String, fingerprint: BundleFingerprint, preferences: [String]) -> BundleReadResult {
        let inner = (wrapped as NSString).resolvingSymlinksInPath
        guard let data = FileManager.default.contents(atPath: (inner as NSString).appendingPathComponent("Info.plist")),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
            return .incomplete("wrapped Info.plist unreadable")
        }
        let localized = localizedInfo(resources: inner, preferences: preferences, development: info["CFBundleDevelopmentRegion"] as? String)
        return .valid(makeRecord(path: path, info: info, localized: localized, fingerprint: fingerprint))
    }

    static func makeRecord(path: String, info: [String: Any], localized: [[String: String]], fingerprint: BundleFingerprint) -> AppRecord {
        let fileName = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        var names: [String] = []
        func add(_ name: String?) {
            guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  !names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return }
            names.append(name)
        }
        for table in localized {
            add(table["CFBundleDisplayName"])
            add(table["CFBundleName"])
        }
        add(info["CFBundleDisplayName"] as? String)
        add(info["CFBundleName"] as? String)
        add(fileName)

        // Finder's rule: show the file name, unless the bundle has a localized name and the
        // file still carries the unlocalized one (so a user rename wins).
        var display = fileName
        let baseName = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String)
        if let preferred = localized.first, let localizedName = preferred["CFBundleDisplayName"] ?? preferred["CFBundleName"],
           let baseName, baseName.caseInsensitiveCompare(fileName) == .orderedSame, !localizedName.isEmpty {
            display = localizedName
        }
        names.removeAll { $0.caseInsensitiveCompare(display) == .orderedSame }
        names.insert(display, at: 0)

        return AppRecord(
            path: path,
            bundleID: info["CFBundleIdentifier"] as? String,
            displayName: display,
            names: names,
            version: (info["CFBundleShortVersionString"] as? String) ?? (info["CFBundleVersion"] as? String),
            fingerprint: fingerprint
        )
    }

    /// Localized InfoPlist values for the best-matching localizations, best first, read from
    /// `InfoPlist.loctable` (system apps) and `<lang>.lproj/InfoPlist.strings`.
    static func localizedInfo(resources: String, preferences: [String], development: String?) -> [[String: String]] {
        var tables: [String: [String: String]] = [:]
        let loctable = (resources as NSString).appendingPathComponent("InfoPlist.loctable")
        if let data = FileManager.default.contents(atPath: loctable),
           let all = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] {
            for (lang, value) in all {
                if let strings = value as? [String: String] { tables[lang] = strings }
            }
        }
        let available = Set(tables.keys).union(lprojNames(in: resources))
        guard !available.isEmpty else { return [] }

        var chosen = Bundle.preferredLocalizations(from: Array(available), forPreferences: preferences)
        if let development, available.contains(development), !chosen.contains(development) {
            chosen.append(development)
        }
        return chosen.compactMap { lang in
            if let table = tables[lang] { return table }
            let strings = (resources as NSString).appendingPathComponent("\(lang).lproj/InfoPlist.strings")
            guard let data = FileManager.default.contents(atPath: strings) else { return nil }
            return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: String]
        }
    }

    static func lprojNames(in resources: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: resources)) ?? [])
            .filter { $0.hasSuffix(".lproj") }
            .map { ($0 as NSString).deletingPathExtension }
    }

    static func infoPlistPath(for bundle: String) -> String {
        (bundle as NSString).appendingPathComponent("Contents/Info.plist")
    }

    static func timestamp(_ spec: timespec) -> Double {
        Double(spec.tv_sec) + Double(spec.tv_nsec) / 1_000_000_000
    }
}

public enum LocalizationPreferences {
    /// The user's languages, with a region-qualified variant first so an en-AU user whose
    /// language list only says "en" still gets "Print Centre".
    public static var current: [String] {
        var languages = Locale.preferredLanguages
        if let region = Locale.current.region?.identifier, let first = languages.first {
            let language = Locale(identifier: first).language.languageCode?.identifier ?? first
            let regional = "\(language)-\(region)"
            if !languages.contains(regional) { languages.insert(regional, at: 0) }
        }
        return languages
    }
}
