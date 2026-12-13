import AppKit
import SwiftUI

/// Strong curves for one-off motion. Entrances ease out; on-screen movement eases in and out.
enum Motion {
    static func easeOut(_ duration: Double) -> Animation { .timingCurve(0.23, 1, 0.32, 1, duration: duration) }
    static func easeInOut(_ duration: Double) -> Animation { .timingCurve(0.77, 0, 0.175, 1, duration: duration) }
    static let latch = Animation.spring(duration: 0.5, bounce: 0.25)
    static let pop = Animation.spring(duration: 0.45, bounce: 0.2)
}

extension Color {
    init(_ color: NSColor) { self.init(nsColor: color) }
    static let auraBlack = Color(Aura.black)
    static let auraWhite = Color(Aura.white)
    static let auraPurple = Color(Aura.purple)
    static let auraGreen = Color(Aura.green)
    static let auraMuted = Color(Aura.white).opacity(0.55)
}

final class OnboardingModel: ObservableObject {
    enum Page: Int, CaseIterable { case intro, shortcut, paste, ready }

    @Published var page: Page = .intro
    @Published var shortcutWorks = false
    /// Counts presses so each one can show on the keycaps.
    @Published var shortcutPresses = 0
    let settings: SettingsModel
    var onFinish: (() -> Void)?

    init(settings: SettingsModel) {
        self.settings = settings
    }

    func shortcutPressed() {
        shortcutWorks = true
        shortcutPresses += 1
    }

    func advance() {
        guard let next = Page(rawValue: page.rawValue + 1) else {
            onFinish?()
            return
        }
        page = next
    }

    static let completedKey = "onboardingCompleted"
    static var isCompleted: Bool {
        get { UserDefaults.standard.bool(forKey: completedKey) }
        set { UserDefaults.standard.set(newValue, forKey: completedKey) }
    }
}

struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The footer waits for the intro's mark to finish assembling.
    @State private var footerShown = false

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(NSColor(hex: 0x211C33)), .auraBlack], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                ZStack {
                    switch model.page {
                    case .intro: IntroPage()
                    case .shortcut: ShortcutPage(model: model)
                    case .paste: PastePage(model: model)
                    case .ready: ReadyPage(model: model)
                    }
                }
                .id(model.page)
                .transition(pageTransition)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                HStack {
                    PageDots(current: model.page)
                    Spacer()
                    Button(action: model.advance) {
                        Text(model.page == .ready ? "Start" : "Continue")
                            .contentTransition(.opacity)
                            .frame(minWidth: 96)
                    }
                    .buttonStyle(AuraButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(!footerShown)
                }
                .padding(.top, 24)
                .opacity(footerShown ? 1 : 0)
            }
            .padding(.horizontal, 48)
            .padding(.top, 36)
            .padding(.bottom, 32)
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : Motion.easeOut(0.4), value: model.page)
        .frame(width: 560, height: 480)
        .ignoresSafeArea()
        .focusEffectDisabled()
        .preferredColorScheme(.dark)
        .onAppear {
            let intro = model.page == .intro && !reduceMotion
            withAnimation(intro ? Motion.easeOut(0.45).delay(1.35) : Animation.easeOut(duration: 0.2)) { footerShown = true }
        }
    }

    /// In from the right as the blur clears; out to the left, quicker, so the next page leads.
    private var pageTransition: AnyTransition {
        if reduceMotion { return .opacity.animation(.easeInOut(duration: 0.2)) }
        let insertion = AnyTransition.offset(x: 48)
            .combined(with: .opacity)
            .combined(with: .modifier(active: Blurred(radius: 8), identity: Blurred(radius: 0)))
            .animation(Motion.easeOut(0.45))
        let removal = AnyTransition.offset(x: -48)
            .combined(with: .opacity)
            .animation(Motion.easeOut(0.22))
        return .asymmetric(insertion: insertion, removal: removal)
    }
}

private struct Blurred: ViewModifier {
    let radius: CGFloat
    func body(content: Content) -> some View { content.blur(radius: radius) }
}

/// A page's parts arrive in order (title, then hero, then detail), about 60 ms apart.
/// `pop` adds a small spring scale for the hero tiles.
private struct Entrance: ViewModifier {
    let order: Int
    let pop: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 10)
            .scaleEffect(shown || reduceMotion || !pop ? 1 : 0.9)
            .onAppear {
                let delay = 0.1 + Double(order) * 0.06
                let animation: Animation = reduceMotion ? .easeOut(duration: 0.2)
                    : pop ? Motion.pop.delay(delay) : Motion.easeOut(0.45).delay(delay)
                withAnimation(animation) { shown = true }
            }
    }
}

