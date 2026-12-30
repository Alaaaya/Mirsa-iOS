import SwiftUI
import UIKit
import CoreMotion

// MARK: - Mirsa Motion: SwiftUI / UIKit / CoreMotion layer
//
// Written from scratch for Mirsa.
//
// Settings › Motion stores a primary style and a set of add-on effects
// (MirsaMotionCore.swift). This file turns those settings into the real motion used
// across Mirsa: style-aware springs for the shared MirsaMotion roles, staggered card
// entrances, liquid-glass sheen, tap ripples, long-press reveal, gyro parallax,
// the ambient harbor loading glow, hero matched-geometry helpers and the
// progress → checkmark morph. Every animated effect reads Reduce Motion and
// collapses to a short fade (or nothing) when it is on.

extension MirsaMotion {
    /// The style currently saved in Settings › Motion.
    static var currentStyle: MirsaMotionStyle { MirsaMotionStore.currentStyle }
    /// The add-on effects currently saved in Settings › Motion.
    static var currentEffects: MirsaMotionEffects { MirsaMotionStore.currentEffects }
    /// True when the owner picked "Off": no custom animation plays.
    static var isInstantStyle: Bool { MirsaMotionStore.currentStyle.preset.isInstant }

    /// The preset in effect right now (Off when Reduce Motion is on).
    static func preset(reduceMotion: Bool = false,
                       style: MirsaMotionStyle = MirsaMotionStore.currentStyle) -> MirsaMotionPreset {
        MirsaMotionPlan.preset(style: style, reduceMotion: reduceMotion)
    }

    /// SwiftUI curve for a style/role: the single mapping used by every role constant.
    /// Callers that know Reduce Motion (SwiftUI views) pass their environment value.
    static func animation(for role: MirsaMotionRole, reduceMotion: Bool = false,
                          style: MirsaMotionStyle = MirsaMotionStore.currentStyle) -> Animation? {
        animation(MirsaMotionPlan.curve(role: role, style: style, reduceMotion: reduceMotion))
    }

    static func animation(_ curve: MirsaMotionCurve) -> Animation? {
        switch curve {
        case .spring(let response, let damping):
            return .spring(response: response, dampingFraction: damping)
        case .ease(let duration):
            return .easeInOut(duration: duration)
        case .instant:
            return nil
        }
    }
}

// MARK: - Staggered entrance for grids / lists

/// Adds the current style's stagger delay to `mirsaAppear` for the `index`-th card.
struct MirsaMotionStagger: ViewModifier {
    let index: Int
    @AppStorage(MirsaMotionKeys.style) private var styleRaw = MirsaMotionStyle.default.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let preset = MirsaMotionPlan.preset(style: MirsaMotionStyle.resolve(raw: styleRaw), reduceMotion: reduceMotion)
        content.mirsaAppear(delay: Double(min(max(index, 0), 12)) * preset.stagger)
    }
}

extension View {
    /// Staggered entrance using the style chosen in Settings › Motion.
    func mirsaMotionStagger(index: Int) -> some View {
        modifier(MirsaMotionStagger(index: index))
    }

    /// Long-press lift + soft backdrop blur (add-on effect «Press & reveal»).
    func mirsaPressReveal(cornerRadius: CGFloat = 26) -> some View {
        modifier(MirsaPressRevealModifier(cornerRadius: cornerRadius))
    }

    /// Light gyro parallax (add-on effect «Gyro parallax»). The observer stops itself in
    /// the background, under Reduce Motion and on devices without a gyro (Simulator).
    func mirsaParallax(depth: CGFloat = 8) -> some View {
        modifier(MirsaParallaxModifier(depth: depth))
    }

    /// Layered card-deck shadow (Deck Physics style).
    func mirsaDeckCard(cornerRadius: CGFloat = 26) -> some View {
        modifier(MirsaDeckCardModifier(cornerRadius: cornerRadius))
    }

    /// Connected matched-geometry hero transition when «Hero transitions» is on.
    func mirsaHero(id: String, in namespace: Namespace.ID, enabled: Bool) -> some View {
        modifier(MirsaHeroMatchModifier(id: id, namespace: namespace, enabled: enabled))
    }
}

// MARK: - Living touch: ripple + sheen

/// Soft expanding ring drawn over a pressed button/card.
struct MirsaTapRipple: View {
    let active: Bool

