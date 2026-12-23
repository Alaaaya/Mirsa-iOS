import SwiftUI
import UIKit

/// Mirsa's look for the older Form/ScrollView screens: aurora background,
/// translucent rows, clear navigation bar, purple accent.
struct MirsaForm<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        Form { Group { content() }.listRowBackground(MirsaPalette.row) }
            .mirsaScreen()
    }
}

struct MirsaScroll<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        ScrollView { content() }
            .mirsaScreen()
    }
}

extension View {
    /// For plain Lists/Forms in sheets and pushed screens: hides the system grouped
    /// background (pure black in dark mode) and draws the page backdrop edge to edge.
    func mirsaListBackground() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(AuroraBackground().ignoresSafeArea())
    }

    func mirsaScreen() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(AuroraBackground().ignoresSafeArea())
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
            .tint(MirsaPalette.tint)
            .environment(\.defaultMinListRowHeight, 50)
            .preferredColorScheme(MirsaPalette.scheme)
    }
}

// MARK: - Themes (Settings › Theme): Classic or Liquid Glass

enum MirsaTheme: String, CaseIterable, Identifiable {
    case liquid, classic, skyGlass, pearl, onyx
    static let key = "mirsa.theme"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .liquid: return tr("Liquid Glass", "زجاج سائل")
        case .classic: return tr("Classic", "الكلاسيكي")
        case .skyGlass: return SourcesText.t("Sky Glass", "زجاج سماوي", "Himmelsglas", "شووشەی ئاسمانی", "Cama ezmanî")
        case .pearl: return SourcesText.t("Pearl", "لؤلؤي", "Perle", "مرواری", "Mirarî")
        case .onyx: return SourcesText.t("Royal Black", "أسود ملكي", "Königsschwarz", "ڕەشی شاهانە", "Reşa padîşahî")
        }
    }
    /// Stored value → theme. Unknown or missing values keep the current default (Liquid Glass).
    static func from(_ raw: String?) -> MirsaTheme { raw.flatMap(MirsaTheme.init(rawValue:)) ?? .liquid }
    /// The selected theme, read straight from the setting so every caller agrees.
    static var current: MirsaTheme { from(UserDefaults.standard.string(forKey: key)) }
    static var isLiquid: Bool { current == .liquid }
}

extension View {
    /// Every card in Mirsa goes through here: real glass with the Liquid Glass theme, solid with Classic.
    func appsGlass(cornerRadius: CGFloat = 24, tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(MirsaSolidCard(shape: RoundedRectangle(cornerRadius: MirsaRadius.snap(cornerRadius), style: .continuous),
                                tint: tint, elevation: cornerRadius >= 20 ? 1 : 0.6))
    }
    func appsGlassCapsule(tint: Color? = nil) -> some View {
        modifier(MirsaSolidCard(shape: Capsule(), tint: tint, elevation: 0.6))
    }
}

enum GlassShapeKind { case rect(cornerRadius: CGFloat), capsule }

/// Kept for source compatibility: renders the same solid card for both themes.
struct ThemedGlass: ViewModifier {
    let shape: GlassShapeKind
    let tint: Color?
    let interactive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        switch shape {
        case .rect(let r): content.appsGlass(cornerRadius: r, tint: tint, interactive: interactive)
        case .capsule: content.appsGlassCapsule(tint: tint)
        }
    }
}

/// Former glass look, now solid. Kept as a thin alias so older call sites keep compiling.
struct LiquidGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    let tint: Color?
    var depth: Double = 1
    func body(content: Content) -> some View {
        content.modifier(MirsaSolidCard(shape: shape, tint: tint, elevation: depth))
    }
}

/// Base #090A1E with violet, cyan and pink light and two floating orbs.
/// Sampled at window size and pinned to its origin, so every copy of the
/// page background (root, tab, picker strip, padded dock area) lines up pixel for
/// pixel and the app reads as one continuous backdrop from the status bar to the
/// home indicator.
struct LiquidBackground: View {
    var paused = false
    var body: some View {
        MirsaScreenAnchored { size in
            LiquidBackdrop(size: size, paused: paused)
        }
    }
}

