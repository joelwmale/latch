import Foundation
@testable import LatchCore

/// A clock tests can move forward.
final class TestClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)

    func advance(days: Double = 0, minutes: Double = 0) {
        now = now.addingTimeInterval(days * 86_400 + minutes * 60)
    }
}

enum Fixtures {
    static func record(_ name: String, bundleID: String? = nil, path: String? = nil, names: [String]? = nil) -> AppRecord {
        let id = bundleID ?? "com.example.\(name.lowercased().filter { $0.isLetter || $0.isNumber })"
        return AppRecord(
            path: path ?? "/Applications/\(name).app",
            bundleID: id,
            displayName: name,
            names: names ?? [name],
            version: "1.0",
            fingerprint: BundleFingerprint(bundleModified: 0, infoPlistModified: 0, infoPlistSize: 0, inode: 0)
        )
    }

    /// An ordinary spread of installed apps, including near neighbours of the queries tested.
    static let apps: [AppRecord] = [
        record("Pritunl"),
        record("Print Centre", bundleID: "com.apple.printcenter", path: "/System/Applications/Utilities/Print Center.app", names: ["Print Centre", "Print Center"]),
        record("Preview"),
        record("Photos"),
        record("Pages"),
        record("ProtonVPN"),
        record("Safari"),
        record("Slack"),
        record("Sketch"),
        record("Terminal"),
        record("TextEdit"),
        record("Visual Studio Code"),
        record("Codeshot"),
        record("Activity Monitor"),
        record("System Settings"),
        record("Café Lounge"),
        record("zoom.us"),
        record("TablePlus"),
    ]

    static func tempDirectory(_ name: String = UUID().uuidString) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("LatchTests-\(name)", isDirectory: true)
        try? FileManager.default.removeItem(at: url)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Writes a minimal valid app bundle. The executable is a copy of /usr/bin/true.
    @discardableResult
    static func makeBundle(at url: URL, name: String, bundleID: String, version: String = "1.0", executable: Bool = true) -> URL {
        let contents = url.appendingPathComponent("Contents")
        try! FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleExecutable": name,
            "CFBundleIdentifier": bundleID,
            "CFBundleName": name,
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": version,
        ]
        let data = try! PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try! data.write(to: contents.appendingPathComponent("Info.plist"))
        if executable { writeExecutable(in: url, name: name) }
        return url
    }

    static func writeExecutable(in bundle: URL, name: String) {
        let exe = bundle.appendingPathComponent("Contents/MacOS/\(name)")
        try? FileManager.default.removeItem(at: exe)
        try! FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: exe.path)
    }

    /// Builds the bundle in a staging folder, then renames it into place, so it becomes
    /// available at one instant. Returns systemUptime just after the rename.
    @discardableResult
    static func install(name: String, bundleID: String, into directory: URL, staging: URL, fileName: String? = nil) -> TimeInterval {
        let file = (fileName ?? name) + ".app"
        let staged = staging.appendingPathComponent(file)
        try? FileManager.default.removeItem(at: staged)
        makeBundle(at: staged, name: name, bundleID: bundleID)
        try! FileManager.default.moveItem(at: staged, to: directory.appendingPathComponent(file))
        return ProcessInfo.processInfo.systemUptime
    }
}
