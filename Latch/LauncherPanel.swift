import AppKit
import Quartz

/// Borderless panel that takes keyboard focus without activating Latch, so the app the user
/// was in stays frontmost and gets focus back when the panel closes.
final class LauncherPanel: NSPanel {
    var onCommandDigit: ((Int) -> Void)?
    var onCommandComma: (() -> Void)?
    var onCommandReturn: (() -> Void)?
    var onCommandL: (() -> Void)?
    var onCommandW: (() -> Void)?
    var onCommandY: (() -> Void)?
    weak var previewSource: QLPreviewPanelDataSource?
    /// Returns false to let the field copy its own selected text.
    var onCommandC: (() -> Bool)?
    var onModifiersChanged: ((NSEvent.ModifierFlags) -> Void)?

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

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { previewSource != nil }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = previewSource
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .flagsChanged { onModifiersChanged?(event.modifierFlags) }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, let chars = event.charactersIgnoringModifiers {
            if let digit = Int(chars), (1...9).contains(digit) {
                onCommandDigit?(digit - 1)
                return true
            }
            switch chars.lowercased() {
            case ",":
                onCommandComma?()
                return true
            case "\r":
                onCommandReturn?()
                return true
            case "l":
                onCommandL?()
                return true
            case "c":
                if onCommandC?() == true { return true }
            case "w":
                onCommandW?()
                return true
            case "y":
                onCommandY?()
                return true
            case "q", "h", "m":
                // Meant for the app behind the panel, not for quitting or hiding Latch.
                return true
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}
