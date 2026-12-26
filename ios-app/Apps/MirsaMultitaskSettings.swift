import SwiftUI

/// Settings › Multitask: the on/off toggle (off by default), the switcher style, the
/// multi-select open methods and the restore list.
/// Written from scratch for Mirsa.
struct MirsaMultitaskSettingsSection: View {
    @AppStorage(MirsaMultitaskKeys.enabled) private var enabled = MirsaMultitaskKeys.enabledDefault
    @AppStorage(MirsaMultitaskKeys.switcherStyle) private var switcherStyle = MTSwitcherStyle.default.rawValue
    @AppStorage(MirsaMultitaskKeys.openMethods) private var openMethodsRaw = MTOpenMethods.defaultSet.encoded
    @ObservedObject private var languageStore = AppLanguageStore.shared
    @State private var closed: [MTRestoreRecord] = []

    private var language: MTLanguage { MTLanguage.from(languageStore.current.rawValue) }
    private var direction: LayoutDirection { language.isRTL ? .rightToLeft : .leftToRight }
    private var openMethods: MTOpenMethods { MTOpenMethods.resolve(raw: openMethodsRaw) }

    var body: some View {
        Section {
            Toggle(isOn: $enabled) {
                Label(MTStrings.t(.settingsToggle, language), systemImage: "square.stack.3d.up")
            }
            .tint(MirsaPalette.tint)
            if enabled {
                Picker(MTStrings.t(.switcherStyle, language), selection: $switcherStyle) {
                    Text(MTStrings.t(.switcherStyleClassic, language)).tag(MTSwitcherStyle.classic.rawValue)
                    Text(MTStrings.t(.switcherStyleSpatialGlass, language)).tag(MTSwitcherStyle.spatialGlass.rawValue)
                    Text(MTStrings.t(.switcherStyleCoverFlow, language)).tag(MTSwitcherStyle.coverFlow.rawValue)
                }
                .pickerStyle(.menu)
                .tint(MirsaPalette.accent)

                Text(MTStrings.t(.openMethodsTitle, language))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(MirsaPalette.textSecondary)
                ForEach(MTOpenMethods.ordered, id: \.rawValue) { option in
                    Toggle(isOn: Binding(
                        get: { openMethods.contains(option) },
                        set: { on in openMethodsRaw = MTOpenMethods.updated(openMethods, option: option, on: on).encoded }
                    )) {
                        Label(MTStrings.t(option.stringKey, language), systemImage: option.symbol)
                    }
                    .tint(MirsaPalette.tint)
                }
                Text(MTStrings.t(.openMethodsFooter, language))
                    .font(.caption)
                    .foregroundStyle(MirsaPalette.textSecondary)

                Text(MTStrings.t(.recentlyClosed, language))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(MirsaPalette.textSecondary)
                if closed.isEmpty {
                    Text(MTStrings.t(.settingsNothing, language))
                        .foregroundStyle(MirsaPalette.textSecondary)
                }
                ForEach(closed, id: \.appID) { record in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.name).foregroundStyle(MirsaPalette.textPrimary)
                            if let route = record.scene?.routeSummary {
                                Text(route).font(.caption).foregroundStyle(MirsaPalette.textSecondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 8)
                        Button(MTStrings.t(.restore, language)) {
                            MirsaMultitaskHostBridge.restore(record.appID)
                            reload()
                        }
                        .buttonStyle(.borderless)
                        .tint(MirsaPalette.accent)
                    }
                }
                Button(role: .destructive) {
                    MirsaMultitaskHostBridge.clearHistory()
                    reload()
                } label: {
                    Text(MTStrings.t(.settingsClear, language))
                }
            }
        } header: {
            Text(MTStrings.t(.settingsTitle, language))
        } footer: {
            Text(MTStrings.t(.settingsFooter, language))
        }
        .environment(\.layoutDirection, direction)
        .onAppear { reload() }
        .onChange(of: enabled) { _, _ in reload() }
        .onChange(of: switcherStyle) { _, new in
            let resolved = MTSwitcherStyle.resolve(raw: new).rawValue
            if new != resolved { switcherStyle = resolved }
        }
    }

    private func reload() {
        closed = enabled ? MirsaMultitaskHostBridge.recentlyClosed() : []
    }
}
