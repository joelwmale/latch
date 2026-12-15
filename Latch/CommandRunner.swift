import AppKit
import ApplicationServices
import LatchCore

/// Carries out system commands with public APIs: power events go to loginwindow as Apple
/// events (TN2062), Empty Trash asks Finder, the rest use NSWorkspace, NSRunningApplication
/// and pmset.
final class CommandRunner {
    private let usage: UsageStore
    private let audio: AudioOutputs?

    init(usage: UsageStore, audio: AudioOutputs? = nil) {
        self.usage = usage
        self.audio = audio
    }

    func recordUse(_ command: SystemCommand) {
        usage.record(.launcherLaunch, key: command.id)
    }

    func run(_ command: SystemCommand) {
        recordUse(command)
        switch command.action {
        case .lock: lockScreen()
        case .sleep: pmset("sleepnow")
        case .sleepDisplays: pmset("displaysleepnow")
        case .screenSaver:
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app"))
        case .restart: sendToLoginWindow("rest")
        case .shutDown: sendToLoginWindow("shut")
        case .logOut: sendToLoginWindow("rlgo")
        case .emptyTrash: emptyTrash()
        case .ejectAll: ejectAll()
        case .quitAll: quitAll()
        case .quitApp: target(command)?.terminate()
        case .forceQuitApp: target(command)?.forceTerminate()
        case .toggleDarkMode:
            runScript("tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode", "Toggle Dark Mode")
        case .hideOthers: hideApps(keepingFrontmost: true)
        case .hideAll: hideApps(keepingFrontmost: false)
        case .latchSettings, .welcomeTour:
            break // Opened by LauncherController, which owns the windows.
        case .toggleMute:
            runScript("set volume output muted not (output muted of (get volume settings))", "Toggle Mute")
        case .switchOutput:
            guard let output = command.output else { return }
            if audio?.select(uid: output.uid) == true {
                ToastWindow.show(title: "Sound output", text: output.name)
            } else {
                ToastWindow.show(title: "Couldn't switch output", text: "\(output.name) is no longer connected", isError: true)
            }
        }
    }

    static func runningApps() -> [RunningApp] {
        let own = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != own && !$0.isTerminated }
            .map { RunningApp(name: $0.localizedName ?? "App", bundleID: $0.bundleIdentifier, path: $0.bundleURL?.path,
                              pid: $0.processIdentifier) }
    }

    private func target(_ command: SystemCommand) -> NSRunningApplication? {
        guard let pid = command.target?.pid else { return nil }
        return NSRunningApplication(processIdentifier: pid)
    }

    /// macOS has no public lock call; ⌃⌘Q is the system's own Lock Screen shortcut. Without
    /// Accessibility access, sleeping the displays locks when a password is required after sleep.
    private func lockScreen() {
        guard AXIsProcessTrusted(), let q = KeyboardLayout.keyCode(for: "q") else {
            pmset("displaysleepnow")
            return
        }
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: q, keyDown: down)
            event?.flags = [.maskCommand, .maskControl]
            event?.post(tap: .cgAnnotatedSessionEventTap)
        }
    }

    private func pmset(_ argument: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = [argument]
        do {
            try process.run()
        } catch {
            fail("pmset \(argument)", error)
        }
    }

    /// kAERestart, kAEShutDown and kAEReallyLogOut: apps are asked to quit and can cancel.
    private func sendToLoginWindow(_ eventID: String) {
        let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.loginwindow")
        let event = NSAppleEventDescriptor(eventClass: Self.fourCharCode("aevt"), eventID: Self.fourCharCode(eventID),
                                           targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try event.sendEvent(options: [.noReply], timeout: 5)
            } catch {
                DispatchQueue.main.async { self.fail("loginwindow \(eventID)", error) }
            }
        }
    }

    private func emptyTrash() {
        runScript("""
        ignoring application responses
            tell application "Finder" to empty trash
        end ignoring
        """, "Empty Trash")
    }

    private func runScript(_ source: String, _ what: String) {
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            log.error("\(what, privacy: .public) failed: \(error, privacy: .public)")
            NSSound.beep()
        }
    }

    /// Runs once focus is back with the app the panel was opened over, which "Hide Other Apps" keeps.
    private func hideApps(keepingFrontmost: Bool) {
        let keep = keepingFrontmost ? NSWorkspace.shared.frontmostApplication?.processIdentifier : nil
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard app.processIdentifier != keep, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { continue }
            app.hide()
        }
    }

    private func ejectAll() {
        let keys: [URLResourceKey] = [.volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsInternalKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        let ejectable = volumes.filter { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return false }
            return values.volumeIsEjectable == true || (values.volumeIsRemovable == true && values.volumeIsInternal != true)
        }
        guard !ejectable.isEmpty else {
            NSSound.beep()
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            for volume in ejectable {
                do {
                    try NSWorkspace.shared.unmountAndEjectDevice(at: volume)
                } catch {
                    DispatchQueue.main.async { self.fail("eject \(volume.path)", error) }
                }
            }
        }
    }

    private func quitAll() {
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  app.bundleIdentifier != "com.apple.finder" else { continue }
            app.terminate()
        }
    }

    private func fail(_ what: String, _ error: Error) {
        log.error("\(what, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        NSSound.beep()
    }

    static func fourCharCode(_ string: String) -> FourCharCode {
        string.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
    }
}
