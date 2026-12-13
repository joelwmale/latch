import AppKit
import ApplicationServices
import LatchCore
import os

let log = Logger(subsystem: "com.joelmale.Latch", category: "latch")

/// Opens apps and counts them as used once they open.
final class AppLauncher {
    private let usage: UsageStore

    init(usage: UsageStore) {
        self.usage = usage
    }

    func open(_ record: AppRecord, onFailure: @escaping () -> Void = {}) {
        // The activation this launch causes may arrive before the completion handler.
        usage.suppressActivations(of: record.key, for: 10)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let completion: (NSRunningApplication?, Error?) -> Void = { [usage] _, error in
            DispatchQueue.main.async {
                if let error {
                    log.error("Could not open \(record.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    NSSound.beep()
                    onFailure()
                    return
                }
                usage.record(.launcherLaunch, key: record.key, path: record.path)
            }
        }
        if let settings = record.settingsURL.flatMap(URL.init(string:)) {
            // The pane opens inside System Settings, whose activation should not count too.
            usage.suppressActivations(of: AppRecord.usageKey(bundleID: Self.systemSettingsBundleID, path: ""), for: 10)
            NSWorkspace.shared.open(settings, configuration: configuration, completionHandler: completion)
        } else {
            NSWorkspace.shared.openApplication(at: record.url, configuration: configuration, completionHandler: completion)
        }
    }

    static let systemSettingsBundleID = "com.apple.systempreferences"
}

/// Counts apps the user switches to outside the launcher.
final class ActivationObserver {
    private var token: NSObjectProtocol?

    init(usage: UsageStore) {
        let ownBundleID = Bundle.main.bundleIdentifier
        token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier != ownBundleID,
                  let path = app.bundleURL?.path else { return }
            usage.record(.activation, key: AppRecord.usageKey(bundleID: app.bundleIdentifier, path: path))
        }
    }

    deinit {
        if let token { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    }
}

/// Puts text on the pasteboard and sends Cmd-V to the frontmost app, then puts the
/// previous pasteboard contents back. Posting the keystroke needs Accessibility access;
/// without it the text is left on the pasteboard.
final class TextPaster {
    private var prompted = false

    var isTrusted: Bool { AXIsProcessTrusted() }

    func requestAccess() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// Returns false when it could only copy.
    @discardableResult
    func paste(_ text: String, into target: NSRunningApplication?) -> Bool {
        let pasteboard = NSPasteboard.general
        let saved = snapshot(pasteboard)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let ours = pasteboard.changeCount

        guard isTrusted else {
            if !prompted {
                prompted = true
                requestAccess()
            }
            return false
        }
        whenActive(target, deadline: Date().addingTimeInterval(1)) {
            Self.postCommandV()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                guard pasteboard.changeCount == ours else { return }
                self.restore(saved, to: pasteboard)
            }
        }
        return true
    }

    /// Activation is asynchronous; Cmd-V must not arrive before the target is frontmost.
    private func whenActive(_ target: NSRunningApplication?, deadline: Date, _ work: @escaping () -> Void) {
        let ready = target == nil || target?.isActive == true || Date() > deadline
        guard ready else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { self.whenActive(target, deadline: deadline, work) }
            return
        }
        // One more beat for the target's key window to take focus.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03, execute: work)
    }

    private static func postCommandV() {
        let key = KeyboardLayout.keyCode(for: "v") ?? 9
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
            event?.flags = .maskCommand
            event?.post(tap: .cgAnnotatedSessionEventTap)
        }
    }

    private func snapshot(_ pasteboard: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        (pasteboard.pasteboardItems ?? []).map { item in
            var types: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { types[type] = data }
            }
            return types
        }
    }

    private func restore(_ items: [[NSPasteboard.PasteboardType: Data]], to pasteboard: NSPasteboard) {
        guard !items.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.writeObjects(items.map { types in
            let item = NSPasteboardItem()
            for (type, data) in types { item.setData(data, forType: type) }
            return item
        })
    }
}
