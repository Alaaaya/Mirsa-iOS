import SwiftUI

/// Published by the dock so floating page controls (the Apps + button) can move
/// above an expanded card instead of colliding with it.
@MainActor
final class MirsaDockState: ObservableObject {
    static let shared = MirsaDockState()
    @Published var expansionHeight: CGFloat = 0
    @Published var isExpanded = false
    /// Classic App Store style: the main dock is folded away and the store bar
    /// takes the middle slot of one unified bottom row (restore circle, store
    /// bar, Mirsa AI circle — see ClassicStoreFoldedRow). Owned by the Classic
    /// store tab while it is the selected tab; false everywhere else.
    @Published var classicStoreFolded = false
    /// Optional iPhone Home Screen mode inside AppsTab: folds the main tab bar
    /// so the home screen shows ONE authentic glass dock + AI circle instead of two stacked bars.
    @Published var iPhoneHomeActive = false
}

extension Notification.Name {
    /// Carries one of the dock action ids as `object`. Tabs that own the action listen.
    static let mirsaDockAction = Notification.Name("mirsa.dock.action")
    static let mirsaDockDismiss = Notification.Name("mirsa.dock.dismiss")
}

/// Native adaptation of rit3zh's expandable bottom tabs: ONE continuous glass
/// surface. Tapping or holding the active tab grows a contextual card out of the
/// bar itself; the six tabs stay crisp, in place and in physical order.
struct ExpandableGlassDock: View {
    @Binding var selection: AppTab
    let items: [LiquidTabItem]
    var light = false
    private var expanded: Bool { dockState.isExpanded }
    @State private var lastHold = Date.distantPast
    @ObservedObject private var dockState = MirsaDockState.shared
    @AppStorage(StoreStyle.key) private var storeStyle = StoreStyle.fallback.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Shared glass identity space for the bar and the AI circle (one container).
    @Namespace private var dockGlass
    /// The bar itself holds the five non-AI tabs; Mirsa AI is its own circular
    /// button beside the bar (right side), with the unread badge.
    private var barItems: [LiquidTabItem] { items.filter { $0.tab != .mirsaAI } }
    private var aiItem: LiquidTabItem? { items.first { $0.tab == .mirsaAI } }

    /// Light chrome follows the active theme too, not only the Sources backdrop:
    /// on the Apps tab `light` is always false, which left the expanded card and
    /// the AI circle white-on-white on the light themes.
    private var lightChrome: Bool { light || MirsaTheme.current.isLight }
    private var ink: Color { lightChrome ? Color(sourcesRGB: 0x17132E) : .white }
    private var actions: [DockAction] { DockAction.actions(for: selection) }
    private var current: LiquidTabItem? { items.first { $0.tab == selection } }
    private var spring: Animation? {
        MirsaMotion.resolve(MirsaMotion.dockExpand, reduceMotion: reduceMotion)
    }
    private func setExpanded(_ value: Bool) {
        guard value == false || !actions.isEmpty else { return }
        withAnimation(spring) { dockState.isExpanded = value }
        if !value { dockState.expansionHeight = 0 }
    }
    private func run(_ action: DockAction) {
        setExpanded(false)
        if action.id == "encrypted-downloads" {
            NotificationCenter.default.post(name: Notification.Name("mirsa.store.wishlist.open"), object: nil)
        } else {
            NotificationCenter.default.post(name: .mirsaDockAction, object: action.id)
        }
    }

