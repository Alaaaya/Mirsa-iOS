import SwiftUI

/// Uses Mirsa's existing restrained native sheet and glass button styles, no new navigation system.
struct MirsaTokenHandoffView: View {
    @ObservedObject var receiver: MirsaTokenHandoff
    @Environment(\.dismiss) private var dismiss
    private var groupedFingerprint: String {
        guard let value = receiver.fingerprint else { return "" }
        return stride(from: 0, to: value.count, by: 4).map { offset in
            let start = value.index(value.startIndex, offsetBy: offset)
            return String(value[start..<value.index(start, offsetBy: 4)])
        }.joined(separator: " ")
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Label(MirsaTokenHandoffStrings.title, systemImage: "lock.shield")
                        .font(.title2.weight(.semibold))
                    Text(MirsaTokenHandoffStrings.introduction).foregroundStyle(.secondary)
                    if !receiver.message.isEmpty { Text(receiver.message).fixedSize(horizontal: false, vertical: true) }
                    if receiver.fingerprint != nil {
                        Text(groupedFingerprint)
                            .font(.system(.title3, design: .monospaced).weight(.semibold))
                            .environment(\.layoutDirection, .leftToRight)
                            .lineSpacing(8).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(18).background(.quaternary, in: RoundedRectangle(cornerRadius: 18))
                            .accessibilityLabel(groupedFingerprint)
                        // No Copy button, share sheet, URL, or clipboard.
                        Button(MirsaTokenHandoffStrings.compare) { receiver.approveExactTranscript() }
                            .buttonStyle(.borderedProminent).disabled(receiver.working)
                        Button(MirsaTokenHandoffStrings.reject, role: .cancel) { receiver.reject() }
                            .disabled(receiver.working)
                    } else {
                        Button { receiver.beginReceiving() } label: {
                            Label(MirsaTokenHandoffStrings.title, systemImage: "arrow.down.shield")
                        }.buttonStyle(.borderedProminent).disabled(receiver.working)
                    }
                    if receiver.working { ProgressView() }
                }.padding(24).frame(maxWidth: 640, alignment: .leading).frame(maxWidth: .infinity)
            }
            .navigationTitle(MirsaTokenHandoffStrings.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) {
                Button(MirsaTokenHandoffStrings.close) { receiver.backgrounded(); dismiss() }
            } }
        }
        .environment(\.layoutDirection, (L.lang == .arabic || L.lang == .sorani) ? .rightToLeft : .leftToRight)
        .interactiveDismissDisabled(receiver.working)
    }
}

struct MirsaTokenHandoffPresentation: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var receiver = MirsaTokenHandoff.shared
    func body(content: Content) -> some View {
        content.sheet(isPresented: $receiver.showing, onDismiss: { receiver.backgrounded() }) {
            MirsaTokenHandoffView(receiver: receiver)
        }
        .task {
            guard PortableBackup43Startup.failure == nil, MirsaTokenHandoff.enabled, !AppsStore.isSetupMode, !MirsaUITestHarness.active else { return }
            MirsaTokenHandoff.configureIntegratedBridge()
            if scenePhase == .active {
                // a-Shell first-run handoff (pairing + session) before the normal checked restore.
                await MirsaInstallHandoff.shared.consumeIfPresent()
                await receiver.foregrounded()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard PortableBackup43Startup.failure == nil, MirsaTokenHandoff.enabled, !AppsStore.isSetupMode, !MirsaUITestHarness.active else { return }
            if phase == .active { Task { await MirsaInstallHandoff.shared.consumeIfPresent(); await receiver.foregrounded() } }
            else { receiver.backgrounded() }
        }
        .onOpenURL { url in
            guard PortableBackup43Startup.failure == nil, MirsaTokenHandoff.enabled, !AppsStore.isSetupMode, MirsaTokenHandoff.accepts(url) else { return }
            receiver.present(); Task { await receiver.foregrounded() }
        }
    }
}
