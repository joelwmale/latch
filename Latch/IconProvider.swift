import AppKit
import LatchCore

/// App icons rendered once to 36pt @2x bitmaps, cached in memory and on disk so a restart
/// shows icons without asking LaunchServices again. Decoding runs off the main thread.
final class IconProvider {
    static let pointSize: CGFloat = 36
    private static let pixelSize = 72

    private let queue = DispatchQueue(label: "latch.icons", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock()
    private var memory: [String: NSImage] = [:]
    private var inFlight: [String: [(NSImage) -> Void]] = [:]
    private let directory: URL

    init(directory: URL = Storage.directory.appendingPathComponent("Icons", isDirectory: true)) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func cachedIcon(for record: AppRecord) -> NSImage? {
        lock.withLock { memory[cacheKey(record)] }
    }

    /// Calls back on the main thread, immediately if the icon is in memory.
    func icon(for record: AppRecord, completion: @escaping (NSImage) -> Void) {
        let key = cacheKey(record)
        fetch(key: key, completion: completion) { [self] in load(record, key: key) }
    }

    func cachedIcon(forPath path: String) -> NSImage? {
        lock.withLock { memory["path:" + path] }
    }

    /// Icons for files and running apps: kept in memory only, since they come and go.
    func icon(forPath path: String, completion: @escaping (NSImage) -> Void) {
        fetch(key: "path:" + path, completion: completion) { [self] in
            render(NSWorkspace.shared.icon(forFile: path)).map(image(from:)) ?? NSWorkspace.shared.icon(forFile: path)
        }
    }

    private func fetch(key: String, completion: @escaping (NSImage) -> Void, produce: @escaping () -> NSImage) {
        lock.lock()
        if let image = memory[key] {
            lock.unlock()
            completion(image)
            return
        }
        if inFlight[key] != nil {
            inFlight[key]?.append(completion)
            lock.unlock()
            return
        }
        inFlight[key] = [completion]
        lock.unlock()

        queue.async { [self] in
            let image = produce()
            lock.lock()
            memory[key] = image
            let waiting = inFlight.removeValue(forKey: key) ?? []
            lock.unlock()
            DispatchQueue.main.async { waiting.forEach { $0(image) } }
        }
    }

    func prewarm(_ records: [AppRecord]) {
        for record in records {
            queue.async(qos: .utility) { [self] in
                let key = cacheKey(record)
                guard lock.withLock({ memory[key] == nil && inFlight[key] == nil }) else { return }
                let image = load(record, key: key)
                lock.withLock { memory[key] = image }
            }
        }
    }

    private func load(_ record: AppRecord, key: String) -> NSImage {
        let file = directory.appendingPathComponent("\(key).png")
        if let data = try? Data(contentsOf: file), let rep = NSBitmapImageRep(data: data) {
            return image(from: rep)
        }
        let source = NSWorkspace.shared.icon(forFile: record.path)
        guard let rep = render(source) else { return source }
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: file, options: .atomic)
        }
        return image(from: rep)
    }

    private func render(_ source: NSImage) -> NSBitmapImageRep? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Self.pixelSize, pixelsHigh: Self.pixelSize,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        source.draw(in: NSRect(x: 0, y: 0, width: Self.pixelSize, height: Self.pixelSize))
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    private func image(from rep: NSBitmapImageRep) -> NSImage {
        let image = NSImage(size: NSSize(width: Self.pointSize, height: Self.pointSize))
        image.addRepresentation(rep)
        return image
    }

    /// Changes when the bundle is replaced, so an updated app gets its new icon.
    private func cacheKey(_ record: AppRecord) -> String {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in "\(record.path)|\(record.fingerprint.bundleModified)|\(record.fingerprint.inode)".utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01B3
        }
        return String(hash, radix: 16)
    }
}