    var body: some View {
        // Keep the dock intrinsically sized. A flexible full-screen dismissal
        // sibling here stretches the SwiftUI accessibility host to the viewport,
        // so mirsa-tab-dock incorrectly starts at the top safe area when open.
        // ContentView owns the separate page-sized dismissal plane instead.
        // The bar itself holds the five non-AI tabs; Mirsa AI is its own
        // circular button beside the bar on the right, with the unread badge.
        HStack(alignment: .bottom, spacing: 10) {
            VStack(spacing: 0) {
                if expanded && !actions.isEmpty {
                    card
                        .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)))
                }
                LiquidTabBar(selection: $selection, items: barItems, light: light, embedded: true,
                             onReselect: {
                                 // Classic App Store style: re-tapping its tab folds the dock
                                 // away again and the store bar takes the middle slot (see
                                 // ClassicStoreFoldedRow). Downloads stays reachable there,
                                 // so the expandable card does not open for this tab.
                                 if selection == .encrypted && StoreStyle.from(storeStyle) == .classic {
                                     withAnimation(MirsaMotion.resolve(MirsaMotion.select, reduceMotion: reduceMotion)) { dockState.classicStoreFolded = true }
                                     return
                                 }
                                 // The press that ends a hold must not toggle it shut again.
                                 guard Date().timeIntervalSince(lastHold) > 0.8 else { return }
                                 setExpanded(!expanded)
                             },
                             onHold: { lastHold = Date(); setExpanded(true) })
                    // A recognised vertical drag cancels the child tab tap.
                    .highPriorityGesture(DragGesture(minimumDistance: 16).onEnded { value in
                        guard abs(value.translation.height) > abs(value.translation.width) else { return }
                        if value.translation.height < -28 { setExpanded(true) }
                        else if value.translation.height > 28 { setExpanded(false) }
                    })
            }
            // Apply glass to the control itself, not an inert background layer.
            .modifier(MirsaDockGlass(shape: RoundedRectangle(cornerRadius: expanded ? 30 : 33, style: .continuous), light: light,
                                     glassID: "mirsa-dock-bar", glassNamespace: dockGlass))
            if let ai = aiItem {
                MirsaAICircleButton(selection: $selection, item: ai, light: light, glassNamespace: dockGlass)
            }
        }
        .modifier(MirsaDockGlassContainer())
        .padding(.horizontal, MirsaTabBarMetrics.sideInset)
        .padding(.bottom, MirsaTabBarMetrics.bottomGap)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(ink)
        .environment(\.colorScheme, lightChrome ? .light : .dark)
        .environment(\.layoutDirection, .leftToRight)
        .onReceive(NotificationCenter.default.publisher(for: .mirsaDockDismiss)) { _ in setExpanded(false) }
        .onChange(of: selection) { _, _ in setExpanded(false) }
        // Own the escape action on the whole dock, not on the first exposed
        // child. Otherwise SwiftUI promotes the expanded card to the enclosing
        // dock's accessibility frame, which includes the tab row below it.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mirsa-expandable-dock")
        .accessibilityAction(.escape) { setExpanded(false) }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(current?.title ?? "")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ink.opacity(0.62))
                .padding(.horizontal, 6)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                ForEach(actions) { action in
                    Button { run(action) } label: {
                        VStack(spacing: 7) {
                            Image(systemName: action.icon)
                                .font(.system(size: 20, weight: .medium))
                                .frame(height: 24)
                            Text(action.title)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(2).multilineTextAlignment(.center)
                                .minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth: .infinity, minHeight: 74)
                        .padding(.horizontal, 4)
                        .background(ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }
                    .buttonStyle(.mirsaPress)
                    .accessibilityIdentifier("dock-action-" + action.id)
                }
            }
        }
        .padding(.top, 14).padding(.horizontal, 12).padding(.bottom, 6)
        .environment(\.layoutDirection, (L.lang == .arabic || L.lang == .sorani) ? .rightToLeft : .leftToRight)
        .background {
            GeometryReader { geo in
                Color.clear
                    .onAppear { dockState.expansionHeight = geo.size.height + 8 }
                    .onChange(of: geo.size.height) { _, h in dockState.expansionHeight = h + 8 }
            }
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dock-expanded-card")
    }
}

/// Mirsa AI as its own circular button beside the bar (right side), with the
/// unread badge — the one addition on top of the 7bb3594 layout. Shared by the
/// main dock and the Classic store's folded row, so both render the same
/// button. Visuals mirror LiquidTabBar.tabButton's AI rendering exactly (same
/// icon, glow, badge offset, label, Circle selection fill, Circle glass).
struct MirsaAICircleButton: View {
    @Binding var selection: AppTab
    let item: LiquidTabItem
    var light = false
    /// The dock's glass namespace, when hosted in its GlassEffectContainer.
    var glassNamespace: Namespace.ID? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Light chrome also on the light themes, so the Mirsa AI icon is never a
    /// blank white circle on a white glass pill when `light` is false.
    private var lightChrome: Bool { light || MirsaTheme.current.isLight }

