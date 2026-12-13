import AppKit

/// Borderless panel that takes keyboard focus without activating Latch, so the app the user
/// was in stays frontmost and gets focus back when the panel closes.
final class LauncherPanel: NSPanel {
    var onCommandDigit: ((Int) -> Void)?
    var onCommandComma: (() -> Void)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 680, height: 64),
                   styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isMovable = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, let chars = event.charactersIgnoringModifiers {
            if let digit = Int(chars), (1...9).contains(digit) {
                onCommandDigit?(digit - 1)
                return true
            }
            if chars == "," {
                onCommandComma?()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}
