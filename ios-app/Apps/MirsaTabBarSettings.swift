import SwiftUI

// MARK: - #61: Navigation bar settings (launch page, order, hide, icons)
//
// The tab-bar configuration the user edits in Settings. The tab bar itself
// reads it ONCE at launch (AppViewModel.tabBarConfig) — edits apply on the
// next launch, never live. Mirsa AI is a separate circular action, not a tab. Certificate lives
// inside Apps settings. Both remain launch options.

struct MirsaTabBarConfig: Codable, Equatable {
    static let key = "mirsa.tabbar.config"

    /// Bar-tab rawValues in display order.
    var order: [String]
    /// Hidden bar-tab rawValues. The first tab in `order` can never be hidden.
    var hidden: Set<String>
    /// Custom SF Symbol per bar-tab rawValue (absent = the tab's default icon).
    var icons: [String: String]
    /// Launch page rawValue (any of the six pages, AI included).
    var launchTab: String

    static var `default`: MirsaTabBarConfig {
        MirsaTabBarConfig(
            order: [AppTab.apps.rawValue, AppTab.sources.rawValue, AppTab.pairing.rawValue,
                    AppTab.encrypted.rawValue],
            hidden: [],
            icons: [:],
            launchTab: AppTab.apps.rawValue
        )
    }

    /// The four primary bar tabs in their default order (no user overrides).
    static func defaultBarTabs() -> [LiquidTabItem] {
        LiquidTabItem.mainTabs.filter { $0.tab != .mirsaAI && $0.tab != .personalHub }
    }

    static func load() -> MirsaTabBarConfig {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode(MirsaTabBarConfig.self, from: data) else { return .default }
        return decoded
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }

    /// The four primary bar tabs in the user's order, visible only, with custom icons.
    func barTabs() -> [LiquidTabItem] {
        let defaults = Self.defaultBarTabs()
        let byRaw = Dictionary(uniqueKeysWithValues: defaults.map { ($0.tab.rawValue, $0) })
        // Saved order first, then any tab the saved order does not know
        // (e.g. a tab added later) appended in default order.
        var seen = Set<AppTab>()
        var ordered = order.compactMap { byRaw[$0] }.filter { seen.insert($0.tab).inserted }
        for item in defaults where !order.contains(item.tab.rawValue) { ordered.append(item) }
        let visible = ordered.filter { !hidden.contains($0.tab.rawValue) }
        return (visible.isEmpty ? Array(ordered.prefix(1)) : visible)
            .map { item in
                guard let icon = icons[item.tab.rawValue] else { return item }
                return LiquidTabItem(tab: item.tab, title: item.title, icon: icon)
            }
    }

    /// Everything the legacy dock needs: the bar tabs plus the fixed AI item.
    func dockItems() -> [LiquidTabItem] {
        var items = barTabs()
        if let ai = LiquidTabItem.mainTabs.first(where: { $0.tab == .mirsaAI }) { items.append(ai) }
        return items
    }

    /// The launch page, validated: a hidden bar tab falls back to the first
    /// visible tab; anything unknown falls back to Apps.
    /// Patch #77 (build fix): renamed from launchTab() — it collided with the
    /// stored `launchTab: String` property and the picker binding called the
    /// wrong one (CI 46802755213).
    func resolvedLaunchTab() -> AppTab {
        let visible = Set(barTabs().map { $0.tab.rawValue })
        if let tab = AppTab(rawValue: launchTab), tab == .mirsaAI || tab == .personalHub || visible.contains(tab.rawValue) { return tab }
        return barTabs().first?.tab ?? .apps
    }

    /// The pages the launch picker may offer: visible bar tabs plus Mirsa AI.
    func launchOptions() -> [LiquidTabItem] {
        var options = barTabs()
        options += LiquidTabItem.mainTabs.filter { $0.tab == .mirsaAI || $0.tab == .personalHub }
        return options
    }
}

// MARK: - Settings page

struct MirsaTabBarSettingsView: View {
    @State private var config = MirsaTabBarConfig.load()
    @State private var iconPickerTab: AppTab?

    /// The SF Symbols the user may pick for a tab.
    private static let symbolChoices = [
        "square.grid.2x2", "shippingbox", "wand.and.stars", "lock.shield",
        "checkmark.seal", "bubble.left.and.bubble.right",
        "house", "star", "folder", "gearshape", "bell", "magnifyingglass",
        "heart", "bookmark", "clock", "calendar", "person", "bolt",
    ]