    var body: some View {
        let selected = selection == item.tab
        return Button {
            withAnimation(MirsaMotion.resolved(MirsaMotion.select, reduceMotion: reduceMotion)) { selection = item.tab }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: item.icon)
                    .font(.system(size: 19, weight: selected ? .semibold : .regular))
                    .frame(height: 23)
                    .background {
                        if #available(iOS 26.0, *) {
                            // Native glass reflects the content behind the icon.
                        } else {
                            Ellipse()
                                .fill(Color(red: 0.42, green: 0.80, blue: 1).opacity(selected ? 0.8 : 0.18))
                                .frame(width: selected ? 29 : 21, height: 15)
                                .blur(radius: selected ? 10 : 9)
                                .offset(y: 3)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        MirsaAIChatUnreadBadge().offset(x: 9, y: -5)
                    }
                Text(item.title)
                    .font(MirsaFont.tabLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .allowsTightening(true)
            }
            .foregroundStyle(lightChrome ? Color(sourcesRGB: 0x17132E).opacity(selected ? 1 : 0.72) : Color.white.opacity(selected ? 1 : 0.76))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if #available(iOS 26.0, *) {
                    // The native circular surface below supplies the selection.
                } else if selected {
                    Circle()
                        .fill((lightChrome ? Color.black : Color.white).opacity(lightChrome ? 0.06 : 0.14))
                        .overlay(Circle().strokeBorder((lightChrome ? Color.black : Color.white).opacity(lightChrome ? 0.06 : 0.12), lineWidth: 0.5))
                }
            }
            .contentShape(Circle())
        }
        .padding(5)
        .frame(width: MirsaTabBarMetrics.height, height: MirsaTabBarMetrics.height)
        // No clipShape here: the glass and the selection fill are already
        // circles, and clipping cut off the unread badge at the top edge.
        .modifier(MirsaDockGlass(shape: Circle(), light: lightChrome,
                                 glassID: glassNamespace == nil ? nil : "mirsa-dock-ai", glassNamespace: glassNamespace))
        .buttonStyle(.mirsaPress)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("main-tab-" + item.tab.rawValue)
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A real, existing action of the selected tab. Tabs without one do not expand.
struct DockAction: Identifiable {
    let id: String
    let icon: String
    let title: String

    @MainActor static func actions(for tab: AppTab) -> [DockAction] {
        switch tab {
        case .apps:
            return [
                DockAction(id: "apps-calculator", icon: "plus.forwardslash.minus",
                           title: tr5("Calculator", "آلة حاسبة", de: "Taschenrechner", ckb: "ژمێرەر", kmr: "Hesêbker")),
                DockAction(id: "apps-files", icon: "folder",
                           title: tr5("From Files", "من الملفات", de: "Aus Dateien", ckb: "لە فایلەکانەوە", kmr: "Ji Pelan")),
                DockAction(id: "apps-link", icon: "link",
                           title: tr5("From link", "من رابط", de: "Per Link", ckb: "لە بەستەرەوە", kmr: "Ji lînkê")),
            ]
        case .sources:
            return [
                DockAction(id: "sources-add", icon: "plus",
                           title: tr5("Add source", "أضف سورس", de: "Quelle hinzufügen", ckb: "سەرچاوە زیاد بکە", kmr: "Çavkaniyê lê zêde bike")),
                DockAction(id: "sources-search", icon: "magnifyingglass",
                           title: tr5("Search", "بحث", de: "Suchen", ckb: "گەڕان", kmr: "Lêgerîn")),
            ]
        case .encrypted:
            return [
                DockAction(id: "encrypted-downloads", icon: "arrow.down.circle",
                           title: tr5("Downloads", "التنزيلات", de: "Downloads", ckb: "داگرتنەکان", kmr: "Daxistin")),
            ]
        default:
            return []
        }
    }
}

/// Share one native sampling region for the dock and its separate AI circle.
struct MirsaDockGlassContainer: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 0) { content }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// iOS 26 handles accessibility transparency in the native material itself.
/// The previous material treatment exists only on older systems.
struct MirsaDockGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    let light: Bool
    /// Optional identity inside the enclosing GlassEffectContainer, so the bar and
    /// the AI circle morph into / out of each other (e.g. when the Classic store
    /// folds the dock) instead of popping.
    var glassID: String? = nil
    var glassNamespace: Namespace.ID? = nil
    @Environment(\.accessibilityReduceTransparency) private var solid
    @AppStorage(MirsaTheme.key) private var themeRaw = MirsaTheme.liquid.rawValue
    func body(content: Content) -> some View {
        if MirsaTheme.from(themeRaw).isSkin {
            // Sky Glass, Pearl, Royal Black and Vibrant draw their own dock surface (no native glass).
            content.background { MirsaSkinDockSurface(shape: shape, skin: MirsaTheme.from(themeRaw), reduceTransparency: solid) }
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                if let glassID, let glassNamespace {
                    content
                        .glassEffect(.regular.interactive(), in: shape)
                        .glassEffectID(glassID, in: glassNamespace)
                } else {
                    content.glassEffect(.regular.interactive(), in: shape)
                }
            } else {
                legacyGlass(content)
            }
            #else
            legacyGlass(content)
            #endif
        }
    }
    private func legacyGlass(_ content: Content) -> some View {
        content.background {
            shape.fill(.ultraThinMaterial)
                .overlay(shape.fill((light ? Color.white : Color.black).opacity(solid ? 0.94 : (light ? 0.76 : 0.36))))
                .overlay(shape.strokeBorder((light ? Color.black : Color.white).opacity(light ? 0.08 : 0.18), lineWidth: 0.75))
                .shadow(color: .black.opacity(light ? 0.10 : 0.30), radius: 14, y: 7)
                .allowsHitTesting(false)
        }
    }
}


