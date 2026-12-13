import AppKit
import Carbon

/// A global key combination in Carbon terms, as RegisterEventHotKey wants it.
struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var carbonModifiers: UInt32

    static let defaultShortcut = Shortcut(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(cmdKey))

    private static let defaultsKey = "shortcut"

    static func load() -> Shortcut {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let shortcut = try? JSONDecoder().decode(Shortcut.self, from: data) else { return defaultShortcut }
        return shortcut
    }

    /// Spotlight's own ⌘Space wins while it is on, so Latch would never see the key.
    var isBlockedBySpotlight: Bool {
        self == Self.defaultShortcut && Self.spotlightUsesCommandSpace
    }

    private static var spotlightUsesCommandSpace: Bool {
        // Hot key 64 is "Show Spotlight search". With no entry macOS uses its default, ⌘Space, on.
        let hotKeys = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString,
                                                "com.apple.symbolichotkeys" as CFString) as? [String: Any]
        guard let spotlight = hotKeys?["64"] as? [String: Any] else { return true }
        guard (spotlight["enabled"] as? Bool) == true else { return false }
        let parameters = (spotlight["value"] as? [String: Any])?["parameters"] as? [Int] ?? []
        return parameters.count >= 3 && parameters[1] == kVK_Space && parameters[2] == Int(NSEvent.ModifierFlags.command.rawValue)
    }

    func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.defaultsKey)
    }

    init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var carbon: UInt32 = 0
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        // Shift alone would make an ordinary letter a global shortcut.
        guard carbon & UInt32(cmdKey | optionKey | controlKey) != 0 else { return nil }
        self.init(keyCode: UInt32(event.keyCode), carbonModifiers: carbon)
    }

    var displayString: String {
        var s = ""
        if carbonModifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if carbonModifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if carbonModifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if carbonModifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + KeyboardLayout.name(forKeyCode: UInt16(keyCode))
    }
}

enum KeyboardLayout {
    static let specialKeys: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_Escape: "⎋",
        kVK_ForwardDelete: "⌦", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
    ]

    static func name(forKeyCode keyCode: UInt16) -> String {
        if let special = specialKeys[Int(keyCode)] { return special }
        return character(forKeyCode: keyCode)?.uppercased() ?? "#\(keyCode)"
    }

    /// The character a key produces with no modifiers in the current keyboard layout.
    static func character(forKeyCode keyCode: UInt16) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { buffer -> String? in
            guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var deadKeys: UInt32 = 0
            var length = 0
            var chars = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                        OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, chars.count, &length, &chars)
            guard status == noErr, length > 0 else { return nil }
            return String(utf16CodeUnits: chars, count: length)
        }
    }

    /// Key code that types `character` in the current layout, so Cmd-V works on Dvorak too.
    static func keyCode(for character: String) -> CGKeyCode? {
        for code in 0..<128 where self.character(forKeyCode: UInt16(code))?.lowercased() == character {
            return CGKeyCode(code)
        }
        return nil
    }
}
