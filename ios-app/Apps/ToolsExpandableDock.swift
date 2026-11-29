import SwiftUI

/// Shared state for the expandable Tools dock: whether the tools menu is open
/// and which tool is current. ToolsTab owns its section through this object,
/// so the dock card, the menu checkmark and the page always agree.
@MainActor final class MirsaToolsDockState: ObservableObject {
    static let shared = MirsaToolsDockState()
    /// The tools menu above the bar is open.
    @Published var isOpen = false
    /// The tool the Tools page currently shows (default: pairing).
    @Published var section: ToolsTab.Section = .pairing
}

/// Native SwiftUI adaptation of rit3zh's expandable bottom tabs.
///
/// ONE capsule bar. Tapping the Tools tab morphs the bar itself: the labels
/// under the tabs fade out, the other tabs shrink to small icon-only circles
/// on the left, and the right side grows into a wide Tools card (tools icon,
/// "الأدوات", current tool name below). At the same moment a rounded menu
/// springs up from the bar above its right side with the five tools; choosing
/// one highlights its row, the menu shrinks back down and dissolves into the
/// bar, the bar returns to its full shape with labels, and the tool opens
/// in place on the Tools tab. No new capsule is layered on top of the bar.
struct ToolsExpandableDock: View {
    @Binding var selection: AppTab
    let items: [LiquidTabItem]
    var light = false
    var bottomGap: CGFloat = MirsaTabBarMetrics.bottomGap

    @ObservedObject private var toolsState = MirsaToolsDockState.shared
    @ObservedObject private var chatStore = ForgeChatStore.shared
    @ObservedObject private var chatLocal = ForgeChatLocal.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Namespace private var ns
    @State private var highlighted: ToolsTab.Section?

    private var isOpen: Bool { toolsState.isOpen }
    private var toolsItem: LiquidTabItem? { items.first { $0.tab == .pairing } }
    private var otherItems: [LiquidTabItem] { items.filter { $0.tab != .pairing } }
    /// Menu order, as specified: Store, Tweaks, Tendies, Device, Pairing.
    private var menuSections: [ToolsTab.Section] { [.store, .tweaks, .wallpapers, .device, .pairing] }
    private var chatUnread: Int { chatLocal.unreadCount(chatStore.threads) }