/// The dock surface of the Hark themes. Same shapes and colours as the Hark build.
struct MirsaSkinDockSurface<S: InsettableShape>: View {
    let shape: S
    let skin: MirsaTheme
    let reduceTransparency: Bool
    var body: some View {
        switch skin {
        case .skyGlass:
            // Respect Reduce Transparency (skip live material blur when solid glass is requested).
            Group {
                if reduceTransparency {
                    shape.fill(MirsaSkinTokens.Sky.solidGlass.opacity(0.96))
                } else {
                    shape.fill(.ultraThinMaterial)
                        .overlay(shape.fill(MirsaSkinTokens.Sky.deep.opacity(0.18)))
                }
            }
                .overlay(shape.fill(LinearGradient(colors: [Color.white.opacity(0.18), Color.white.opacity(0.06)],
                                                   startPoint: .top, endPoint: .bottom)))
                .overlay(shape.strokeBorder(LinearGradient(stops: [
                    .init(color: Color.white.opacity(0.75), location: 0),
                    .init(color: Color.white.opacity(0.14), location: 0.5),
                    .init(color: Color.white.opacity(0.42), location: 1),
                ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
                .shadow(color: MirsaSkinTokens.Sky.shadow.opacity(0.32), radius: 12, y: 6)
                .allowsHitTesting(false)
        case .onyx:
            // Black glass capsule with a faint white rim; solid fill when Reduce Transparency is on.
            Group {
                if reduceTransparency {
                    shape.fill(LinearGradient(colors: [Color(skinHex: 0x1A1A1D), Color(skinHex: 0x080809)],
                                              startPoint: .top, endPoint: .bottom))
                } else {
                    shape.fill(.ultraThinMaterial)
                        .overlay(shape.fill(LinearGradient(colors: [Color(skinHex: 0x1A1A1D, opacity: 0.74),
                                                                    Color(skinHex: 0x080809, opacity: 0.86)],
                                                           startPoint: .top, endPoint: .bottom)))
                }
            }
                .overlay(shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.22), Color.white.opacity(0.06), Color.white.opacity(0.08)],
                                                           startPoint: .top, endPoint: .bottom), lineWidth: 1))
                .shadow(color: Color.black.opacity(0.45), radius: 10, y: 5)
                .allowsHitTesting(false)
        case .vibrant:
            // Solid white floating pill dock with zero live blur and a soft violet shadow.
            shape.fill(reduceTransparency ? Color.white : Color.white.opacity(0.95))
                .overlay(shape.strokeBorder(MirsaSkinTokens.Vibrant.rim, lineWidth: 1))
                .shadow(color: MirsaSkinTokens.Vibrant.shadow.opacity(0.18), radius: 10, y: 5)
                .allowsHitTesting(false)
        case .porcelainGold, .arcticGlass, .obsidianInk, .sagePaper, .warmCopper:
            if let newSkin = MirsaNewSkin.of(skin) {
                MirsaNewSkinDock(shape: shape, skin: newSkin, reduceTransparency: reduceTransparency)
            } else {
                // Safe fallback: a missing Wave 1 token row still draws a solid dock, never an empty one.
                Group {
                    if reduceTransparency {
                        shape.fill(Color.white.opacity(0.98))
                    } else {
                        shape.fill(.ultraThinMaterial)
                            .overlay(shape.fill(Color.white.opacity(0.80)))
                    }
                }
                    .overlay(shape.strokeBorder(MirsaSkinTokens.Pearl.hairline, lineWidth: 1))
                    .shadow(color: MirsaSkinTokens.Pearl.shadow.opacity(0.12), radius: 12, y: 6)
                    .allowsHitTesting(false)
            }
        default:
            Group {
                if reduceTransparency {
                    shape.fill(Color.white.opacity(0.98))
                } else {
                    shape.fill(.ultraThinMaterial)
                        .overlay(shape.fill(Color.white.opacity(0.80)))
                }
            }
                .overlay(shape.strokeBorder(MirsaSkinTokens.Pearl.hairline, lineWidth: 1))
                .shadow(color: MirsaSkinTokens.Pearl.shadow.opacity(0.12), radius: 12, y: 6)
                .allowsHitTesting(false)
        }
    }
}
