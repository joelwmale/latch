import Foundation

public struct ScanRoot: Hashable, Sendable {
    /// The path as configured, e.g. /Applications.
    public let path: String
    /// realpath() of `path`; FSEvents reports real paths (/private/var/..., not /var/...).
    public let realPath: String
    /// How many plain folders deep to look for bundles (/Applications/Setapp/X.app is depth 1).
    public let maxDepth: Int

    public init(_ path: String, maxDepth: Int = 4) {
        self.path = (path as NSString).standardizingPath
        realPath = ScanRoot.realPath(of: self.path)
        self.maxDepth = maxDepth
    }

    static func realPath(of path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Maps an FSEvents (real) path back into this root's configured spelling.
    func configuredPath(forReal real: String) -> String? {
        if real == realPath { return path }
        guard real.hasPrefix(realPath + "/") else { return nil }
        return path + real.dropFirst(realPath.count)
    }

    public static var standard: [ScanRoot] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            ScanRoot("/Applications"),
            ScanRoot("/System/Applications"),
            ScanRoot("\(home)/Applications"),
            ScanRoot("/System/Library/CoreServices/Applications", maxDepth: 0),
        ]
    }
}

public enum AppScanner {
    /// Every `.app` under the roots. Does not descend into bundles, hidden folders, or
    /// symlinked folders (which could loop); a symlink to an app is kept as found.
    public static func bundlePaths(in roots: [ScanRoot]) -> [String] {
        var found: [String] = []
        for root in roots {
            collect(directory: root.path, depth: 0, maxDepth: root.maxDepth, into: &found)
        }
        return found
    }

    public static func bundlePaths(under directory: String, root: ScanRoot) -> [String] {
        if directory.hasSuffix(".app") { return [directory] }
        let relative = directory == root.path ? "" : String(directory.dropFirst(root.path.count + 1))
        let depth = relative.isEmpty ? 0 : relative.split(separator: "/").count
        var found: [String] = []
        collect(directory: directory, depth: depth, maxDepth: root.maxDepth, into: &found)
        return found
    }

    static func collect(directory: String, depth: Int, maxDepth: Int, into found: inout [String]) {
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return }
        for item in items where !item.hasPrefix(".") {
            let path = (directory as NSString).appendingPathComponent(item)
            if item.hasSuffix(".app") {
                found.append(path)
                continue
            }
            guard depth < maxDepth else { continue }
            var info = stat()
            guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { continue }
            if isPackage(item) { continue }
            collect(directory: path, depth: depth + 1, maxDepth: maxDepth, into: &found)
        }
    }

    static let packageExtensions: Set<String> = ["framework", "bundle", "plugin", "kext", "xpc", "appex", "prefPane", "pkg", "mpkg", "photoslibrary", "musiclibrary"]

    static func isPackage(_ name: String) -> Bool {
        packageExtensions.contains((name as NSString).pathExtension)
    }

    /// The outermost `.app` that `path` is inside of or equal to, relative to `root`.
    static func enclosingBundle(of path: String, root: ScanRoot) -> String? {
        guard path.count > root.path.count else { return nil }
        let relative = path.dropFirst(root.path.count + 1)
        var current = root.path
        for component in relative.split(separator: "/") {
            current += "/" + component
            if component.hasSuffix(".app") { return current }
        }
        return nil
    }
}