    var body: some View {
        GeometryReader { geo in
            Circle()
                .strokeBorder(MirsaPalette.accent.opacity(active ? 0.55 : 0.0), lineWidth: 2)
                .frame(width: max(geo.size.width, geo.size.height) * 0.55,
                       height: max(geo.size.width, geo.size.height) * 0.55)
                .scaleEffect(active ? 1.35 : 0.35)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
                .animation(.easeOut(duration: 0.45), value: active)
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Soft glass sheen that sweeps across a pressed button (Liquid Glass style).
struct MirsaSheen: View {
    let active: Bool
    @State private var phase: CGFloat = -1

    var body: some View {
        GeometryReader { geo in
            LinearGradient(colors: [.clear, Color.white.opacity(0.24), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
                .frame(width: geo.size.width * 0.55, height: geo.size.height)
                .offset(x: phase * geo.size.width * 1.8)
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: active) { _, on in
            guard on else { return }
            phase = -1
            withAnimation(.easeInOut(duration: 0.55)) { phase = 1 }
        }
    }
}

// MARK: - Press & reveal (long press lift + backdrop blur)

struct MirsaPressRevealModifier: ViewModifier {
    var cornerRadius: CGFloat = 26
    @AppStorage(MirsaMotionKeys.effects) private var effectsRaw = MirsaMotionEffects.defaultSet.encoded
    @AppStorage(MirsaMotionKeys.style) private var styleRaw = MirsaMotionStyle.default.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var lifting = false

    func body(content: Content) -> some View {
        let enabled = MirsaMotionEffects.has(MirsaMotionEffects.resolve(raw: effectsRaw), .pressReveal, reduceMotion: reduceMotion)
        let preset = MirsaMotionPlan.preset(style: MirsaMotionStyle.resolve(raw: styleRaw), reduceMotion: reduceMotion)
        let lifted = lifting && enabled
        content
            .scaleEffect(lifted ? CGFloat(preset.liftScale) : 1)
            .background {
                if lifted {
                    RoundedRectangle(cornerRadius: cornerRadius + 6, style: .continuous)
                        .fill(.ultraThinMaterial)
                        .padding(-8)
                        .transition(.opacity)
                }
            }
            .shadow(color: .black.opacity(lifted ? 0.28 : 0), radius: lifted ? 22 : 0, y: lifted ? 10 : 0)
            .animation(MirsaMotion.animation(for: .press, reduceMotion: reduceMotion), value: lifted)
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.35, maximumDistance: 80)
                    .updating($lifting) { value, state, _ in if value && enabled { state = true } }
            )
    }
}

// MARK: - Gyro parallax

/// Reads the device attitude at 30 Hz and publishes a clamped [-1, 1] offset.
/// Falls back to zero on Simulator / devices without device motion and when stopped.
final class MirsaParallaxObserver: ObservableObject {
    @Published var offset = MirsaMotionPoint.zero
    private let manager = CMMotionManager()
    private var running = false

    func setActive(_ active: Bool) {
        if active { start() } else { stop() }
    }

    private func start() {
        guard !running else { return }
        guard manager.isDeviceMotionAvailable else { offset = .zero; return }
        running = true
        manager.deviceMotionUpdateInterval = 1.0 / 30.0
        manager.startDeviceMotionUpdates(to: OperationQueue.main) { [weak self] motion, _ in
            guard let self, let motion else { return }
            self.offset = MirsaParallax.normalized(roll: motion.attitude.roll, pitch: motion.attitude.pitch)
        }
    }

    private func stop() {
        if running || manager.isDeviceMotionActive { manager.stopDeviceMotionUpdates() }
        running = false
        if offset != .zero { offset = .zero }
    }

    deinit { manager.stopDeviceMotionUpdates() }
}

struct MirsaParallaxModifier: ViewModifier {
    var depth: CGFloat = 8
    @AppStorage(MirsaMotionKeys.effects) private var effectsRaw = MirsaMotionEffects.defaultSet.encoded
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.mirsaTabActive) private var tabActive
    @StateObject private var observer = MirsaParallaxObserver()

    func body(content: Content) -> some View {
        let on = MirsaMotionEffects.has(MirsaMotionEffects.resolve(raw: effectsRaw), .gyroParallax, reduceMotion: reduceMotion)
            && scenePhase == .active && tabActive
        content
            .offset(x: CGFloat(observer.offset.x) * depth, y: CGFloat(observer.offset.y) * depth)
            .animation(MirsaMotion.animation(for: .select, reduceMotion: reduceMotion), value: observer.offset)
            .onAppear { observer.setActive(on) }
            .onDisappear { observer.setActive(false) }
            .onChange(of: on) { _, active in observer.setActive(active) }
    }
}

// MARK: - Ambient harbor (loading / install glow)

/// Subtle animated harbor gradient for active loading and install states. Renders
/// nothing unless «Ambient harbor» is on; pauses in the background, in Low Power Mode
/// and under Reduce Motion (showing a calm static gradient instead).
struct MirsaAmbientHarbor: View {
    var active: Bool = true
    @AppStorage(MirsaMotionKeys.effects) private var effectsRaw = MirsaMotionEffects.defaultSet.encoded
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.mirsaTabActive) private var tabActive
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    private var enabled: Bool { MirsaMotionEffects.resolve(raw: effectsRaw).contains(.ambientHarbor) }
    private var running: Bool {
        enabled && active && !reduceMotion && scenePhase == .active && tabActive && !lowPower && !MirsaUITestHarness.active
    }

    var body: some View {
        Group {
            if enabled {
                if running {
                    TimelineView(.animation(minimumInterval: lowPower ? 1.0 / 15 : 1.0 / 30, paused: !running)) { timeline in
                        Canvas { context, size in
                            Self.draw(context: &context, size: size, time: timeline.date.timeIntervalSinceReferenceDate)
                        }
                    }
                } else {
                    // Calm static fallback (Low Power Mode, Reduce Motion, inactive tab):
                    // a soft circular glow that fades to clear, never an opaque rectangular
                    // LinearGradient. Hosts crop it to a circle (BusyOverlay) or the icon shape.
                    RadialGradient(colors: [MirsaPalette.accent.opacity(0.30),
                                            MirsaPalette.accent2.opacity(0.16),
                                            .clear],
                                   center: .center, startRadius: 0, endRadius: 130)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }

    private static func draw(context: inout GraphicsContext, size: CGSize, time: Double) {
        let w = max(size.width, 1), h = max(size.height, 1)
        let colors: [Color] = [MirsaPalette.accent.opacity(0.42), MirsaPalette.accent2.opacity(0.34)]
        for index in 0..<2 {
            let phase = time * (index == 0 ? 0.45 : 0.35) + Double(index) * 2.1
            let cx = w * (0.5 + 0.28 * CGFloat(cos(phase)))
            let cy = h * (0.5 + 0.26 * CGFloat(sin(phase * 1.3)))
            let radius = min(w, h) * (0.72 + 0.08 * CGFloat(sin(phase)))
            let rect = CGRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: rect), with: .radialGradient(Gradient(colors: [colors[index], .clear]),
                                                                      center: CGPoint(x: cx, y: cy), startRadius: 0, endRadius: radius))
        }
    }
}

// MARK: - Card deck (layered cards + live shadow)

struct MirsaDeckCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 26
    @AppStorage(MirsaMotionKeys.style) private var styleRaw = MirsaMotionStyle.default.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let style = MirsaMotionStyle.resolve(raw: styleRaw)
        let preset = MirsaMotionPlan.preset(style: style, reduceMotion: reduceMotion)
        let layered = style == .deckPhysics && !reduceMotion
        content
            .background {
                if layered {
                    ZStack {
                        ForEach(0..<max(0, preset.deckLayers - 1), id: \.self) { index in
                            let step = CGFloat(index + 1)
                            RoundedRectangle(cornerRadius: max(cornerRadius - step * 1.5, 4), style: .continuous)
                                .fill(MirsaPalette.card.opacity(0.85 - 0.18 * step))
                                .scaleEffect(1 - step * 0.02)
                                .offset(y: step * 4)
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
            .shadow(color: .black.opacity(layered ? 0.24 * preset.deckShadow : 0), radius: layered ? 14 * preset.deckShadow : 0,
                    x: 0, y: layered ? 8 * preset.deckShadow : 0)
    }
}

// MARK: - Hero matched geometry

struct MirsaHeroMatchModifier: ViewModifier {
    let id: String
    let namespace: Namespace.ID
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.matchedGeometryEffect(id: id, in: namespace)
        } else {
            content
        }
    }
}

// MARK: - Progress → checkmark morph (living touch)

/// Circular progress ring that morphs into a green checkmark at completion.
struct MirsaProgressCheck: View {
    var progress: Double
    var diameter: CGFloat = 52
    @AppStorage(MirsaMotionKeys.effects) private var effectsRaw = MirsaMotionEffects.defaultSet.encoded
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var checked = false

    var body: some View {
        let done = MirsaMotionProgress.isComplete(progress)
        let trim = CGFloat(MirsaMotionProgress.ringTrim(progress))
        ZStack {
            Circle().stroke(MirsaPalette.textPrimary.opacity(0.16), lineWidth: diameter * 0.075)
            Circle()
                .trim(from: 0, to: done ? 1 : trim)
                .stroke(done ? MirsaPalette.success : MirsaPalette.accent,
                        style: StrokeStyle(lineWidth: diameter * 0.075, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if done {
                Image(systemName: "checkmark")
                    .font(.system(size: diameter * 0.36, weight: .bold))
                    .foregroundStyle(MirsaPalette.success)
                    .scaleEffect(checked || reduceMotion ? 1 : 0.2)
                    .opacity(checked || reduceMotion ? 1 : 0)
            }
        }
        .frame(width: diameter, height: diameter)
        .onAppear { checked = done || reduceMotion }
        .onChange(of: done) { _, isDone in
            if isDone { withAnimation(MirsaMotion.animation(for: .select, reduceMotion: reduceMotion)) { checked = true } }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Dynamic style: symbol bounce

/// Bounces an SF Symbol when `trigger` changes — only for the Dynamic style (or any
/// style whose preset enables `symbolBounce`), and never under Reduce Motion.
struct MirsaDynamicSymbol: ViewModifier {
    let trigger: Int
    @AppStorage(MirsaMotionKeys.style) private var styleRaw = MirsaMotionStyle.default.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    func body(content: Content) -> some View {
        if MirsaMotionStyle.resolve(raw: styleRaw).preset.symbolBounce && !reduceMotion {
            content.symbolEffect(.bounce, value: trigger)
        } else {
            content
        }
    }
}