    /// rit3zh BAR_SPRING (stiffness 260, damping 20, mass 0.9).
    private var barSpring: Animation? { reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.70) }
    /// rit3zh MENU_OPEN_SPRING (stiffness 140, damping 15, mass 0.6).
    private var menuOpenSpring: Animation? { reduceMotion ? nil : .spring(response: 0.41, dampingFraction: 0.82) }
    /// rit3zh MENU_CLOSE_SPRING (stiffness 150, damping 22, mass 0.6) — overdamped, settles without bounce.
    private var menuCloseSpring: Animation? { reduceMotion ? nil : .spring(response: 0.40, dampingFraction: 1.0) }

    private var ink: Color { light ? Color(sourcesRGB: 0x17132E) : .white }
    private var secondaryInk: Color { light ? Color(sourcesRGB: 0x17132E).opacity(0.62) : .white.opacity(0.62) }

    private func glow(for tab: AppTab) -> Color {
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

    /// Same glass recipe as the floating tab bar (ultra-thin material + tint
    /// + hairline rim + shadow), pale on the light Sources theme.
    private func dockGlass<S: InsettableShape>(_ shape: S) -> some View {
        shape.fill(.ultraThinMaterial)
            .overlay(shape.fill((light ? Color.white : Color.black).opacity(reduceTransparency ? 0.86 : (light ? 0.76 : 0.36))))
            .overlay(shape.strokeBorder((light ? Color.black : Color.white).opacity(light ? 0.08 : 0.18), lineWidth: 0.75))
            .shadow(color: .black.opacity(light ? 0.10 : 0.30), radius: 14, y: 7)
            .allowsHitTesting(false)
    }

    /// Same titles as the Tools page picker, so the card and the menu never disagree with it.
    private func toolTitle(_ section: ToolsTab.Section) -> String {
        switch section {
        case .device: return MirsaTr.german(tr("Device", "الجهاز"))
        case .wallpapers: return TendiesSection.name
        case .tweaks: return tr("Tweaks", "التويكس", ckb: "تویکەکان", kmr: "Tweak")
        case .store: return ToolsStoreText.tab
        case .pairing: return L.t("tools.\(section.rawValue)")
        }
    }

    private func toolTint(_ section: ToolsTab.Section) -> Color {
        switch section {
        case .store: return .orange
        case .tweaks: return .purple
        case .wallpapers: return .pink
        case .device: return .blue
        case .pairing: return .indigo
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            // Tap outside the menu and the bar closes with the same motion.
            // Absent while closed, so page taps pass through untouched.
            if isOpen {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { closeMenu() }
            }
            VStack(spacing: 12) {
                Spacer(minLength: 0)
                if isOpen { menu }
                bar
            }
            .padding(.horizontal, MirsaTabBarMetrics.sideInset)
            .padding(.bottom, bottomGap)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mirsa-tab-dock")
        .environment(\.colorScheme, light ? .light : .dark)
        .environment(\.layoutDirection, .leftToRight)
    }

    // MARK: - Bar

    /// Closed: the tabs in their physical order. Open: the other tabs first
    /// (they compress to the left), the Tools slot last so it grows into the
    /// wide card on the right. Stable identities let SwiftUI animate the move.
    private var displayedItems: [LiquidTabItem] {
        guard isOpen, let tools = toolsItem else { return items }
        return otherItems + [tools]
    }

    private var bar: some View {
        HStack(spacing: isOpen ? 6 : 1) {
            ForEach(displayedItems) { item in
                if item.tab == .pairing {
                    toolsSlot(item)
                } else {
                    tabButton(item)
                }
            }
        }
        .padding(5)
        .frame(height: MirsaTabBarMetrics.height)
        .background { dockGlass(Capsule()) }
        .animation(barSpring, value: isOpen)
    }

    private func glowEllipse(for tab: AppTab, selected: Bool) -> some View {
        Ellipse()
            .fill(glow(for: tab).opacity(selected ? 0.8 : 0.18))
            .frame(width: selected ? 29 : 21, height: 15)
            .blur(radius: selected ? 10 : 9)
            .offset(y: 3)
    }

    private func selectedFill(capsule: Bool) -> some View {
        Group {
            if capsule {
                Capsule()
                    .fill((light ? Color.black : Color.white).opacity(light ? 0.06 : 0.14))
                    .overlay(Capsule().strokeBorder((light ? Color.black : Color.white).opacity(light ? 0.06 : 0.12), lineWidth: 0.5))
            } else {
                Circle()
                    .fill((light ? Color.black : Color.white).opacity(light ? 0.06 : 0.14))
                    .overlay(Circle().strokeBorder((light ? Color.black : Color.white).opacity(light ? 0.06 : 0.12), lineWidth: 0.5))
            }
        }
    }

    private func tabButton(_ item: LiquidTabItem) -> some View {
        let selected = selection == item.tab
        return Button {
            if isOpen {
                // A compressed tab navigates and closes the menu.
                withAnimation(menuCloseSpring) {
                    selection = item.tab
                    toolsState.isOpen = false
                }
            } else {
                withAnimation(MirsaMotion.select) { selection = item.tab }
            }
        } label: {
            if isOpen {
                ZStack {
                    if selected { selectedFill(capsule: false) }
                    Image(systemName: item.icon)
                        .font(.system(size: 18, weight: selected ? .semibold : .regular))
                        .foregroundStyle(ink.opacity(selected ? 1 : 0.57))
                        .background { glowEllipse(for: item.tab, selected: selected) }
                        .overlay(alignment: .topTrailing) {
                            if item.tab == .mirsaAI {
                                ForgeChatUnreadDot(count: chatUnread).offset(x: 9, y: -5)
                            }
                        }
                }
                .frame(width: 36, height: 36)
                .contentShape(Circle())
            } else {
                VStack(spacing: 3) {
                    Image(systemName: item.icon)
                        .font(.system(size: 19, weight: selected ? .semibold : .regular))
                        .frame(height: 23)
                        .background { glowEllipse(for: item.tab, selected: selected) }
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
                .foregroundStyle(light ? Color(sourcesRGB: 0x17132E).opacity(selected ? 1 : 0.6) : Color.white.opacity(selected ? 1 : 0.57))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    if selected { selectedFill(capsule: item.tab != .mirsaAI) }
                }
                .contentShape(Capsule())
            }
        }
        .frame(maxWidth: isOpen ? 36 : .infinity, maxHeight: .infinity)
        .buttonStyle(.mirsaPress)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("main-tab-" + item.tab.rawValue)
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The Tools slot: a normal labeled tab when closed, the wide card when
    /// open. The icon flies between the two with a matched geometry effect,
    /// so the card reads as the same bar growing from the right.
    private func toolsSlot(_ item: LiquidTabItem) -> some View {
        let selected = selection == item.tab
        return Button {
            if isOpen { closeMenu() } else { openMenu() }
        } label: {
            if isOpen {
                HStack(spacing: 8) {
                    Image(systemName: item.icon)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(MirsaPalette.accentGradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .matchedGeometryEffect(id: "toolsIcon", in: ns)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(ink)
                        Text(toolTitle(toolsState.section))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(secondaryInk)
                    }
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
            } else {
                VStack(spacing: 3) {
                    Image(systemName: item.icon)
                        .font(.system(size: 19, weight: selected ? .semibold : .regular))
                        .frame(height: 23)
                        .background { glowEllipse(for: item.tab, selected: selected) }
                        .matchedGeometryEffect(id: "toolsIcon", in: ns)
                    Text(item.title)
                        .font(MirsaFont.tabLabel)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .allowsTightening(true)
                }
                .foregroundStyle(light ? Color(sourcesRGB: 0x17132E).opacity(selected ? 1 : 0.6) : Color.white.opacity(selected ? 1 : 0.57))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    if selected { selectedFill(capsule: true) }
                }
                .contentShape(Capsule())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .buttonStyle(.mirsaPress)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("main-tab-" + item.tab.rawValue)
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - Menu

    /// Rounded menu above the bar's right side. It scales up from its bottom
    /// edge — out of the bar itself — and shrinks back down into the bar.
    private var menu: some View {
        VStack(spacing: 0) {
            ForEach(menuSections) { section in
                menuRow(section)
            }
        }
        .padding(6)
        .frame(width: 228)
        .background { dockGlass(RoundedRectangle(cornerRadius: 26, style: .continuous)) }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .transition(.asymmetric(
            insertion: .scale(scale: 0.92, anchor: .bottom).combined(with: .opacity).combined(with: .offset(y: 10)),
            removal: .scale(scale: 0.9, anchor: .bottom).combined(with: .opacity).combined(with: .offset(y: 14))
        ))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tools-menu")
    }

    private func menuRow(_ section: ToolsTab.Section) -> some View {
        Button { choose(section) } label: {
            HStack(spacing: 12) {
                Image(systemName: section.icon)
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .background(toolTint(section).opacity(0.16), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .foregroundStyle(toolTint(section))
                Text(toolTitle(section))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(ink)
                    .lineLimit(1)
                Spacer()
                if section == toolsState.section {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(MirsaPalette.accent)
                        .accessibilityIdentifier("tools-menu-check")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 44)
            .background {
                if highlighted == section {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(MirsaPalette.accentGradient).opacity(0.9)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("tools-menu-" + section.rawValue)
        .accessibilityLabel(toolTitle(section))
    }

    // MARK: - Actions

    private func openMenu() {
        withAnimation(menuOpenSpring) { toolsState.isOpen = true }
    }

    private func closeMenu() {
        guard toolsState.isOpen else { return }
        withAnimation(menuCloseSpring) {
            toolsState.isOpen = false
            highlighted = nil
        }
    }

    /// The row colors now; the menu then shrinks down and dissolves into the
    /// bar while the bar returns to its full shape and the tool opens in
    /// place on the Tools tab — no sheet, no extra tab bar.
    private func choose(_ section: ToolsTab.Section) {
        withAnimation(MirsaMotion.select) { highlighted = section }
        withAnimation(menuCloseSpring) {
            toolsState.section = section
            selection = .pairing
            toolsState.isOpen = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if highlighted == section { highlighted = nil }
        }
    }
}
