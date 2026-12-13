import AppKit

/// Aura Dark palette (github.com/daltonmenezes/aura-theme, MIT).
enum Aura {
    static let black = NSColor(hex: 0x15141B)
    static let white = NSColor(hex: 0xEDECEE)
    static let whiteSoft = NSColor(hex: 0xBDBDBD)
    static let gray = NSColor(hex: 0x6D6D6D)
    static let purple = NSColor(hex: 0xA277FF)
    static let purpleFading = NSColor(hex: 0x3D375E)
    static let green = NSColor(hex: 0x61FFCA)
    static let orange = NSColor(hex: 0xFFCA85)
    static let pink = NSColor(hex: 0xF694FF)
    static let blue = NSColor(hex: 0x82E2FF)
    static let red = NSColor(hex: 0xFF6767)
}

struct Theme {
    let surface: NSColor
    let useBlur: Bool
    let border: NSColor
    let fieldFill: NSColor
    let fieldBorder: NSColor?
    let primaryText: NSColor
    let secondaryText: NSColor
    let selectionFill: NSColor
    let selectionBorder: NSColor?
    let selectedSecondaryText: NSColor
    let accessoryText: NSColor
    let selectedAccessoryText: NSColor
    let caret: NSColor

    static var current: Theme {
        let workspace = NSWorkspace.shared
        // LATCH_INCREASE_CONTRAST previews the variant without changing system settings.
        let forced = ProcessInfo.processInfo.environment["LATCH_INCREASE_CONTRAST"] != nil
        return make(increaseContrast: forced || workspace.accessibilityDisplayShouldIncreaseContrast,
                    reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency)
    }

    static func make(increaseContrast: Bool, reduceTransparency: Bool) -> Theme {
        if increaseContrast {
            return Theme(
                surface: Aura.black,
                useBlur: false,
                border: Aura.purple,
                fieldFill: Aura.purpleFading,
                fieldBorder: Aura.whiteSoft,
                primaryText: .white,
                secondaryText: Aura.whiteSoft,
                selectionFill: Aura.purple.withAlphaComponent(0.55),
                selectionBorder: Aura.white,
                selectedSecondaryText: .white,
                accessoryText: Aura.whiteSoft,
                selectedAccessoryText: .white,
                caret: Aura.purple
            )
        }
        return Theme(
            surface: Aura.black.withAlphaComponent(reduceTransparency ? 1 : 0.82),
            useBlur: !reduceTransparency,
            border: Aura.white.withAlphaComponent(0.1),
            fieldFill: Aura.purpleFading.withAlphaComponent(0.45),
            fieldBorder: nil,
            primaryText: Aura.white,
            secondaryText: Aura.gray,
            selectionFill: Aura.purple.withAlphaComponent(0.3),
            selectionBorder: nil,
            selectedSecondaryText: Aura.white.withAlphaComponent(0.72),
            accessoryText: Aura.gray,
            selectedAccessoryText: Aura.white,
            caret: Aura.purple
        )
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: alpha)
    }
}