private struct LiquidBackdrop: View {
    let size: CGSize
    let paused: Bool
    @Environment(\.mirsaTabActive) private var tabActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    /// Drift phases. Driven by Core Animation (repeat-forever springs on offsets), not a
    /// per-frame TimelineView: the old 15 fps timeline rebuilt and re-blurred both orbs on
    /// the main thread in every retained tab copy, which stuttered scrolling app-wide.
    @State private var drift = false
    private var animating: Bool { !paused && tabActive && !reduceMotion && scenePhase == .active }

    var body: some View {
        let w = size.width, h = size.height
        ZStack {
            Color(red: 9 / 255, green: 10 / 255, blue: 30 / 255)
            RadialGradient(colors: [Color(red: 139 / 255, green: 92 / 255, blue: 246 / 255).opacity(0.8), .clear],
                           center: UnitPoint(x: 0.88, y: 0.06), startRadius: 0, endRadius: 300)
            RadialGradient(colors: [Color(red: 34 / 255, green: 211 / 255, blue: 238 / 255).opacity(0.5), .clear],
                           center: UnitPoint(x: 0, y: 0.46), startRadius: 0, endRadius: 280)
            RadialGradient(colors: [Color(red: 236 / 255, green: 72 / 255, blue: 153 / 255).opacity(0.42), .clear],
                           center: UnitPoint(x: 1, y: 0.88), startRadius: 0, endRadius: 310)
            Circle()
                .fill(LinearGradient(colors: [Color(red: 52 / 255, green: 211 / 255, blue: 153 / 255),
                                              Color(red: 34 / 255, green: 211 / 255, blue: 238 / 255)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 190, height: 190)
                .opacity(0.55).blur(radius: 6)
                .position(x: w - 65, y: 245)
                .offset(x: drift ? 14 : -14)
                .animation(animating ? .easeInOut(duration: 15.7).repeatForever(autoreverses: true) : .default, value: drift)
                .offset(y: drift ? -18 : 18)
                .animation(animating ? .easeInOut(duration: 18.5).repeatForever(autoreverses: true) : .default, value: drift)
            Circle()
                .fill(LinearGradient(colors: [Color(red: 129 / 255, green: 140 / 255, blue: 248 / 255),
                                              Color(red: 192 / 255, green: 132 / 255, blue: 252 / 255)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 120, height: 120)
                .opacity(0.5).blur(radius: 4)
                .position(x: 100, y: min(h * 0.58, 490))
                .offset(x: drift ? -16 : 16)
                .animation(animating ? .easeInOut(duration: 20.9).repeatForever(autoreverses: true) : .default, value: drift)
                .offset(y: drift ? 20 : -20)
                .animation(animating ? .easeInOut(duration: 14.3).repeatForever(autoreverses: true) : .default, value: drift)
        }
        .frame(width: w, height: h)
        .onAppear { if animating { drift = true } }
        .onChange(of: animating) { _, on in
            // Stopping settles the orbs in place (a short default animation), restarting resumes the drift.
            drift = on
        }
    }
}

/// Geometry from this view's own window, including safe areas. Updates on rotation
/// and split-view resizing without consulting another scene or physical screen.
private struct MirsaBackdropFrameKey: EnvironmentKey {
    static let defaultValue: CGRect? = nil
}
extension EnvironmentValues {
    var mirsaBackdropFrame: CGRect? {
        get { self[MirsaBackdropFrameKey.self] }
        set { self[MirsaBackdropFrameKey.self] = newValue }
    }
}
/// False inside a retained but hidden tab of ContentView's custom tab host, so its
/// decorative animations (backdrop drift) stop instead of running off screen.
private struct MirsaTabActiveKey: EnvironmentKey {
    static let defaultValue: Bool = true
}
extension EnvironmentValues {
    var mirsaTabActive: Bool {
        get { self[MirsaTabActiveKey.self] }
        set { self[MirsaTabActiveKey.self] = newValue }
    }
}
/// Bottom room the floating dock needs, published by LiquidTabChrome to its tab.
/// SwiftUI `safeAreaPadding` does not reach scroll views hosted inside a UIKit
/// NavigationStack/NavigationView (Form/List), so their last rows slid under the dock.
private struct MirsaDockClearanceKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}
extension EnvironmentValues {
    var mirsaDockClearance: CGFloat {
        get { self[MirsaDockClearanceKey.self] }
        set { self[MirsaDockClearanceKey.self] = newValue }
    }
}
struct MirsaDockClearance: ViewModifier {
    @Environment(\.mirsaDockClearance) private var clearance
    func body(content: Content) -> some View {
        content.contentMargins(.bottom, clearance, for: .scrollContent)
    }
}
extension View {
    /// Apply to a Form/List/ScrollView inside a tab's NavigationStack so its last rows
    /// can scroll above the floating dock (no-op outside the tab host).
    func mirsaDockClearance() -> some View { modifier(MirsaDockClearance()) }
}
struct MirsaWindowBackdropHost: ViewModifier {
    func body(content: Content) -> some View {
        GeometryReader { geo in
            let local = geo.frame(in: .global)
            let safe = geo.safeAreaInsets
            let window = CGRect(x: local.minX - safe.leading, y: local.minY - safe.top,
                                width: local.width + safe.leading + safe.trailing,
                                height: local.height + safe.top + safe.bottom)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .environment(\.mirsaBackdropFrame, window)
        }
    }
}

/// Nested opaque page backdrops sample the same window coordinates as the root.
/// Standalone sheets fall back to their own geometry rather than another scene.
struct MirsaScreenAnchored<Content: View>: View {
    @Environment(\.mirsaBackdropFrame) private var window
    @ViewBuilder var content: (CGSize) -> Content
    var body: some View {
        GeometryReader { geo in
            let local = geo.frame(in: .global)
            let canvas = window ?? local
            content(canvas.size)
                .frame(width: canvas.width, height: canvas.height)
                .offset(x: canvas.minX - local.minX, y: canvas.minY - local.minY)
                .environment(\.layoutDirection, .leftToRight)
        }
        // Global canvas offsets are physical coordinates, even in an RTL Form.
        // Set this on the geometry host, not only its oversized child.
        .environment(\.layoutDirection, .leftToRight)
        .ignoresSafeArea()
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Floating glass tab bar (Liquid Glass theme)

struct LiquidTabItem: Identifiable {
    let tab: AppTab
    let title: String
    let icon: String
    var id: String { tab.rawValue }
}

struct LiquidTabBar: View {
    @Binding var selection: AppTab
    let items: [LiquidTabItem]
    var light = false
    @AppStorage(MirsaTheme.key) private var themeRaw = MirsaTheme.liquid.rawValue
    private var skin: MirsaTheme { MirsaTheme.from(themeRaw) }
    /// Pearl always draws the light dock; the other themes keep the caller's choice.
    private var isLight: Bool { light || skin == .pearl }
    @ObservedObject private var chatStore = ForgeChatStore.shared
    @ObservedObject private var chatLocal = ForgeChatLocal.shared
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var chatUnread: Int { chatLocal.unreadCount(chatStore.threads) }

    private func glow(for tab: AppTab) -> Color {
        switch skin {
        case .skyGlass: return MirsaSkinTokens.Sky.ice
        case .pearl: return MirsaSkinTokens.pearlTab(tab).fill
        case .onyx: return Color.white.opacity(0.55)
        default: break
        }
        switch tab {
        case .apps: return Color(red: 1, green: 0.52, blue: 0.24)
        case .sources: return Color(red: 0.28, green: 0.62, blue: 1)
        case .pairing: return Color(red: 0.72, green: 0.48, blue: 1)
        case .encrypted: return Color(red: 0.26, green: 0.84, blue: 0.68)
        case .personalHub: return Color(red: 1, green: 0.72, blue: 0.30)
        case .mirsaAI: return Color(red: 0.42, green: 0.80, blue: 1)
        case .walletCards, .passcodeThemes, .wallpapers: return .gray
        }
    }

    @ViewBuilder
    private func glass<S: InsettableShape>(_ shape: S) -> some View {
        switch skin {
        case .skyGlass:
            // Floating glass capsule: frosted material, white 14% → 8% body, top gloss,
            // bright top-left rim and a blue-tinted shadow.
            shape.fill(.ultraThinMaterial)
                .overlay(shape.fill(reduceTransparency ? MirsaSkinTokens.Sky.solidGlass.opacity(0.95)
                                                       : MirsaSkinTokens.Sky.deep.opacity(0.18)))
                .overlay(shape.fill(LinearGradient(colors: [Color.white.opacity(0.18), Color.white.opacity(0.06)],
                                                   startPoint: .top, endPoint: .bottom)))
                .overlay(shape.strokeBorder(LinearGradient(stops: [
                    .init(color: Color.white.opacity(0.75), location: 0),
                    .init(color: Color.white.opacity(0.14), location: 0.5),
                    .init(color: Color.white.opacity(0.42), location: 1),
                ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
                .shadow(color: MirsaSkinTokens.Sky.shadow.opacity(0.38), radius: 16, y: 8)
                .allowsHitTesting(false)
        case .onyx:
            // Floating black-glass capsule: rgba(26,26,29,.74) → rgba(8,8,9,.86) over the blur,
            // 1 pt white rim 14% at the top fading down, deep shadow.
            shape.fill(.ultraThinMaterial)
                .overlay(shape.fill(LinearGradient(colors: [Color(skinHex: 0x1A1A1D, opacity: reduceTransparency ? 1 : 0.74),
                                                            Color(skinHex: 0x080809, opacity: reduceTransparency ? 1 : 0.86)],
                                                   startPoint: .top, endPoint: .bottom)))
                .overlay(shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.22), Color.white.opacity(0.06), Color.white.opacity(0.08)],
                                                           startPoint: .top, endPoint: .bottom), lineWidth: 1))
                .shadow(color: Color.black.opacity(0.7), radius: 18, y: 8)
                .allowsHitTesting(false)
        case .pearl:
            shape.fill(.ultraThinMaterial)
                .overlay(shape.fill(Color.white.opacity(reduceTransparency ? 0.96 : 0.80)))
                .overlay(shape.strokeBorder(MirsaSkinTokens.Pearl.hairline, lineWidth: 1))
                .shadow(color: MirsaSkinTokens.Pearl.shadow.opacity(0.14), radius: 16, y: 7)
                .allowsHitTesting(false)
        default:
            legacyGlass(shape)
        }
    }

    private func legacyGlass<S: InsettableShape>(_ shape: S) -> some View {
        shape.fill(.ultraThinMaterial)
            // Keep light glass genuinely pale even over the window's dark aurora.
            // Appearance preferences alone cannot guarantee the sampled material tint.
            .overlay(shape.fill((light ? Color.white : Color.black).opacity(reduceTransparency ? 0.86 : (light ? 0.76 : 0.36))))
            .overlay(shape.strokeBorder((light ? Color.black : Color.white).opacity(light ? 0.08 : 0.18), lineWidth: 0.75))
            .shadow(color: .black.opacity(light ? 0.10 : 0.30), radius: 14, y: 7)
            .allowsHitTesting(false)
    }

    private func tabButton(_ item: LiquidTabItem) -> some View {
        let selected = selection == item.tab
        return Button {
            withAnimation(MirsaMotion.select) { selection = item.tab }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: item.icon)
                    .font(.system(size: 19, weight: selected ? .semibold : .regular))
                    .frame(height: 23)
                    .background {
                        Ellipse()
                            .fill(glow(for: item.tab).opacity(selected ? 0.8 : 0.18))
                            .frame(width: selected ? 29 : 21, height: 15)
                            .blur(radius: selected ? 10 : 9)
                            .offset(y: 3)
                    }
                    .overlay(alignment: .topTrailing) {
                        if item.tab == .mirsaAI {
                            ForgeChatUnreadDot(count: chatUnread).offset(x: 9, y: -5)
                        }
                    }
                Text(item.title)
                    .font(MirsaFont.tabLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .allowsTightening(true)
            }
            .foregroundStyle(itemColor(item.tab, selected: selected))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if selected && skin.isSkin {
                    selectionPill(item.tab)
                } else if selected {
                    if item.tab == .mirsaAI {
                        Circle()
                            .fill((light ? Color.black : Color.white).opacity(light ? 0.06 : 0.14))
                            .overlay(Circle().strokeBorder((light ? Color.black : Color.white).opacity(light ? 0.06 : 0.12), lineWidth: 0.5))
                    } else {
                        Capsule()
                            .fill((light ? Color.black : Color.white).opacity(light ? 0.06 : 0.14))
                            .overlay(Capsule().strokeBorder((light ? Color.black : Color.white).opacity(light ? 0.06 : 0.12), lineWidth: 0.5))
                    }
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.mirsaPress)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("main-tab-" + item.tab.rawValue)
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func itemColor(_ tab: AppTab, selected: Bool) -> Color {
        switch skin {
        case .skyGlass:
            return Color.white.opacity(selected ? 1 : 0.72)
        case .pearl:
            return selected ? MirsaSkinTokens.pearlTab(tab).ink : MirsaSkinTokens.Pearl.ink2
        case .onyx:
            return selected ? MirsaSkinTokens.Onyx.text : MirsaSkinTokens.Onyx.text3
        default:
            return light ? Color(sourcesRGB: 0x17132E).opacity(selected ? 1 : 0.6) : Color.white.opacity(selected ? 1 : 0.57)
        }
    }

    /// Selected item in the skins: a lit glass lozenge (Sky Glass) or the tab's pastel (Pearl).
    @ViewBuilder
    private func selectionPill(_ tab: AppTab) -> some View {
        let shape = RoundedRectangle(cornerRadius: tab == .mirsaAI ? 28 : 20, style: .continuous)
        switch skin {
        case .skyGlass:
            shape.fill(LinearGradient(colors: [Color.white.opacity(0.34), Color.white.opacity(0.14)],
                                      startPoint: .top, endPoint: .bottom))
                .overlay(shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.85), Color.white.opacity(0.20)],
                                                           startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
                .shadow(color: MirsaSkinTokens.Sky.ice.opacity(0.45), radius: 8)
        case .onyx:
            // Lit graphite pill with a 14×2 champagne underline.
            shape.fill(LinearGradient(colors: [Color(skinHex: 0x2A2A2D), Color(skinHex: 0x18181A)],
                                      startPoint: .top, endPoint: .bottom))
                .overlay(shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.22), Color.white.opacity(0.05)],
                                                           startPoint: .top, endPoint: .bottom), lineWidth: 1))
                .overlay(alignment: .bottom) {
                    Capsule().fill(MirsaSkinTokens.Onyx.champagne)
                        .frame(width: 14, height: 2)
                        .shadow(color: MirsaSkinTokens.Onyx.champagne.opacity(0.6), radius: 3)
                        .padding(.bottom, 3)
                }
        default:
            shape.fill(MirsaSkinTokens.pearlTab(tab).fill.opacity(0.55))
                .overlay(shape.strokeBorder(MirsaSkinTokens.pearlTab(tab).fill, lineWidth: 1))
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 1) {
                ForEach(items.filter { $0.tab != .mirsaAI }) { item in
                    tabButton(item)
                }
            }
            .padding(5)
            .frame(height: MirsaTabBarMetrics.height)
            .background { glass(Capsule()) }
            // Give the pill its own container so its identifier cannot replace child IDs.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("mirsa-main-tab-pill")

            if let ai = items.first(where: { $0.tab == .mirsaAI }) {
                tabButton(ai)
                    .padding(5)
                    .frame(width: MirsaTabBarMetrics.height, height: MirsaTabBarMetrics.height)
                    // No clipShape here: the glass and the selection fill are already
                    // circles, and clipping cut off the unread badge at the top edge.
                    .background { glass(Circle()) }
                    .contentShape(Circle())
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mirsa-tab-dock")
        .accessibilityValue(isLight ? "light" : "dark")
        .environment(\.colorScheme, isLight ? .light : .dark)
        // Preserve Mirsa's physical tab order in every language; Arabic/Sorani
        // labels keep their native text shaping without mirroring the icons.
        .environment(\.layoutDirection, .leftToRight)
        .padding(.horizontal, MirsaTabBarMetrics.sideInset)
        .padding(.bottom, MirsaTabBarMetrics.bottomGap)
    }
}

enum MirsaTabBarMetrics {
    static let height: CGFloat = 66
    static let bottomGap: CGFloat = 8
    /// Side margin of the floating dock, a little tighter than the page margin.
    static let sideInset: CGFloat = 14
    /// Space content must keep free so nothing hides behind the floating bar.
    static var clearance: CGFloat { height + bottomGap + 10 }
}