private extension View {
    func entrance(_ order: Int, pop: Bool = false) -> some View {
        modifier(Entrance(order: order, pop: pop))
    }
}

// MARK: - Pages

private struct PageLayout<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Color.auraWhite)
                .entrance(0)
            Spacer(minLength: 24)
            content
            Spacer(minLength: 0)
        }
    }
}

private struct IntroPage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showText = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            LatchMark(reduceMotion: reduceMotion)
                .frame(width: 200, height: 200)
            VStack(spacing: 10) {
                Text("Latch")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(Color.auraWhite)
                Text("Open apps and settings, paste emoji, calculate and convert currency, all from the keyboard.")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.auraMuted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 20)
            .opacity(showText ? 1 : 0)
            .offset(y: showText || reduceMotion ? 0 : 8)
            Spacer(minLength: 0)
        }
        .onAppear {
            withAnimation(reduceMotion ? .easeInOut(duration: 0.3) : Motion.easeOut(0.45).delay(1.35)) {
                showText = true
            }
        }
    }
}

private struct ShortcutPage: View {
    @ObservedObject var model: OnboardingModel
    @ObservedObject private var settings: SettingsModel

    init(model: OnboardingModel) {
        self.model = model
        self.settings = model.settings
    }

    var body: some View {
        PageLayout(title: "Your shortcut") {
            VStack(spacing: 22) {
                KeyCaps(shortcut: settings.shortcut, lit: model.shortcutWorks, presses: model.shortcutPresses, firstOrder: 1)
                Group {
                    if model.shortcutWorks {
                        Label("Works", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Color.auraGreen)
                            .transition(.scale(scale: 0.9).combined(with: .opacity))
                    } else {
                        Text("Press it to try it.")
                            .foregroundStyle(Color.auraMuted)
                    }
                }
                .font(.system(size: 14, weight: .medium))
                .frame(height: 20)
                .animation(Motion.easeOut(0.25), value: model.shortcutWorks)
                .entrance(3)

                HStack(spacing: 10) {
                    Text("Change")
                        .foregroundStyle(Color.auraMuted)
                    ShortcutRecorder(shortcut: settings.shortcut,
                                     onChange: settings.setShortcut,
                                     onRecordingChange: { settings.onRecordingChange?($0) })
                        .frame(width: 140, height: 24)
                }
                .font(.system(size: 13))
                .entrance(4)
                if let error = settings.shortcutError {
                    Text(error).font(.callout).foregroundStyle(Color(Aura.red))
                }
                if settings.blockedBySpotlight {
                    SpotlightConflict(model: settings)
                        .buttonStyle(AuraButtonStyle(prominent: false))
                        .transition(.opacity)
                }
            }
            .animation(Motion.easeOut(0.25), value: settings.blockedBySpotlight)
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            settings.refreshSpotlightConflict()
        }
    }
}

private struct PastePage: View {
    @ObservedObject var model: OnboardingModel
    @ObservedObject private var settings: SettingsModel
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    init(model: OnboardingModel) {
        self.model = model
        self.settings = model.settings
    }

    var body: some View {
        PageLayout(title: "Paste emoji") {
            VStack(spacing: 22) {
                HStack(spacing: 14) {
                    ForEach(Array(["😂", "❤️", "👍", "🔥"].enumerated()), id: \.offset) { index, emoji in
                        Text(emoji)
                            .font(.system(size: 40))
                            .frame(width: 64, height: 64)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
                            .entrance(1 + index, pop: true)
                    }
                }
                Text("Type : and a name, like :heart. To paste the emoji into the app you were using, Latch needs Accessibility access. Without it, emoji are copied for you to paste.")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.auraMuted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .entrance(5)
                Group {
                    if settings.pasteAccess {
                        Label("Allowed", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Color.auraGreen)
                            .transition(.scale(scale: 0.9).combined(with: .opacity))
                    } else {
                        Button("Allow in Accessibility…") { settings.onRequestPasteAccess?() }
                            .buttonStyle(AuraButtonStyle(prominent: false))
                    }
                }
                .entrance(6)
            }
            .animation(Motion.easeOut(0.25), value: settings.pasteAccess)
        }
        .onReceive(poll) { _ in settings.refreshPasteAccess() }
    }
}

private struct ReadyPage: View {
    @ObservedObject var model: OnboardingModel
    @ObservedObject private var settings: SettingsModel

    init(model: OnboardingModel) {
        self.model = model
        self.settings = model.settings
    }

    private let tips = [("1+4", "Calculate, then ↩ to copy"), ("100 usd", "Convert currency"),
                        ("wifi", "Open System Settings panes"), ("→", "Actions for a result"), ("⌘1-9", "Open a result directly")]