    /// Every bar tab in the saved order (hidden ones too, so they can be
    /// unhidden), with their current icons.
    private var orderedTabs: [LiquidTabItem] {
        let defaults = MirsaTabBarConfig.defaultBarTabs()
        let byRaw = Dictionary(uniqueKeysWithValues: defaults.map { ($0.tab.rawValue, $0) })
        var seen = Set<AppTab>()
        var ordered = config.order.compactMap { byRaw[$0] }.filter { seen.insert($0.tab).inserted }
        for item in defaults where !config.order.contains(item.tab.rawValue) { ordered.append(item) }
        return ordered.map { item in
            guard let icon = config.icons[item.tab.rawValue] else { return item }
            return LiquidTabItem(tab: item.tab, title: item.title, icon: icon)
        }
    }

    private var launchBinding: Binding<String> {
        Binding(
            // Patch #77 (build fix): `launchTab` is the stored String
            // property — the method of the same name returns AppTab, and
            // calling it here was the "String as function" error.
            get: { config.launchTab },
            set: { config.launchTab = $0 }
        )
    }

    var body: some View {
        Form {
            Section {
                Label(tr("Changes apply the next time you open Mirsa.", "التغييرات بتتطبق لما تفتح مرسى المرة الجاي."), systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            // Patch #81 (build fix): content first, header as a trailing
            // labeled closure — `Section(header:) { }` failed to resolve
            // (CI 46887196708), same two errors as #79.
            Section {
                Picker(tr("Launch page", "صفحة الإطلاق"), selection: launchBinding) {
                    ForEach(config.launchOptions()) { item in
                        Label(item.title, systemImage: item.icon).tag(item.tab.rawValue)
                    }
                }
                .pickerStyle(.menu)
            } header: {
                Text(tr("Launch page", "صفحة الإطلاق"))
            }
            // Patch #82 (audit hardening): same trailing-closure form as
            // the Launch page section — `Section(header:footer:) { }`
            // compiled, but the header-as-regular-argument pattern already
            // failed twice (CI 46838673240, 46887196708). Use the safe form.
            Section {
                ForEach(orderedTabs) { item in
                    tabRow(item)
                }
                .onMove(perform: moveTabs)
            } header: {
                Text(tr("Tabs", "التبويبات"))
            } footer: {
                Text(tr("The first tab always stays visible.", "التبويب الأول بيضل ظاهر دايمًا."))
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle(tr("Navigation bar", "شريط التنقل"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $iconPickerTab) { tab in
            iconPickerSheet(for: tab)
        }
        .onChange(of: config) { _, new in new.save() }
    }

    @ViewBuilder
    private func tabRow(_ item: LiquidTabItem) -> some View {
        let isFirst = orderedTabs.first?.tab == item.tab
        let isVisible = !config.hidden.contains(item.tab.rawValue)
        HStack {
            Button { iconPickerTab = item.tab } label: {
                Image(systemName: item.icon)
                    .font(.title3)
                    .foregroundStyle(MirsaPalette.accent)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            Text(item.title)
            Spacer()
            Toggle(isOn: Binding(
                get: { isVisible },
                set: { visible in
                    if visible { config.hidden.remove(item.tab.rawValue) }
                    else { config.hidden.insert(item.tab.rawValue) }
                }
            )) { Text(item.title) }
            .labelsHidden()
            .disabled(isFirst)
        }
    }

    private func moveTabs(from source: IndexSet, to destination: Int) {
        // Old saved orders may still contain Certificate. Move visible settings
        // rows, not stale indices from the former five-item bar.
        var order = orderedTabs.map { $0.tab.rawValue }
        order.move(fromOffsets: source, toOffset: destination)
        config.order = order
        // The first tab can never be hidden — unhide it if the move put a
        // hidden tab first.
        if let first = config.order.first { config.hidden.remove(first) }
    }

    @ViewBuilder
    private func iconPickerSheet(for tab: AppTab) -> some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72))], spacing: 16) {
                    ForEach(Self.symbolChoices, id: \.self) { symbol in
                        let selected = config.icons[tab.rawValue] == symbol
                            || (config.icons[tab.rawValue] == nil && Self.defaultIcon(for: tab) == symbol)
                        Button {
                            config.icons[tab.rawValue] = symbol
                            iconPickerTab = nil
                        } label: {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: symbol)
                                    .font(.title2)
                                    .foregroundStyle(selected ? MirsaPalette.accent : .primary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(selected ? MirsaPalette.accent.opacity(0.12) : Color.clear)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                if selected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(MirsaPalette.accent)
                                        .offset(x: 4, y: -4)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding()
            }
            .navigationTitle(tr("Choose an icon", "اختار أيقونة"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("Default", "الافتراضي")) {
                        config.icons.removeValue(forKey: tab.rawValue)
                        iconPickerTab = nil
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("Cancel", "إلغاء", ckb: "هەڵوەشاندنەوە", kmr: "Betal")) { iconPickerTab = nil }
                }
            }
        }
    }

    private static func defaultIcon(for tab: AppTab) -> String? {
        MirsaTabBarConfig.defaultBarTabs().first { $0.tab == tab }?.icon
    }
}
