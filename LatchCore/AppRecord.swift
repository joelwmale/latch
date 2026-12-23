import Foundation

/// Cheap change detector for a bundle: if none of these move, the metadata is not re-read.
public struct BundleFingerprint: Codable, Hashable, Sendable {
    public var bundleModified: Double
    public var infoPlistModified: Double
    public var infoPlistSize: Int
    public var inode: UInt64
}

public struct AppRecord: Codable, Hashable, Sendable, Identifiable {
    /// Where the bundle lives, as found under a watched root (a symlink is kept as the link).
    public var path: String
    public var bundleID: String?
    /// Name shown in results, localized for the user's preferred languages and region.
    public var displayName: String
    /// Every name the app answers to: localized and base bundle names, the file name.
    public var names: [String]
    public var version: String?
    public var fingerprint: BundleFingerprint
    /// Set for a System Settings pane, which opens by URL rather than as an app.
    public var settingsURL: String?

    public var isSettingsPane: Bool { settingsURL != nil }

    public var id: String { path }

    /// Stable identity for usage and aliases: survives moves, renames and updates.
    public var key: String {
        isSettingsPane ? "settings:\((bundleID ?? path).lowercased())" : Self.usageKey(bundleID: bundleID, path: path)
    }

    public static func usageKey(bundleID: String?, path: String) -> String {
        bundleID.map { "bundle:\($0.lowercased())" } ?? "path:\(path)"
    }

    public var url: URL { URL(fileURLWithPath: path) }

    public init(path: String, bundleID: String?, displayName: String, names: [String], version: String?,
                fingerprint: BundleFingerprint, settingsURL: String? = nil) {
        self.settingsURL = settingsURL
        self.path = path
        self.bundleID = bundleID
        self.displayName = displayName
        self.names = names
        self.version = version
        self.fingerprint = fingerprint
    }
}

private struct CopyIdentity: Hashable {
    let key: String
    let displayName: String
}

extension Array where Element == AppRecord {
    /// One record per app and name, the newest version of each. Copies the user can tell
    /// apart by name (Xcode, Xcode-beta) are all kept.
    public func collapsingCopies() -> [AppRecord] {
        var kept: [AppRecord] = []
        var positions: [CopyIdentity: Int] = [:]
        for record in self {
            let identity = CopyIdentity(key: record.key, displayName: record.displayName)
            guard let position = positions[identity] else {
                positions[identity] = kept.count
                kept.append(record)
                continue
            }
            if record.isPreferredCopy(over: kept[position]) { kept[position] = record }
        }
        return kept
    }
}

private extension AppRecord {
    func isPreferredCopy(over other: AppRecord) -> Bool {
        switch (version ?? "").compare(other.version ?? "", options: .numeric) {
        case .orderedDescending: return true
        case .orderedAscending: return false
        case .orderedSame: return path < other.path
        }
    }
}