    var body: some View {
        PageLayout(title: "Ready") {
            VStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(tips.enumerated()), id: \.offset) { index, tip in
                        Tip(keys: tip.0, text: tip.1).entrance(2 + index)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
                .entrance(1)

                Toggle("Launch at login", isOn: Binding(get: { settings.launchAtLogin }, set: settings.setLaunchAtLogin))
                    .toggleStyle(.switch)
                    .tint(Color.auraPurple)
                    .foregroundStyle(Color.auraWhite)
                    .entrance(2 + tips.count)
                if let error = settings.launchAtLoginError {
                    Text(error).font(.callout).foregroundStyle(Color(Aura.red))
                }
            }
        }
    }
}

private struct Tip: View {
    let keys: String
    let text: String

    var body: some View {
        HStack(spacing: 14) {
            Text(keys)
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(Color.auraPurple)
                .frame(width: 84, alignment: .leading)
            Text(text)
                .font(.system(size: 14))
                .foregroundStyle(Color.auraWhite)
        }
    }
}

// MARK: - Pieces

private struct PageDots: View {
    let current: OnboardingModel.Page

    var body: some View {
        HStack(spacing: 6) {
            ForEach(OnboardingModel.Page.allCases, id: \.rawValue) { page in
                Capsule()
                    .fill(page == current ? Color.auraPurple : Color.white.opacity(0.18))
                    .frame(width: page == current ? 18 : 6, height: 6)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Step \(current.rawValue + 1) of \(OnboardingModel.Page.allCases.count)")
    }
}

private struct KeyCaps: View {
    let shortcut: Shortcut
    let lit: Bool
    var presses = 0
    /// Entrance order of the first cap; the rest follow one step apart.
    var firstOrder = 1
    @State private var pressed = false

    var body: some View {
        HStack(spacing: 10) {
            ForEach(Array(shortcut.displayParts.enumerated()), id: \.offset) { index, part in
                Text(part)
                    .font(.system(size: 30, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.auraWhite)
                    .frame(minWidth: 72, minHeight: 72)
                    .padding(.horizontal, part.count > 1 ? 14 : 0)
                    .background(
                        RoundedRectangle(cornerRadius: 16)
                            .fill(LinearGradient(colors: [Color.white.opacity(0.10), Color.white.opacity(0.04)],
                                                 startPoint: .top, endPoint: .bottom))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .strokeBorder(lit ? Color.auraGreen.opacity(0.8) : Color.white.opacity(0.12), lineWidth: 1.5)
                    )
                    .shadow(color: lit ? Color.auraGreen.opacity(0.35) : .clear, radius: 14)
                    .entrance(firstOrder + index, pop: true)
            }
        }
        .scaleEffect(pressed ? 0.94 : 1)
        .offset(y: pressed ? 2 : 0)
        .animation(Motion.easeOut(0.3), value: lit)
        .onChange(of: presses) {
            // Down quickly like a real key, then back up on a spring.
            withAnimation(Motion.easeOut(0.08)) { pressed = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                withAnimation(Motion.pop) { pressed = false }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Shortcut \(shortcut.displayString)")
    }
}

struct AuraButtonStyle: ButtonStyle {
    var prominent = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(prominent ? Color.auraBlack : Color.auraWhite)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(prominent ? Color.auraPurple : Color.white.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.white.opacity(prominent ? 0 : 0.12), lineWidth: 1)
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Motion.easeOut(0.12), value: configuration.isPressed)
    }
}

// MARK: - Animated mark

/// The app icon, assembled: the tile settles, the L rises, its foot slides out into the
/// keeper and the strap drops over it. Geometry matches Tools/make_icon.swift (1024 grid,
/// converted to top-left origin).
struct LatchMark: View {
    let reduceMotion: Bool

    @State private var tile = false
    @State private var keeper = false
    @State private var upright = false
    @State private var foot = false
    @State private var strap = false
    @State private var glow = false

    private static let lavender = LinearGradient(
        stops: [.init(color: Color(NSColor(hex: 0xC3A6FF)), location: 0),
                .init(color: Color(NSColor(hex: 0xA277FF)), location: 0.55),
                .init(color: Color(NSColor(hex: 0x7E55E0)), location: 1)],
        startPoint: .topLeading, endPoint: .bottomTrailing)

    var body: some View {
        GeometryReader { proxy in
            let s = proxy.size.width / 1024
            ZStack(alignment: .topLeading) {
                tileView(s)
                part(x: 604, y: 574, w: 136, h: 204, s: s) {
                    RoundedRectangle(cornerRadius: 40 * s)
                        .fill(Color(NSColor(hex: 0x221D36)))
                        .overlay(RoundedRectangle(cornerRadius: 40 * s).strokeBorder(Color.auraPurple.opacity(0.45), lineWidth: 6 * s))
                }
                .opacity(keeper ? 1 : 0)

                // One shadow for the whole L, so the upright does not shade its own foot.
                ZStack(alignment: .topLeading) {
                    // The foot slides out from under the upright, clipped to its final shape.
                    part(x: 284, y: 620, w: 420, h: 104, s: s) {
                        RoundedRectangle(cornerRadius: 52 * s).fill(Self.lavender)
                            .offset(x: foot ? 0 : -316 * s)
                            .frame(width: 420 * s, height: 104 * s)
                            .clipShape(RoundedRectangle(cornerRadius: 52 * s))
                    }
                    part(x: 284, y: 284, w: 104, h: 440, s: s) {
                        ZStack(alignment: .topLeading) {
                            RoundedRectangle(cornerRadius: 52 * s).fill(Self.lavender)
                            RoundedRectangle(cornerRadius: 6 * s)
                                .fill(Color.white.opacity(0.25))
                                .frame(width: 12 * s, height: 290 * s)
                                .offset(x: 22 * s, y: 30 * s)
                        }
                    }
                    .offset(y: upright ? 0 : 60 * s)
                }
                .compositingGroup()
                .shadow(color: .black.opacity(0.5), radius: 11 * s, y: 10 * s)
                .opacity(upright ? 1 : 0)

                part(x: 640, y: 590, w: 64, h: 164, s: s) {
                    RoundedRectangle(cornerRadius: 30 * s)
                        .fill(LinearGradient(colors: [Color(NSColor(hex: 0xB8FFE8)), .auraGreen], startPoint: .top, endPoint: .bottom))
                }
                .shadow(color: .black.opacity(0.55), radius: 7 * s, x: -6 * s, y: 4 * s)
                .offset(y: strap ? 0 : -48 * s)
                .opacity(strap ? 1 : 0)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
        .onAppear(perform: play)
    }

    private func tileView(_ s: CGFloat) -> some View {
        part(x: 100, y: 100, w: 824, h: 824, s: s) {
            ZStack {
                RoundedRectangle(cornerRadius: 186 * s, style: .continuous)
                    .fill(LinearGradient(colors: [Color(NSColor(hex: 0x2B2445)), .auraBlack], startPoint: .top, endPoint: .bottom))
                RadialGradient(colors: [Color.auraPurple.opacity(glow ? 0.6 : 0.35), Color.auraPurple.opacity(0)],
                               center: UnitPoint(x: 0.5, y: 0.44), startRadius: 0, endRadius: 420 * s)
                    .clipShape(RoundedRectangle(cornerRadius: 186 * s, style: .continuous))
                RoundedRectangle(cornerRadius: 184 * s, style: .continuous)
                    .strokeBorder(Color.auraWhite.opacity(0.12), lineWidth: 4 * s)
            }
            .shadow(color: .black.opacity(0.45), radius: 14 * s, y: 12 * s)
        }
        .scaleEffect(tile ? 1 : 0.94)
        .opacity(tile ? 1 : 0)
    }

    private func part<Content: View>(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, s: CGFloat,
                                     @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(width: w * s, height: h * s)
            .offset(x: x * s, y: y * s)
            .frame(width: 1024 * s, height: 1024 * s, alignment: .topLeading)
    }

    private func play() {
        if reduceMotion {
            withAnimation(.easeInOut(duration: 0.3)) {
                tile = true; keeper = true; upright = true; foot = true; strap = true
            }
            return
        }
        withAnimation(Motion.easeOut(0.5)) { tile = true }
        withAnimation(Motion.easeOut(0.3).delay(0.25)) { keeper = true }
        withAnimation(Motion.easeOut(0.45).delay(0.35)) { upright = true }
        withAnimation(Motion.easeInOut(0.5).delay(0.65)) { foot = true }
        withAnimation(Motion.latch.delay(1.1)) { strap = true }
        withAnimation(Motion.easeOut(0.2).delay(1.2)) { glow = true }
        withAnimation(.easeInOut(duration: 0.6).delay(1.4)) { glow = false }
    }
}

extension Shortcut {
    /// Modifier symbols and the key as separate caps: ["⌘", "E"].
    var displayParts: [String] {
        let full = displayString
        let modifiers = full.prefix { "⌃⌥⇧⌘".contains($0) }
        return modifiers.map(String.init) + [String(full.dropFirst(modifiers.count))]
    }
}
