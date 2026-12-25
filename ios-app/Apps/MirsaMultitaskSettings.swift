import SwiftUI

/// Settings › Multitask: the on/off toggle (off by default) and the restore list.
/// Written from scratch for Mirsa.
struct MirsaMultitaskSettingsSection: View {
    @AppStorage(MirsaMultitaskKeys.enabled) private var enabled = MirsaMultitaskKeys.enabledDefault
    @ObservedObject private var languageStore = AppLanguageStore.shared
    @State private var closed: [MTRestoreRecord] = []

    private var language: MTLanguage { MTLanguage.from(languageStore.current.rawValue) }
    private var direction: LayoutDirection { language.isRTL ? .rightToLeft : .leftToRight }

    var body: some View {
        Section {
            Toggle(isOn: $enabled) {
                Label(MTStrings.t(.settingsToggle, language), systemImage: "square.stack.3d.up")
            }
            .tint(MirsaPalette.tint)
            if enabled {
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
    }

    private func reload() {
        closed = enabled ? MirsaMultitaskHostBridge.recentlyClosed() : []
    }
}
