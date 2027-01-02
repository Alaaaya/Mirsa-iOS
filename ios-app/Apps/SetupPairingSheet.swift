import SwiftUI
import UniformTypeIdentifiers

/// Mirsa Setup's own pairing screen: network, pair on this iPhone, or import.
struct SetupPairingSheet: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var showFilePicker = false
    @State private var showShareConfirm = false
    @State private var sharePairingItem: PairingShareItem?
    @State private var pairingShareError: String?
    var showsClose = true

    private var networkOK: Bool { vm.vpnUp }

    /// Shares or saves only the pairing file itself. Never logs its contents.
    private func preparePairingShare() {
        let path = PairingController.pairingFilePath()
        let url = URL(fileURLWithPath: path)
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        guard FileManager.default.fileExists(atPath: path), size > 0 else {
            pairingShareError = tr("The pairing file is missing or empty. Import a pairing file or pair again before sharing.",
                                   "ملف الاقتران مو موجود أو فاضي. استورد ملف اقتران أو أعد الاقتران قبل المشاركة.")
            return
        }
        sharePairingItem = PairingShareItem(url: url)
    }

    var body: some View {
        ZStack {
            // When embedded in ToolsTab (showsClose == false), ToolsTab already paints the backdrop.
            if showsClose { AuroraBackground() }
            ScrollView {
                VStack(spacing: MirsaSpacing.m) {
                    MirsaPageHeader(title: L.t("setup.pairing")) {
                        if showsClose { Button { dismiss() } label: {
                            MirsaRoundIcon(systemName: "xmark")
                        }
                        .buttonStyle(.mirsaPress) }
                    }
                    .padding(.bottom, MirsaSpacing.xxs)

                    networkCard.mirsaAppear()
                    statusCard.mirsaAppear(delay: 0.04)
                    pairCard.mirsaAppear(delay: 0.08)
                    importCard.mirsaAppear(delay: 0.12)
                }
                .padding(.horizontal, MirsaSpacing.page).padding(.top, showsClose ? MirsaSpacing.xl : MirsaSpacing.xxs).padding(.bottom, MirsaSpacing.xl)
            }
            .scrollIndicators(.hidden)
            .mirsaDockClearance()
        }
        .preferredColorScheme(MirsaPalette.scheme)
        .sheet(isPresented: $showFilePicker) {
            DocumentPickerView(allowedContentTypes: [
                UTType(filenameExtension: "mobiledevicepairing") ?? .data,
                UTType(filenameExtension: "mobilepair") ?? .data,
                .propertyList, .data, .item
            ]) { url in
                _ = vm.importPairingFile(from: url, originalName: url.lastPathComponent)
                vm.refreshPairingFile()
            }
        }
        .alert(
            tr("Share pairing file?", "مشاركة ملف الاقتران؟"),
            isPresented: $showShareConfirm
        ) {
            Button(tr("Cancel", "إلغاء"), role: .cancel) {}
            Button(tr("Share or Save", "مشاركة أو حفظ")) { preparePairingShare() }
        } message: {
            Text(tr("This file allows pairing access to this iPhone. Only share it with trusted apps or devices.",
                    "هاد الملف بيعطي صلاحية اتصال واقتران بالآيفون. شاركه بس مع تطبيقات أو أجهزة موثوقة."))
        }
        .sheet(item: $sharePairingItem) { item in
            ShareSheet(items: [item.url])
        }
        .alert(
            tr("Pairing file unavailable", "ملف الاقتران غير متاح"),
            isPresented: Binding(get: { pairingShareError != nil }, set: { if !$0 { pairingShareError = nil } })
        ) {
            Button(MirsaTr.lit("OK"), role: .cancel) { pairingShareError = nil }
        } message: {
            Text(pairingShareError ?? "")
        }
        .task { vm.refreshNetworkStatus(); vm.refreshPairingFile() }
    }

    private func row(icon: String, ok: Bool, title: String, sub: String) -> some View {
        let badgeInk: Color = MirsaTheme.current == .onyx ? MirsaSkinTokens.Onyx.onPlatinum : .white
        return HStack(spacing: 14) {
            ZStack {
                Circle().fill(ok ? MirsaPalette.success : MirsaPalette.warning).frame(width: MirsaIconSize.button, height: MirsaIconSize.button)
                Image(systemName: ok ? "checkmark" : icon).font(.system(size: MirsaIconSize.m, weight: .bold)).foregroundStyle(badgeInk)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(MirsaFont.cardTitle).foregroundStyle(MirsaPalette.textPrimary)
                Text(sub).font(MirsaFont.secondary).foregroundStyle(MirsaPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    private var networkCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            row(icon: "lock.shield", ok: networkOK, title: L.t("setup.network"),
                sub: networkOK ? L.t("setup.networkOK") : L.t("setup.networkOff"))
            HStack(spacing: 10) {
                if !networkOK {
                    Button {
                        if let u = URL(string: "localdevvpn://") { UIApplication.shared.open(u) }
                    } label: {
                        Label(L.t("pair.openVPN"), systemImage: "arrow.up.forward.app")
                            .lineLimit(1)
                    }
                    .buttonStyle(.mirsaSecondary)
                }
                Spacer()
                Button { vm.refreshNetworkStatus() } label: {
                    MirsaRoundIcon(systemName: "arrow.clockwise")
                }
                .buttonStyle(.mirsaPress)
            }
        }
        .padding(MirsaSpacing.card).appsGlass(cornerRadius: MirsaRadius.l)
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            row(icon: "link", ok: vm.hasPairingFile, title: L.t("setup.pairing"),
                sub: vm.hasPairingFile ? L.t("setup.pairingOK") : L.t("setup.pairingOff"))
            if vm.hasPairingFile {
                Button {
                    showShareConfirm = true
                } label: {
                    Label(tr("Share or Save Pairing File", "مشاركة أو حفظ ملف الاقتران"),
                          systemImage: "square.and.arrow.up")
                        .lineLimit(1)
                }
                .buttonStyle(.mirsaSecondary)
            }
        }
        .padding(MirsaSpacing.card).appsGlass(cornerRadius: MirsaRadius.l)
    }

    private var pairCard: some View {
        VStack(spacing: 14) {
            if vm.pairingPhase == .pairing {
                HStack(spacing: 10) {
                    ProgressView().tint(MirsaPalette.accentSoft)
                    Text(vm.pairingStatus.isEmpty ? L.t("pair.starting") : vm.pairingStatus)
                        .font(.subheadline).foregroundStyle(MirsaPalette.textSecondary)
                    Spacer()
                }
                if let pin = vm.pairingPIN {
                    Text(L.t("pair.enterPIN")).font(.caption.bold()).foregroundStyle(MirsaPalette.textSecondary)
                    HStack {
                        Text(pin).font(.system(size: 40, weight: .black, design: .monospaced)).foregroundStyle(MirsaPalette.warning)
                        Spacer()
                        Button {
                            UIPasteboard.general.string = pin
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        } label: { MirsaRoundIcon(systemName: "doc.on.doc") }
                        .buttonStyle(.mirsaPress)
                    }
                    Text(L.t("pair.where")).font(.footnote.weight(.semibold)).foregroundStyle(MirsaPalette.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                    } label: {
                        Text(L.t("pair.openSettings")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.mirsaPrimary)
                }
                Button(L.t("choice.cancel"), role: .destructive) { vm.cancelPairing() }
                    .buttonStyle(.mirsaSecondary)
            } else {
                if !vm.pairingStatus.isEmpty && vm.pairingStatus != "idle" {
                    Text(vm.pairingStatus).font(.subheadline).multilineTextAlignment(.center)
                        .foregroundStyle(vm.pairingStatus.contains("✅") ? MirsaPalette.success : MirsaPalette.textSecondary)
                }
                Button { vm.startPairing() } label: {
                    Label(vm.hasPairingFile ? L.t("pair.repair") : L.t("pair.start"),
                          systemImage: "antenna.radiowaves.left.and.right")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.mirsaPrimary)
                .controlSize(.large)
                .disabled(!networkOK)
            }
        }
        .padding(MirsaSpacing.card).appsGlass(cornerRadius: MirsaRadius.l)
    }

    private var importCard: some View {
        Button { showFilePicker = true } label: {
            HStack(spacing: 14) {
                Image(systemName: "square.and.arrow.down")
                    .font(.system(size: MirsaIconSize.m, weight: .bold))
                    .frame(width: MirsaIconSize.button, height: MirsaIconSize.button)
                    .background(MirsaPalette.cardRaised, in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(L.t("pair.import")).font(MirsaFont.cardTitle)
                    Text(L.t("pair.importSub")).font(MirsaFont.caption).foregroundStyle(MirsaPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: MirsaIconSize.s, weight: .bold)).foregroundStyle(MirsaPalette.textTertiary)
            }
            .foregroundStyle(MirsaPalette.textPrimary).padding(MirsaSpacing.card)
            .appsGlass(cornerRadius: MirsaRadius.l)
        }
        .buttonStyle(.mirsaPress)
    }
}
