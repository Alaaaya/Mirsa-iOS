import SwiftUI
import UIKit

/// Uses the existing settings palette and row treatments.
struct MirsaLoopbackSettings: View {
    @AppStorage(MirsaLoopback.providerKey) private var selected = MirsaLoopbackProvider.localDevVPN.rawValue
    @ObservedObject private var loopback = MirsaLoopback.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false
    @State private var export: LocalLoopbackExport?
    @State private var shareError: String?
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    private var hasLegacy: Bool {
        UIApplication.shared.canOpenURL(URL(string: "localdevvpn://")!)
    }
    var body: some View {
        Section {
            Picker(tr("Local VPN", "النفق المحلي"), selection: $selected) {
                ForEach(MirsaLoopbackProvider.allCases.filter { $0 != .localDevVPN || hasLegacy }) {
                    Text($0.title).tag($0.rawValue)
                }
            }
            .accessibilityIdentifier("loopback-provider")
            if selected == MirsaLoopbackProvider.wireGuard.rawValue {
                HStack {
                    Image(systemName: loopback.status == 2 ? "checkmark.shield.fill" : "shield")
                        .foregroundStyle(loopback.status == 2 ? Color.green : Color.secondary)
                    Text(loopback.status == 2
                         ? tr("Local tunnel traffic received", "وصلت بيانات من النفق المحلي")
                         : loopback.status == 1
                         ? tr("Listening on this iPhone", "عم يستنى الاتصال عهالآيفون")
                         : tr("Local listener stopped", "المستجيب المحلي مطفّي"))
                        .font(.subheadline)
                }
                Button {
                    do { export = LocalLoopbackExport(url: try loopback.exportConfiguration()) }
                    catch { shareError = error.localizedDescription }
                } label: {
                    Label(tr("Add to WireGuard", "إضافة إلى WireGuard"), systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("loopback-export")
                Text(MirsaBidi.isolateTokens(
                        tr("Save Loopback.conf, then import it using + in WireGuard or AmneziaWG. Use a standard WireGuard tunnel with no obfuscation. Turn it on and return to Mirsa. Keep Mirsa open and use Wi-Fi. Only 10.7.0.1 uses this tunnel; your normal internet is unchanged.",
                           "احفظ Loopback.conf وبعدين استورده من + ضمن WireGuard أو AmneziaWG كنفق WireGuard عادي بلا تمويه. شغّله وارجع لمرسى. خلّي مرسى مفتوح واستخدم الواي فاي. النفق بس للعنوان 10.7.0.1، الإنترنت العادي ما بيتغيّر."),
                        ["Loopback.conf", "WireGuard", "AmneziaWG", "10.7.0.1"]))
                    .font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(tr("This file contains a private key unique to this device. Do not share it with anyone. Importing it is a separate step; the share button cannot enable another app's VPN.",
                        "الملف فيه مفتاح خاص بهالجهاز. لا تبعته لحدا. لازم تستورده بنفسك، زر المشاركة ما بيقدر يشغّل VPN بتطبيق تاني."))
                    .font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
                Button(tr("Retry local listener", "إعادة تشغيل المستجيب المحلي")) { loopback.reconcile() }
                if let error = loopback.error { Text(error).font(.footnote).foregroundStyle(.red) }
            } else if selected == MirsaLoopbackProvider.clashMi.rawValue {
                Link(tr("Clash Mi setup instructions", "تعليمات إعداد Clash Mi"),
                     destination: URL(string: "https://mirsa-app.mooo.com/#loopback-vpn")!)
                Text(MirsaBidi.isolateTokens(
                        tr("Keep your existing Loopback.yaml profile. Selecting this option does not replace or modify it.",
                           "خلّي ملف Loopback.yaml الموجود عندك. هالخيار ما بيبدّله ولا بيعدّل عليه."),
                        ["Loopback.yaml"]))
                    .font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if hasLegacy {
                Link(tr("Open LocalDevVPN", "فتح LocalDevVPN"), destination: URL(string: "localdevvpn://")!)
            }
            if let shareError { Text(shareError).font(.footnote).foregroundStyle(.red) }
        } header: {
            Text(tr("Loopback VPN", "VPN محلي"))
                .foregroundStyle(MirsaPalette.textPrimary)
        } footer: {
            Text(MirsaBidi.isolateTokens(
                    tr("One local VPN at a time. This is not a remote VPN service. Tunnel traffic does not confirm that pairing or renewal succeeded.",
                       "شغّل نفق محلي واحد بس. هاد مو VPN خارجي. وصول بيانات للنفق ما بيعني إنو الاقتران أو التجديد نجح."),
                    ["VPN"]))
                .foregroundStyle(MirsaPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            isVisible = true
            if selected == MirsaLoopbackProvider.localDevVPN.rawValue && !hasLegacy {
                selected = MirsaLoopbackProvider.clashMi.rawValue
            }
            loopback.reconcile()
        }
        .onDisappear { isVisible = false }
        .onChange(of: selected) { _, _ in loopback.reconcile() }
        .onReceive(timer) { _ in
            guard isVisible, scenePhase == .active else { return }
            loopback.refreshStatus()
        }
        .sheet(item: $export, onDismiss: { MirsaLoopback.clearExport() }) { item in
            LocalLoopbackShare(url: item.url)
        }
    }
}
private struct LocalLoopbackExport: Identifiable {
    let id = UUID()
    let url: URL
}
private struct LocalLoopbackShare: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.excludedActivityTypes = [.postToFacebook, .postToTwitter, .postToWeibo, .message, .mail,
                                            .postToFlickr, .postToVimeo, .postToTencentWeibo]
        return controller
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
