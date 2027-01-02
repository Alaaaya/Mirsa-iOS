import SwiftUI
import UniformTypeIdentifiers

// MARK: - Card helpers (solid since the style unification; no blur or glass effect)

extension View {
    func appsGlassClassic(cornerRadius: CGFloat = 24, tint: Color? = nil, interactive: Bool = false) -> some View {
        appsGlass(cornerRadius: cornerRadius, tint: tint, interactive: interactive)
    }

    func appsGlassCapsuleClassic(tint: Color? = nil) -> some View {
        appsGlassCapsule(tint: tint)
    }

    func appsGlassFallback(cornerRadius: CGFloat, tint: Color?) -> some View {
        appsGlass(cornerRadius: cornerRadius, tint: tint)
    }
}

// MARK: - Aurora background

struct AuroraBackground: View {
    var paused = false
    @AppStorage(MirsaTheme.key) private var theme = MirsaTheme.liquid.rawValue
    @Environment(\.mirsaTabActive) private var tabActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    /// The classic mesh only ticks while it can actually be seen.
    private var meshPaused: Bool {
        paused || MirsaUITestHarness.active || !tabActive || reduceMotion || scenePhase != .active
    }
    var body: some View {
        // The UI-test harness freezes the drifting light so XCUITest can reach idle.
        switch MirsaTheme.from(theme) {
        case .liquid: LiquidBackground(paused: paused || MirsaUITestHarness.active)
        case .skyGlass: MirsaSkinBackground(theme: .skyGlass)
        case .pearl: MirsaSkinBackground(theme: .pearl)
        case .onyx: MirsaSkinBackground(theme: .onyx)
        case .vibrant: MirsaSkinBackground(theme: .vibrant)
        case .porcelainGold, .arcticGlass, .obsidianInk, .sagePaper, .warmCopper:
            if let skin = MirsaNewSkin.of(MirsaTheme.from(theme)) {
                MirsaNewSkinBackground(skin: skin)
            } else {
                // Safe fallback: never leave the window blank if a Wave 1 token row is missing.
                LiquidBackground(paused: paused || MirsaUITestHarness.active)
            }
        case .classic: classic
        }
    }

    private var classic: some View {
        // Pinned to the screen like the Liquid backdrop, so every copy lines up seamlessly.
        MirsaScreenAnchored { _ in classicMesh }
    }

    private var classicMesh: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15.0, paused: meshPaused)) { ctx in
            let t = Float(ctx.date.timeIntervalSinceReferenceDate)
            let s = sin(t * 0.25) * 0.08
            let c = cos(t * 0.21) * 0.08
            MeshGradient(
                width: 3, height: 3,
                points: [
                    [0, 0], [0.5, 0], [1, 0],
                    [0, 0.5], [0.5 + s, 0.45 + c], [1, 0.5],
                    [0, 1], [0.5 - c, 1], [1, 1],
                ],
                colors: [
                    Color(red: 0.06, green: 0.04, blue: 0.16), Color(red: 0.30, green: 0.14, blue: 0.62), Color(red: 0.05, green: 0.10, blue: 0.28),
                    Color(red: 0.10, green: 0.22, blue: 0.55), Color(red: 0.12, green: 0.45, blue: 0.62), Color(red: 0.36, green: 0.16, blue: 0.58),
                    Color(red: 0.02, green: 0.03, blue: 0.08), Color(red: 0.03, green: 0.20, blue: 0.24), Color(red: 0.03, green: 0.03, blue: 0.10),
                ]
            )
        }
            .overlay(Color.black.opacity(0.25))
    }
}

// MARK: - Icon colour

enum IconTint {
    private static var cache: [String: Color] = [:]

    static func color(for id: String, image: UIImage?) -> Color {
        if let c = cache[id] { return c }
        guard let image else { return Color(red: 0.45, green: 0.35, blue: 0.95) }
        let r = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1))
        let px = r.image { _ in image.draw(in: CGRect(x: 0, y: 0, width: 1, height: 1)) }
        var c = Color(red: 0.45, green: 0.35, blue: 0.95)
        if let cg = px.cgImage, let data = cg.dataProvider?.data, let p = CFDataGetBytePtr(data) {
            c = Color(red: Double(p[0]) / 255, green: Double(p[1]) / 255, blue: Double(p[2]) / 255)
        }
        if cache.count > 256 { cache.removeAll(keepingCapacity: true) }
        cache[id] = c
        return c
    }
}

// MARK: - Root

// A separate generic boundary keeps Notes presentation out of AppsTab's large
// modifier expression. Keep concrete Bool bindings and String labels explicit.
@MainActor
private struct MirsaRecordRecoveryAlert: ViewModifier {
    @Binding var app: ManagedApp?
    let store: AppsStore

    func body(content: Content) -> some View {
        content.alert(tr("Remove only the Mirsa record?", "إزالة سجل مرسى فقط؟"),
                      isPresented: Binding(get: { app != nil }, set: { if !$0 { app = nil } }),
                      presenting: app) { selected in
            Button(L.t("choice.cancel"), role: .cancel) { app = nil }
            Button(tr("I deleted it from iPhone. Remove record", "حذفته من الآيفون. إزالة السجل"),
                   role: .destructive) {
                store.forgetRealAppRecord(selected, userConfirmed: true)
                app = nil
            }
        } message: { selected in
            Text(selected.name + "\n\n" + tr(
                "Use this only after deleting the app from iPhone. Mirsa cannot confirm whether it is still installed. This removes only its Mirsa list entry, keeps all local files and backups, and does not uninstall anything or confirm a free iPhone app slot.",
                "استخدم هالخيار فقط بعد حذف التطبيق من الآيفون. مرسى ما بيقدر يتأكد إذا لسا مثبّت. رح ينشال من قائمة مرسى فقط، وتضل كل الملفات والنسخ الاحتياطية محفوظة. هالخيار ما بيحذف التطبيق من الآيفون وما بيؤكد توفر مكان لتطبيق إضافي."))
        }
    }
}

@MainActor
private struct MirsaNotesRepairAlerts55: ViewModifier {
    @Binding var plan: MirsaGuestNotesRepair.Plan?
    @Binding var message: String?
    let store: AppsStore

    private var repairTitle: String { tr("Repair cache", "إصلاح الكاش") }
    private var planPresented: Binding<Bool> {
        Binding<Bool>(get: { plan != nil }, set: { shown in if !shown { plan = nil } })
    }
    private var messagePresented: Binding<Bool> {
        Binding<Bool>(get: { message != nil }, set: { shown in if !shown { message = nil } })
    }
    private var actionTitle: String {
        plan?.restoring == true ? tr("Restore", "استرجاع") : tr("Quarantine listed files", "عزل الملفات المعروضة")
    }
    private var planDescription: String {
        (plan?.restoring == true ? tr("Only your previously quarantined files listed below will be restored. Existing files are never overwritten.", "سيتم استرجاع ملفاتك المعزولة المعروضة فقط. لن يتم استبدال أي ملف موجود.") : tr("Only the listed Notes storage files will be quarantined after confirmation. This can reset local Notes cache. Login data is not targeted. This may not fix the crash.",
                    "سيتم عزل ملفات Notes المعروضة فقط بعد التأكيد. قد يُعاد ضبط كاش Notes المحلي. بيانات تسجيل الدخول غير مستهدفة. قد لا يحل هذا الانهيار."))
                 + "\n\n" + (plan?.files.joined(separator: "\n") ?? "")
    }
    func body(content: Content) -> some View {
        content
            .alert(repairTitle, isPresented: planPresented) {
                Button(L.t("choice.cancel"), role: .cancel) { plan = nil }
                Button(actionTitle, action: performRepair)
            } message: { Text(planDescription) }
            .alert(repairTitle, isPresented: messagePresented) {
                Button(MirsaTr.lit("OK")) { message = nil }
            } message: { Text(message ?? "") }
    }
    private func performRepair() {
        guard let currentPlan = plan, store.busy == nil else { return }
        plan = nil
        do {
            let count: Int
            if currentPlan.restoring { count = try MirsaGuestNotesRepair.restore(currentPlan) }
            else { count = try MirsaGuestNotesRepair.quarantine(currentPlan) }
            message = (currentPlan.restoring ? tr("Files restored", "تم استرجاع الملفات") : tr("Files quarantined", "تم عزل الملفات")) + " (\(count))."
        } catch {
            message = tr("Operation stopped. Quarantined files remain beside their originals with a .mirsa-quarantine timestamp suffix and can be restored from the menu.",
                                    "توقفت العملية. الملفات المعزولة محفوظة بجانب الأصل بلاحقة .mirsa-quarantine وتاريخ العزل، ويمكن استرجاعها من القائمة.")
        }
    }
}

enum AppsSegment { case container, real, downloads }

struct AppsTab: View {
    @EnvironmentObject var vm: AppViewModel
    @StateObject private var store = AppsStore.shared
    @StateObject private var updater = MirsaUpdater.shared
    @Environment(\.mirsaTabActive) private var launchTabActive
    @Environment(\.scenePhase) private var scenePhaseForUpdates
    @State private var segment: AppsSegment = .container
    @State private var showPicker = false
    @State private var showURLImport = false
    @State private var showLogin = false
    @State private var tweaksApp: ManagedApp?
    @State private var showSettings = false
    @State private var infoApp: ManagedApp?
    @State private var recordRecoveryApp: ManagedApp?
    @State private var notesRepairPlan: MirsaGuestNotesRepair.Plan?
    @State private var notesRepairMessage: String?
    @State private var backupApp: ManagedApp?
    @State private var diagnosticShareURL: URL?
    @State private var diagnosticExporting = false
    @State private var shortcutError: String?
    @State private var showCalculator = false
    @State private var pendingPrivateLaunch: ManagedApp?
    @State private var pendingHideID: String?
    // Patch #64: the FAB add menu gained Browser — same full-screen browser
    // as the Projects page, closed when an IPA comes in through it.
    @State private var showBrowser = false
    @State private var showBulkRenew = false
    // Real Apps: live search, sort order and the signing-expiry bucket filter
    // (pure logic in AppsSearchSort.swift).
    @State private var realSearchText = ""
    @State private var realSort: AppsSortOrder = .nearestExpiry
    @State private var realBucketFilter: SigningExpiryBucket?
    @ObservedObject private var progressState = MirsaOperationProgress.shared
    @ObservedObject private var hiddenStore = HiddenAppsStore.shared
    @ObservedObject private var downloads = DownloadsLibrary.shared
    @ObservedObject private var dockState = MirsaDockState.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotionDock
    @Environment(\.mirsaDockBottomSafeArea) private var dockBottomSafeArea
    @AppStorage("mirsa.apps.homeLayout") private var homeLayout = false
    @AppStorage("mirsa.home.style") private var homeStyle = "pages"
    @Namespace private var segNS

    @AppStorage(MirsaTheme.key) private var theme = MirsaTheme.liquid.rawValue
    private var columns: [GridItem] { Array(repeating: GridItem(.flexible(), spacing: MirsaTheme.from(theme).usesCompactGrid ? 14 : 18), count: MirsaTheme.from(theme).usesCompactGrid ? 4 : 3) }

    // Each opaque result is a separate constraint-solving boundary. Keep presentation
    // order and state in AppsTab; do not erase views or recreate state in helpers.
    var body: some View { startupTasks }

    private var contentLayout: some View {
        ZStack(alignment: .bottomTrailing) {
            AuroraBackground()

            if homeLayout { homeLayoutContent } else { listLayoutContent }

            if let busy = store.busy, !(store.isDownloading && operationOnTile) { BusyOverlay(text: busy, progress: store.progress, isDownloading: store.isDownloading, hasKnownSize: store.downloadHasKnownSize, onCancel: { store.cancelDownload() }) }
        }
    }

    private var importPresentations: some View {
        contentLayout
            .preferredColorScheme(MirsaPalette.scheme)
            .sheet(isPresented: $showURLImport) {
            // Same downloader as the personal library; importIPA copies the file into
            // its own work folder, then the Container/Real App choice sheet follows.
            PersonalURLImportSheet(disabled: store.busy != nil || store.pending != nil) { url in
                guard store.busy == nil, store.pending == nil else {
                    throw SideloadError.message(tr("Finish the current import first.", "خلّص الاستيراد الحالي أولاً."))
                }
                store.error = nil
                await store.importIPA(from: url)
                if let message = store.error { store.error = nil; throw SideloadError.message(message) }
            }
        }
            .sheet(isPresented: $showPicker) {
            DocumentPickerView(allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data, .zip]) { url in
                Task { await store.importIPA(from: url) }
            }
        }
        // Patch #64: Browser from the FAB menu — same presentation as the
        // Projects page (full-screen, closes on an incoming IPA).
            .fullScreenCover(isPresented: $showBrowser) { MirsaBrowserView(initialURL: nil) { showBrowser = false } }
            .onReceive(NotificationCenter.default.publisher(for: .mirsaIncomingIPA)) { _ in showBrowser = false }
    }

    private var installPresentations: some View {
        importPresentations
            .sheet(item: pendingInstallBinding) { p in
            InstallChoiceSheet(pending: p, store: store, onPersonal: {
                Task {
                    do {
                        try await PersonalAppsLibrary.shared.add(p.originalIPA, signed: false)
                        store.cancelPending()
                        vm.selectedTab = .personalHub
                    } catch { store.error = error.localizedDescription }
                }
            }) { location in
                Task { await store.commitPending(to: location, vm: vm) }
            }
            .presentationDetents([.large])
        }
            .sheet(isPresented: $showLogin) {
            LoginSheet(store: store)
                .presentationDetents([.large])
                .mirsaSheetBackground()
        }
            .sheet(item: $store.prompt) { p in
            PromptSheet(prompt: p) { store.prompt = nil }
                .presentationDetents([.medium, .large])
                .mirsaSheetBackground()
                .interactiveDismissDisabled()
        }
    }

    private var settingsPresentations: some View {
        installPresentations
            .modifier(MirsaHandoffDisabledPresentation())
            .sheet(item: $tweaksApp) { app in
                MirsaContainerTweaksSheet(store: store, app: app)
            }
            .sheet(isPresented: $showSettings) {
            AppsSettingsSheet(store: store, onSignIn: { showSettings = false; showLogin = true })
                .environmentObject(vm)
        }
            .sheet(isPresented: $showBulkRenew) {
            BulkRenewSheet(store: store, vm: vm)
                .presentationDetents([.large])
                .mirsaSheetBackground()
        }
            .sheet(isPresented: $showCalculator, onDismiss: {
            hiddenStore.lock()
            if let app = pendingPrivateLaunch {
                pendingPrivateLaunch = nil
                if scenePhaseForUpdates == .active { launchIfIdle(app) }
            }
        }) {
            MirsaCalculatorView(store: hiddenStore) {
                HiddenAppsGrid(apps: store.apps, pendingHide: $pendingHideID, onLaunch: {
                    pendingPrivateLaunch = $0
                    showCalculator = false
                })
            }
        }
    }

    private var dockLaunchEvents: some View {
        settingsPresentations
            .onReceive(NotificationCenter.default.publisher(for: .mirsaDockAction)) { n in
            switch n.object as? String {
            case "apps-files": showPicker = true
            case "apps-link": showURLImport = true
            case "apps-calculator": showCalculator = true
            default: break
            }
        }
            .onChange(of: showSettings) { _, shown in if shown { store.cancelGuestLaunch() } }
            .onChange(of: showCalculator) { _, shown in if shown { store.cancelGuestLaunch() } }
            .onChange(of: showPicker) { _, shown in if shown { store.cancelGuestLaunch() } }
    }

    private var sceneLaunchEvents: some View {
        dockLaunchEvents
            .onChange(of: showURLImport) { _, shown in if shown { store.cancelGuestLaunch() } }
            .onChange(of: showBrowser) { _, shown in if shown { store.cancelGuestLaunch() } }
            .onChange(of: segment) { _, _ in store.cancelGuestLaunch() }
            .onChange(of: launchTabActive) { _, active in if !active { store.cancelGuestLaunch() } }
            .onDisappear { store.cancelGuestLaunch(background: scenePhaseForUpdates != .active) }
            .onChange(of: scenePhaseForUpdates) { _, ph in
            if ph != .active { hiddenStore.lock() }
            if ph == .background { store.cancelGuestLaunch(background: true) }
            if ph == .active { Task { await updater.check(); await RuntimeTranslationBootstrap.resume(); await RuntimeTranslationRetry.resume() } }
        }
    }

    private var utilityPresentations: some View {
        sceneLaunchEvents
            .sheet(item: $updater.available) { rel in
            MirsaUpdateSheet(release: rel, updater: updater) { Task { await updater.install(rel, vm: vm) } }
                .presentationDetents([.large])
                .mirsaSheetBackground()
        }
            .modifier(MirsaRecordRecoveryAlert(app: $recordRecoveryApp, store: store))
            .modifier(MirsaNotesRepairAlerts55(plan: $notesRepairPlan,
                                          message: $notesRepairMessage, store: store))
            .sheet(item: $backupApp) { a in BackupsSheet(app: a) }
            .sheet(item: diagnosticShareBinding) { ForgeShareSheet(url: $0.url) }
    }

    private var shortcutAlert: some View {
        utilityPresentations
            .alert(shortcutTitle, isPresented: shortcutPresented) {
            Button(MirsaTr.lit("OK")) { shortcutError = nil }
        } message: { Text(shortcutError ?? "") }
    }

    private var infoPresentation: some View {
        shortcutAlert
            .sheet(item: $infoApp) { a in
            AppInfoSheet(app: a, store: store)
                .presentationDetents([.medium])
                .mirsaSheetBackground()
        }
    }

    private var errorAlert: some View {
        infoPresentation
            .alert(errorTitle, isPresented: errorPresented) {
            if store.errorOffersReimport {
                Button(tr("Import IPA again", "استيراد الـIPA من جديد")) { store.error = nil; showPicker = true }
                Button(tr("Download from link again", "تحميل من الرابط من جديد")) { store.error = nil; showURLImport = true }
            }
            if store.errorOffersLocalDevVPN {
                Button(tr5("Open LocalDevVPN", "فتح LocalDevVPN", de: "LocalDevVPN öffnen", ckb: "کردنەوەی LocalDevVPN", kmr: "LocalDevVPN veke")) {
                    AppsStore.openLocalDevVPN(); store.error = nil
                }
            }
            if store.errorOffersSettings {
                Button(tr("Open Settings", "فتح الإعدادات")) { AppsStore.openWiFiSettings(); store.error = nil }
            }
            Button(tr("Copy log", "نسخ السجل", ckb: "کۆپیکردنی تۆمار", kmr: "Tomarê kopî bike")) {
                // Public error summary only. Owner-only technical history must
                // still pass the separate live admin authorization boundary.
                let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
                var lines = ["Mirsa build " + build]
                if let e = store.error { lines.append(e) }
                // Every failed bulk-renew row's reason, not only the summary.
                let missing = BulkRenewRun(items: store.bulkRenewItems)
                    .missingFailureLines(alreadyIn: store.error)
                if !missing.isEmpty {
                    lines.append(tr("Bulk renew failure reasons:", "أسباب فشل التجديد الجماعي:"))
                    lines.append(contentsOf: missing)
                }
                MirsaDiagnosticPrivacy.copy(lines) {
                    UIPasteboard.general.string = $0
                }
            }
            Button(MirsaTr.lit("OK")) { store.error = nil }
        } message: { Text(store.error ?? "") }
    }

    private var launchAlert: some View {
        errorAlert
            .alert(launchTitle, isPresented: launchPresented) {
            Button(L.t("choice.cancel"), role: .cancel) { store.cancelGuestLaunch() }
            Button(L.t("launch.go")) { if let a = store.launchCandidate { store.confirmLaunch(a) } }
        } message: { Text(L.f("launch.body", store.launchCandidate?.name ?? "")) }
    }

    private var repairAlert: some View {
        launchAlert
            .alert(repairTitle, isPresented: repairPresented) {
            Button(L.t("choice.cancel"), role: .cancel) { store.needsRepair = false }
            Button(L.t("repair.go")) { Task { await store.installSelf(vm: vm) } }
        } message: { Text(L.t("repair.body")) }
    }

    private var startupTasks: some View {
        repairAlert
            .overlay(alignment: .top) { toast }
            .task { if !MirsaUITestHarness.active { await RuntimeTranslationBootstrap.resume(); await RuntimeTranslationRetry.resume(); await AutoUpdateRunner.runAll(vm: vm) } }
            .task {
            // Screenshot fixture must never refresh credentials, install, or persist test data.
            if MirsaUITestHarness.active && MirsaStyleShots.page == "apps-design" { return }
            let launchErr = store.lastLaunchError
            if launchErr != nil {
                UserDefaults.standard.removeObject(forKey: "aircard.guest.lastError")
                store.forceResignContainer()
            }
            if store.account == nil && store.hasSavedLogin {
                // Local identity is already visible; verification must not gate the launch task.
                Task { await store.refreshAccount() }
            }
            if let e = launchErr {
                let t = await store.signerSelfTest()
                store.error = store.signingDiagnostics + "\n" + t + "\n\n" + e
            }
            store.scheduleExpiryReminders()
            await updater.check()
            if GitHubWatcher.shared.autoInstall && !GitHubWatcher.shared.sources.isEmpty && store.networkReady(vm) {
                Task { await GitHubWatcher.shared.checkAll(install: true) }
            }
            vm.refreshNetworkStatus()
            store.scheduleBackgroundRefresh()
        }
    }

    private var shortcutTitle: String { tr("Home Screen", "الشاشة الرئيسية") }
    private var errorTitle: String { L.t("tab") }
    private var launchTitle: String { L.f("launch.title", store.launchCandidate?.name ?? "") }
    private var repairTitle: String { L.t("repair.title") }
    private var pendingInstallBinding: Binding<PendingImport?> {
        Binding<PendingImport?>(get: {
            showURLImport || showPicker || store.explicitIncomingInstall ? nil : store.pending
        }, set: { pending in
            if pending == nil && !showURLImport && !showPicker && !store.explicitIncomingInstall {
                store.cancelPending()
            }
        })
    }
    private var diagnosticShareBinding: Binding<ForgeShareItem?> {
        Binding<ForgeShareItem?>(get: {
            diagnosticShareURL.map { ForgeShareItem(url: $0) }
        }, set: { _ in diagnosticShareURL = nil })
    }
    private var shortcutPresented: Binding<Bool> {
        Binding<Bool>(get: { shortcutError != nil }, set: { shown in
            if !shown { shortcutError = nil }
        })
    }
    private var errorPresented: Binding<Bool> {
        Binding<Bool>(get: { store.error != nil }, set: { shown in
            if !shown { store.error = nil }
        })
    }
    private var launchPresented: Binding<Bool> {
        Binding<Bool>(get: { store.launchCandidate != nil }, set: { shown in
            if !shown { store.launchCandidate = nil }
        })
    }
    private var repairPresented: Binding<Bool> {
        Binding<Bool>(get: { store.needsRepair && store.busy == nil && store.error == nil }, set: { shown in
            if !shown { store.needsRepair = false }
        })
    }
    private var visibleHomeApps: [ManagedApp] {
        hiddenStore.visible(store.containerApps + store.realApps, ns: .main, id: { $0.id })
    }
    private var allHomeAppIDs: [String] { (store.containerApps + store.realApps).map(\.id) }

    @ViewBuilder
    private var homeLayoutContent: some View {
        homeVariants
        if segment == .downloads {
            VStack {
                HStack {
                    Text(tr("Downloads", "التنزيلات")).font(.headline)
                    Spacer()
                    Button(L.t("settings.done")) { segment = .container }
                }
                // Patch #68 — the List scrolls on its own; no
                // ScrollView wrapper (nested scrolling).
                DownloadsList(store: store)
                Spacer()
            }
            .padding(MirsaSpacing.page)
            .background(MirsaPalette.sheet.ignoresSafeArea())
        }
    }

    @ViewBuilder
    private var homeVariants: some View {
        if homeStyle == "iphone" {
            MirsaIPhoneHome(apps: visibleHomeApps,
                            allAppIDs: allHomeAppIDs,
                            foldsMainDock: true,
                            onLaunch: { launchIfIdle($0) },
                            onSettings: { showSettings = true },
                            onImport: { showPicker = true },
                            onImportLink: { showURLImport = true },
                            onDownloads: { segment = .downloads },
                            // Same path as the context menu's Delete (store.delete); the «−» alert is the confirmation.
                            onDelete: { app in Task { await store.delete(app, vm: vm) } },
                            onExitHome: { withAnimation(MirsaMotion.select) { homeLayout = false } },
                            onOpenAI: { withAnimation(MirsaMotion.select) { vm.selectedTab = .mirsaAI } },
                            menu: { app in menu(for: app) })
        } else {
            MirsaHomeScreen(apps: visibleHomeApps,
                            allAppIDs: allHomeAppIDs,
                            onLaunch: { launchIfIdle($0) },
                            onSettings: { showSettings = true },
                            onImport: { showPicker = true },
                            onImportLink: { showURLImport = true },
                            onDownloads: { segment = .downloads },
                            menu: { app in menu(for: app) })
        }
    }

    @ViewBuilder
    private var listLayoutContent: some View {
        // Patch #68 — downloads use a native List (swipe actions), so
            // the top section stays fixed and the List scrolls on its own.
            // A List inside the ScrollView below would nest scrolling.
            if segment == .downloads {
                VStack(spacing: 0) {
                    topSection
                        .padding(.horizontal, MirsaSpacing.page)
                        .padding(.top, MirsaSpacing.xs)
                    DownloadsList(store: store)
                }
            } else {
            appGridScroll
            }

        fab
            .padding(.trailing, MirsaSpacing.page)
            // Clear gap above the floating dock (uses the dynamic window bottom safe area).
            // The dock publishes its expanded card height: the button rides above it.
            .padding(.bottom, MirsaSpacing.xl + MirsaTabBarMetrics.scrollClearance(dockBottomSafeArea) + dockState.expansionHeight)
            .animation(MirsaMotion.resolve(MirsaMotion.dockExpand, reduceMotion: reduceMotionDock), value: dockState.expansionHeight)
    }

    private var appGridScroll: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: MirsaSpacing.l) {
                    topSection
                    grid
                        .id("apps-grid")
                        .mirsaAppear(delay: 0.1)
                }
                .padding(.horizontal, MirsaSpacing.page)
                .padding(.top, MirsaSpacing.xs)
                // Populated grids retain their existing trailing scroll room.
                .padding(.bottom, currentApps.isEmpty ? 0 : 96)
            }
            // Reserve the FAB's actual vertical lane for the empty card,
            // including the expanded dock. Extra content padding alone
            // would leave the description under the raised button.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if currentApps.isEmpty {
                    Color.clear
                        .frame(height: MirsaSpacing.xl + MirsaTabBarMetrics.scrollClearance(dockBottomSafeArea)
                               + dockState.expansionHeight + 58 + MirsaSpacing.s)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .scrollIndicators(.hidden)
            .mirsaStatusBarScrim()
            .onChange(of: dockState.expansionHeight) { _, _ in
                guard currentApps.isEmpty else { return }
                // Run after the new inset is laid out, so the existing
                // scroll position cannot leave the description occluded.
                DispatchQueue.main.async {
                    withAnimation(MirsaMotion.resolve(MirsaMotion.dockExpand, reduceMotion: reduceMotionDock)) {
                        scroll.scrollTo("apps-grid", anchor: .bottom)
                    }
                }
            }
            .onAppear {
                guard currentApps.isEmpty else { return }
                DispatchQueue.main.async { scroll.scrollTo("apps-grid", anchor: .bottom) }
            }
        }
    }

    // MARK: Pieces

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        return h < 12 ? L.t("greeting.morning") : (h < 18 ? L.t("greeting.afternoon") : L.t("greeting.evening"))
    }

    private var header: some View {
        MirsaPageHeader(title: L.t("title"), subtitle: greeting) {
            LanguageGlobeMenu()
                .appsGlassCapsule()
            Button { showSettings = true } label: {
                MirsaIconButtonLabel(systemName: "gearshape.fill")
            }
            .buttonStyle(.mirsaPress)
            .appsGlassCapsule()
            .accessibilityLabel(L.t("settings.title"))
            .accessibilityIdentifier("apps-open-settings")
        }
    }

    /// Patch #68 — the fixed top section (header, hero, warnings, segment
    /// control), shared by the scrolling grid and the downloads List.
    private var topSection: some View {
        VStack(alignment: .leading, spacing: MirsaSpacing.s) {
            header
            HeroCard(store: store, onSignIn: { showLogin = true }, onRefresh: refreshAll)
                .mirsaAppear()
                .mirsaDeckCard(cornerRadius: 26)
                .mirsaParallax(depth: 5)
                .mirsaPressReveal(cornerRadius: 26)
            statusWarnings
            segmentControl
                .mirsaAppear(delay: 0.05)
            if segment == .real, !segmentApps.isEmpty {
                // Visible real apps only: hidden apps must not leak into the
                // bucket counts or into the grid the chips filter. The strip is
                // one compact row, and bulk renew lives in the search row, so
                // the app grid starts higher on an iPhone.
                SigningExpiryDashboardView(apps: segmentApps,
                                           ownExpiry: store.ownExpiry,
                                           selectedBucket: $realBucketFilter)
                    .mirsaAppear(delay: 0.06)
                AppsSearchSortBar(query: $realSearchText, sort: $realSort,
                                  onRenewAll: { showBulkRenew = true },
                                  renewAllDisabled: store.busy != nil || store.bulkRenewRunning)
                    .mirsaAppear(delay: 0.07)
            }
        }
    }

    @ViewBuilder
    private var statusWarnings: some View {
        if segment == .real || store.pending != nil {
            if !vm.vpnUp {
                WarningPill(icon: "lock.shield", text: L.t("hero.vpnOff"))
            }
        }
    }

    private var segmentControl: some View {
        HStack(spacing: 4) {
            segButton(.container, title: L.t("seg.container"), trailing: "∞")
            segButton(.real, title: L.t("seg.real"), trailing: "\(store.slotsUsed)/\(store.realLimit)")
            segButton(.downloads, title: tr("Downloads", "التنزيلات"), trailing: "\(downloads.items.count)")
        }
            .frame(maxWidth: .infinity)
            .padding(4)
            .appsGlassCapsule()
            .environment(\.layoutDirection, .leftToRight)
    }

    private func segButton(_ s: AppsSegment, title: String, trailing: String) -> some View {
        Button {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { segment = s }
        } label: {
            VStack(spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                    .lineLimit(1).minimumScaleFactor(0.7).allowsTightening(true)
                Text(trailing)
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(segment == s ? MirsaPalette.onAccent.opacity(0.9)
                                                  : MirsaPalette.textPrimary.opacity(0.62))
            }
            // Theme tokens instead of hardcoded white: white labels vanished on
            // the light themes, and on dark themes onAccent is tuned to the accent fill.
            .foregroundStyle(segment == s ? MirsaPalette.onAccent
                                          : MirsaPalette.textPrimary.opacity(0.78))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background {
                if segment == s {
                    Capsule()
                        .fill(MirsaPalette.accentGradient)
                        .opacity(0.9)
                        .matchedGeometryEffect(id: "seg", in: segNS)
                        .shadow(color: MirsaPalette.accent.opacity(0.45), radius: 8, y: 3)
                }
            }
        }
        .buttonStyle(.mirsaPress)
        .frame(minWidth: 0, maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    /// Global overlay steps aside only when the cancellable tile is actually visible (list home, current segment).
    private var operationOnTile: Bool {
        guard !homeLayout, segment != .downloads else { return false }
        let ids = Set(currentApps.map(\.id))
        return progressState.entries.values.contains { $0.canCancel && $0.appID.map(ids.contains) == true }
    }
    private func launchIfIdle(_ app: ManagedApp) {
        if progressState.entry(for: app.id) == nil { store.launch(app) }
    }
    /// Apps of the selected segment, before the search text, sort order and expiry-bucket filter.
    private var segmentApps: [ManagedApp] {
        hiddenStore.visible(segment == .container ? store.containerApps : store.realApps, ns: .main, id: { $0.id })
    }
    /// Real Apps: the visible segment filtered by the dashboard bucket and the search
    /// text, then ordered by the selected sort (AppsSearchSort.swift). Container apps
    /// keep the store's own order.
    private var currentApps: [ManagedApp] {
        let visible = segmentApps
        guard segment == .real else { return visible }
        var list = visible
        if let bucket = realBucketFilter {
            list = list.filter { AppsSearchSort.bucket(daysLeft: $0.daysLeft) == bucket }
        }
        list = AppsSearchSort.filter(list, query: realSearchText)
        return AppsSearchSort.sorted(list, by: realSort)
    }

    private var realQueryIsEmpty: Bool {
        realSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder
    private var grid: some View {
        if segment == .downloads {
            DownloadsList(store: store)
        } else if segmentApps.isEmpty {
            noAppsCard
        } else if currentApps.isEmpty {
            noMatchingAppsCard
        } else {
            LazyVGrid(columns: columns, spacing: 22) {
                ForEach(Array(currentApps.enumerated()), id: \.element.id) { index, app in
                    AppTile(app: app)
                        .mirsaMotionStagger(index: index)
                        .onTapGesture { launchIfIdle(app) }
                        .contextMenu { menu(for: app) }
                }
            }
        }
    }

    /// No app is installed in this segment yet (the original empty card).
    private var noAppsCard: some View {
        ContentUnavailableView {
            Label(L.t("empty.title"), systemImage: segment == .container ? "shippingbox" : "app.badge")
                .foregroundStyle(MirsaPalette.textPrimary)
        } description: {
            Text(segment == .container ? L.t("empty.container") : L.t("empty.real"))
                .foregroundStyle(MirsaPalette.textPrimary.opacity(0.7))
                .accessibilityIdentifier("apps-empty-description")
        } actions: {
            Button { showPicker = true } label: {
                Label(L.t("empty.import"), systemImage: "square.and.arrow.down")
                    .font(.headline)
                    .padding(.horizontal, 8)
            }
            .buttonStyle(.mirsaPrimary)
        }
        .padding(.vertical, 30)
        .frame(maxWidth: .infinity)
        .appsGlass(cornerRadius: 28)
    }

    /// Real apps exist, but the search text and/or the bucket filter hide them all:
    /// a clean empty state with a way back (Clear search / Show all apps).
    private var noMatchingAppsCard: some View {
        ContentUnavailableView {
            Label(realQueryIsEmpty ? SigningExpiryCopy.noAppsInGroup : SigningExpiryCopy.noAppsMatch,
                  systemImage: "line.3.horizontal.decrease.circle")
                .foregroundStyle(MirsaPalette.textPrimary)
        } description: {
            Text(noMatchingAppsText)
                .foregroundStyle(MirsaPalette.textPrimary.opacity(0.7))
                .accessibilityIdentifier("apps-no-matches-description")
        } actions: {
            if !realSearchText.isEmpty {
                Button { realSearchText = "" } label: {
                    Label(SigningExpiryCopy.clearSearch, systemImage: "xmark.circle")
                        .font(.headline)
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.mirsaPrimary)
                .accessibilityIdentifier("apps-clear-search")
            }
            if realBucketFilter != nil {
                Button { realBucketFilter = nil } label: {
                    Label(SigningExpiryCopy.showAllApps, systemImage: "square.grid.2x2")
                        .font(.headline)
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.mirsaPrimary)
                .accessibilityIdentifier("apps-clear-bucket-filter")
            }
        }
        .padding(.vertical, 30)
        .frame(maxWidth: .infinity)
        .appsGlass(cornerRadius: 28)
        .accessibilityIdentifier("apps-no-matches")
    }

    private var noMatchingAppsText: String {
        guard realQueryIsEmpty else { return SigningExpiryCopy.tryAnotherQuery }
        // Visible apps only, the same list the dashboard counts and the grid filters.
        if AppsSearchSort.onlyMirsaInGroup(visibleApps: segmentApps,
                                           ownDaysLeft: AppsSearchSort.daysLeft(until: store.ownExpiry),
                                           selectedBucket: realBucketFilter) {
            return SigningExpiryCopy.onlyMirsaInGroup
        }
        return SigningExpiryCopy.noAppsMatchFilter
    }

    @ViewBuilder
    private func menu(for app: ManagedApp) -> some View {
        Button { launchIfIdle(app) } label: { Label(L.t("menu.open"), systemImage: "arrow.up.forward.app") }
        if app.location == .container {
            containerMenu(for: app)
        } else {
            Button { Task { await store.move(app, to: .container, vm: vm) } } label: {
                Label(L.t("menu.toContainer"), systemImage: "shippingbox")
            }
            Button { Task { await store.refresh(app, vm: vm) } } label: { Label(L.t("menu.refresh"), systemImage: "arrow.clockwise") }
        }
        Button { infoApp = app } label: { Label(L.t("menu.info"), systemImage: "info.circle") }
        Button {
            if !hiddenStore.hide(HiddenAppID(.main, app.id)) {
                if hiddenStore.health == .faulted { shortcutError = personalText("Hidden apps are unavailable right now. Nothing was hidden.", "التطبيقات المخفية مو متاحة هلأ. ما انخفى شي.") }
                else { pendingHideID = app.id; showCalculator = true }
            }
        } label: { Label(tr("Hide", "إخفاء"), systemImage: "eye.slash") }
        Divider()
        Button(role: .destructive) { Task { await store.delete(app, vm: vm) } } label: {
            Label(L.t("menu.delete"), systemImage: "trash")
        }
        if app.location == .real {
            Button { recordRecoveryApp = app } label: {
                Label(tr("Already deleted from iPhone…", "محذوف من الآيفون…"), systemImage: "list.bullet")
            }
            .disabled(store.busy != nil || store.pendingInstallInProgress)
        }
    }

    @ViewBuilder
    private func containerMenu(for app: ManagedApp) -> some View {
        Button {
            if progressState.entry(for: app.id) == nil { store.launch(app, jitTargetHost: vm.deviceIP) }
        } label: {
            Label(personalText("Launch with JIT (Wi-Fi)", "تشغيل مع JIT (واي فاي)"), systemImage: "bolt")
        }
        .disabled(store.busy != nil || store.pendingInstallInProgress)

        Button { tweaksApp = app } label: {
            Label(personalText("Tweaks", "التويكس"), systemImage: "puzzlepiece.extension")
        }
        .disabled(store.busy != nil || store.pendingInstallInProgress)

        Button { Task { await store.move(app, to: .real, vm: vm) } } label: {
            Label(L.t("menu.toReal"), systemImage: "iphone.and.arrow.forward")
        }
        .disabled(store.slotsLeft == 0)
        Button { Task { _ = await store.resign(app) } } label: { Label(L.t("menu.resign"), systemImage: "signature") }
        notesMenu(for: app)
        Button {
            let bundleID = app.id
            let root = AppsStore.dataDir(bundleID)
            Task {
                do {
                    let output = try await Task.detached {
                        try MirsaGuestFileInventory.export(bundleID: bundleID, guestRoot: root)
                    }.value
                    notesRepairMessage = tr("File list saved in Documents/Diagnostics/", "تم حفظ قائمة الملفات في Documents/Diagnostics/") + output.lastPathComponent
                } catch {
                    notesRepairMessage = tr("Could not export the file list. Guest data was not changed.", "تعذر تصدير قائمة الملفات. لم تتغير بيانات التطبيق.")
                }
            }
        } label: { Label(tr("Export file list", "تصدير قائمة الملفات"), systemImage: "doc.text.magnifyingglass") }
        .disabled(store.busy != nil)
        Button {
            guard !diagnosticExporting else { return }
            diagnosticExporting = true
            let selectedTargets = [app.id] + store.apps.map(\.id)
            Task {
                defer { diagnosticExporting = false }
                do {
                    let output = try await Task.detached {
                        try GuestProvenanceDiagnostic.export(targets: selectedTargets)
                    }.value
                    diagnosticShareURL = output
                } catch {
                    notesRepairMessage = tr("Could not export guest diagnostics. Guest data was not changed.", "تعذر تصدير تشخيص الحاوية. لم تتغير بيانات التطبيق.")
                }
            }
        } label: { Label(tr("Export guest diagnostics", "تصدير تشخيص الحاوية"), systemImage: "stethoscope") }
        .disabled(store.busy != nil || diagnosticExporting)
        Button { backupApp = app } label: { Label(tr("Data backups", "نسخ البيانات"), systemImage: "externaldrive") }
        Button { shortcutError = HomeShortcut.add(app) } label: {
            Label(tr("Add to Home Screen", "إضافة للشاشة الرئيسية"), systemImage: "plus.app")
        }
    }

    @ViewBuilder
    private func notesMenu(for app: ManagedApp) -> some View {
        notesRepairMenu(for: app)
    }

    @ViewBuilder
    private func notesRepairMenu(for app: ManagedApp) -> some View {
        if app.id != "com.burbn.instagram" {
        Button {
            do {
                let plan = try MirsaGuestNotesRepair.preview(root: AppsStore.dataDir(app.id))
                if plan.files.isEmpty {
                    notesRepairMessage = tr("No eligible Notes cache files found. Nothing changed.",
                                            "لم يتم العثور على ملفات كاش Notes مؤهلة. لم يتغير شيء.")
                } else { notesRepairPlan = plan }
            } catch {
                notesRepairMessage = tr("Could not inspect the cache. Nothing changed.",
                                        "تعذر فحص الكاش. لم يتغير شيء.")
            }
        } label: { Label(tr("Repair cache", "إصلاح الكاش"), systemImage: "wrench.and.screwdriver") }
        .disabled(store.busy != nil)
        Button {
            do {
                let plan = try MirsaGuestNotesRepair.previewRestore(root: AppsStore.dataDir(app.id))
                if plan.files.isEmpty {
                    notesRepairMessage = tr("No recorded quarantines can be restored. Existing files are kept unchanged.",
                                            "لا توجد ملفات معزولة قابلة للاسترجاع. الملفات الموجودة تبقى دون تغيير.")
                } else { notesRepairPlan = plan }
            } catch {
                notesRepairMessage = tr("Could not inspect quarantines. Nothing changed.", "تعذر فحص الملفات المعزولة. لم يتغير شيء.")
            }
        } label: { Label(tr("Restore", "استرجاع"), systemImage: "arrow.uturn.backward") }
        .disabled(store.busy != nil)
        }
    }

    private var fab: some View {
        Menu {
            MirsaAddMenu(onFiles: { showPicker = true }, onLink: { showURLImport = true }, onBrowser: { showBrowser = true })
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(MirsaPalette.onAccent)
                .frame(width: 58, height: 58)
                .background(Circle().fill(MirsaPalette.accentGradient))
                .overlay(Circle().strokeBorder(MirsaPalette.textPrimary.opacity(0.28), lineWidth: 1))
                .shadow(color: MirsaPalette.accent.opacity(0.5), radius: 14, y: 6)
        }
            .buttonStyle(.mirsaPress)
            .accessibilityIdentifier("apps-fab")
            .accessibilityLabel(L.t("empty.import"))
    }

    @ViewBuilder
    private var toast: some View {
        if let t = store.toast {
            Text(t)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MirsaPalette.textPrimary)
                .padding(.horizontal, 18).padding(.vertical, 10)
                .appsGlassCapsule(tint: .green)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task {
                    try? await Task.sleep(nanoseconds: 2_200_000_000)
                    withAnimation { store.toast = nil }
                }
        }
    }

    private func refreshAll() {
        Task {
            await AutoUpdateRunner.runAll(vm: vm, minimumInterval: 0)
            let result = await MirsaRenewalCoordinator.run(store: store, vm: vm)
            if !result.succeeded { store.error = result.message }
        }
    }
}

// MARK: - Hero card

struct HeroCard: View {
    @ObservedObject var store: AppsStore
    let onSignIn: () -> Void
    let onRefresh: () -> Void

    private var days: Int? {
        AppsSearchSort.daysLeft(until: store.nextRenewal)
    }

    private var canRenew: Bool { store.account != nil || store.hasSavedLogin }

    var body: some View {
        // Compact account card: the renewal ring leads, the account and its Renew action
        // share one row, and the two weekly quotas sit side by side with bars that fill
        // by what is still left.
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                RenewalRing(days: days, size: 52)

                VStack(alignment: .leading, spacing: 2) {
                    Text(store.account != nil ? L.t("hero.active") : (store.savedDeveloperEmail != nil
                         ? tr("Saved Apple ID", "Apple ID محفوظ")
                         : L.t("hero.signedOut")))
                        .font(.headline)
                        .foregroundStyle(MirsaPalette.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if let email = store.account?.email ?? store.savedDeveloperEmail {
                        Text(email)
                            .font(.caption)
                            .foregroundStyle(MirsaPalette.textPrimary.opacity(0.65))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button(action: canRenew ? onRefresh : onSignIn) {
                    Label(canRenew ? L.t("hero.refresh") : L.t("hero.signIn"),
                          systemImage: canRenew ? "arrow.clockwise" : "person.crop.circle")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(MirsaPalette.textPrimary)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 12).padding(.vertical, 8)
                }
                .buttonStyle(.mirsaPress)
                .appsGlassCapsule(tint: MirsaPalette.accent)
            }

            if MirsaTokenHandoff.enabled {
                Button { MirsaTokenHandoff.shared.present() } label: {
                    Label(MirsaTokenHandoffStrings.title, systemImage: "lock.shield")
                        .font(.caption.weight(.semibold))
                }.buttonStyle(.mirsaPress)
            }

            HStack(spacing: 10) {
                if let a = store.account, let avail = a.appIDsAvailable, let max = a.appIDsMax {
                    HeroQuota(label: L.t("hero.appIDs.label"), left: avail, total: max,
                              spoken: L.f("hero.appIDs", avail, max))
                }
                HeroQuota(label: L.t("hero.slots.label"), left: store.slotsLeft, total: store.realLimit,
                          spoken: L.f("hero.slots", store.slotsLeft, store.realLimit))
            }
        }
            .padding(14)
        // The root dock stays fixed LTR; only the localized account card mirrors.
            .environment(\.layoutDirection, (L.lang == .arabic || L.lang == .sorani) ? .rightToLeft : .leftToRight)
            .appsGlass(cornerRadius: 26, tint: MirsaPalette.accent)
    }
}

/// One weekly quota on the account card: its name, "left of total", and a bar whose
/// filled part is the share still left (9 of 10 is nearly full; 1 of 3 is a third).
/// Turns amber when one or none is left.
struct HeroQuota: View {
    @Environment(\.layoutDirection) private var layoutDirection
    let label: String
    let left: Int
    let total: Int
    let spoken: String

    private var fraction: Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, Double(left) / Double(total)))
    }
    private var low: Bool { left <= 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(MirsaPalette.textPrimary.opacity(0.66))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(L.f("hero.count", left, total))
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(MirsaPalette.textPrimary)
                .lineLimit(1)
            GeometryReader { geo in
                let fillWidth = geo.size.width * fraction
                let rtl = layoutDirection == .rightToLeft
                // Drawing isolated in forced LTR: physical left-to-right HStack, so no double mirroring.
                HStack(spacing: 0) {
                    if rtl { Spacer(minLength: 0) }
                    Capsule()
                        .fill(LinearGradient(colors: low
                                             ? [Color(red: 0.96, green: 0.62, blue: 0.04), Color(red: 0.98, green: 0.75, blue: 0.14)]
                                             : [MirsaPalette.accent, Color(red: 0.13, green: 0.83, blue: 0.93)],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: fillWidth, height: geo.size.height)
                    if !rtl { Spacer(minLength: 0) }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .background(Capsule().fill(MirsaPalette.textPrimary.opacity(0.10)))
                .environment(\.layoutDirection, .leftToRight)
            }
            .frame(height: 5)
        }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(MirsaPalette.textPrimary.opacity(0.06))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(MirsaPalette.textPrimary.opacity(0.07), lineWidth: 1))
        }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
    }
}

struct RenewalRing: View {
    let days: Int?
    var size: CGFloat = 64
    var body: some View {
        let fraction = days.map { min(1, Double($0) / 7.0) } ?? 0
        let color: Color = (days ?? 7) <= 1 ? .red : ((days ?? 7) <= 3 ? .orange : Color(red: 0.4, green: 0.9, blue: 0.7))
        ZStack {
            Circle().stroke(MirsaPalette.textPrimary.opacity(0.12), lineWidth: size < 60 ? 5 : 6)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(AngularGradient(colors: [color.opacity(0.6), color], center: .center),
                        style: StrokeStyle(lineWidth: size < 60 ? 5 : 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: color.opacity(0.6), radius: 6)
            VStack(spacing: -2) {
                Text(days.map(String.init) ?? "–")
                    .font(.system(size: size < 60 ? 18 : 20, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(MirsaPalette.textPrimary)
                Text(L.t("hero.days"))
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(MirsaPalette.textPrimary.opacity(0.6))
            }
        }
            .frame(width: size, height: size)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(days ?? 0) \(L.t("hero.days")) \(L.t("hero.renews"))")
    }
}

// MARK: - Tile

struct AppTile: View {
    let app: ManagedApp
    @AppStorage(MirsaTheme.key) private var theme = MirsaTheme.liquid.rawValue
    private var liquid: Bool { MirsaTheme.from(theme).usesCompactGrid }
    // Cached decode (revalidated by file date): the grid re-renders on every progress tick,
    // and reading + decoding the PNG from disk in body made scrolling stutter.
    private var icon: UIImage? { MirsaIconCache.image(id: app.id, path: AppsStore.iconURL(app.id).path) }
    @ObservedObject private var progress = MirsaOperationProgress.shared
    private var iconSize: CGFloat { liquid ? 60 : 68 }
    private var iconRadius: CGFloat { iconSize * 0.225 }
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        let img = icon
        let tint = IconTint.color(for: app.id, image: img)
        VStack(spacing: 8) {
            ZStack {
                Group {
                    if let img {
                        Image(uiImage: img).resizable().scaledToFill()
                    } else {
                        ZStack {
                            LinearGradient(colors: [tint, tint.opacity(0.5)], startPoint: .top, endPoint: .bottom)
                            Text(String(app.name.prefix(1)))
                                .font(.system(size: 28, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                        }
                    }
                }
                .frame(width: iconSize, height: iconSize)
                .clipShape(RoundedRectangle(cornerRadius: iconRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: iconRadius, style: .continuous).strokeBorder(MirsaPalette.textPrimary.opacity(0.15), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.35), radius: 8, y: 5)
            }
            // The icon stands on its own, like on the Home Screen; no glass tile around it.
            // The outer frame keeps the grid rhythm and the badge position unchanged.
            .frame(width: liquid ? 68 : 78, height: liquid ? 68 : 78)
            .overlay { operationOverlay }
            // Drawn after the operation overlay and nudged above the corner:
            // the install/progress overlay used to paint over the badge and
            // cut it in half during a bulk renew.
            .overlay(alignment: .topTrailing) { badges }

            Text(app.name)
                .font(.caption.weight(.semibold))
                .foregroundStyle(MirsaPalette.textPrimary)
                .lineLimit(1)
                .frame(maxWidth: liquid ? 82 : 96)
        }
            .contentShape(Rectangle())
            .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var operationOverlay: some View {
        if let e = progress.entry(for: app.id) {
            ZStack {
                RoundedRectangle(cornerRadius: iconRadius, style: .continuous).fill(.black.opacity(0.92)).frame(width: iconSize, height: iconSize)
                MirsaAmbientHarbor(active: (e.fraction ?? 0) < 1)
                    .frame(width: iconSize, height: iconSize)
                    .clipShape(RoundedRectangle(cornerRadius: iconRadius, style: .continuous))
                    .opacity(0.55)
                MirsaLiquidProgress(value: e.fraction, diameter: 48)
                if e.canCancel {
                    Button { progress.cancel(e.id) } label: {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(MirsaPalette.textPrimary)
                            .frame(width: 44, height: 44).contentShape(Rectangle()).offset(x: 19, y: 19)
                    }.buttonStyle(.mirsaPress).accessibilityLabel(tr("Cancel download", "إلغاء التنزيل")).accessibilityAddTraits(.isButton)
                }
            }
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(progressLabel(e))
        }
    }

    private func progressLabel(_ e: MirsaOperationProgress.Entry) -> String {
        if let stageLabel = e.stageLabel {
            return stageLabel + (e.fraction.map { " \(Int($0 * 100))%" } ?? "")
        }
        let phase: String
        switch e.phase {
        case .downloading: phase = tr("Downloading", "جاري التنزيل")
        case .preparing: phase = tr("Preparing", "جاري التحضير")
        case .signing: phase = tr("Signing", "جاري التوقيع")
        case .installing: phase = tr("Installing", "جاري التثبيت")
        case .updating: phase = tr("Updating", "جاري التحديث")
        }
        let pct = e.fraction.map { " \(Int($0 * 100))%" } ?? ""
        return app.name + ", " + phase + pct + (e.canCancel ? "" : ", " + tr("cannot be cancelled", "ما بيتلغى"))
    }

    @ViewBuilder
    private var badges: some View {
        if app.location == .real {
            HStack(spacing: 3) {
                if app.wantsNotifications {
                    Image(systemName: "bell.fill").font(.system(size: 9, weight: .bold))
                }
                if let d = app.daysLeft {
                    Text(L.f("badge.days", d)).font(.system(size: 10, weight: .bold).monospacedDigit())
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(Capsule().fill((app.daysLeft ?? 7) <= 2 ? Color.red : Color(red: 0.3, green: 0.45, blue: 1)))
            .fixedSize()
            .zIndex(1)
            // Sit above the icon's corner instead of digging into it; the nudge
            // outward follows the layout direction because topTrailing mirrors in RTL.
            .offset(x: layoutDirection == .rightToLeft ? -2 : 2, y: -9)
        }
    }
}

// MARK: - Small views

struct WarningPill: View {
    let icon: String
    let text: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(.orange)
            Text(text).font(.caption.weight(.medium)).foregroundStyle(MirsaPalette.textPrimary.opacity(0.85))
            Spacer(minLength: 0)
        }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .appsGlass(cornerRadius: 16, tint: .orange)
    }
}

struct BusyOverlay: View {
    let text: String
    let progress: Double
    var isDownloading = false
    var hasKnownSize = false
    var onCancel: (() -> Void)? = nil
    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            ZStack {
                MirsaAmbientHarbor(active: true)
                    .frame(width: 240, height: 240)
                    // Low Power Mode / Reduce Motion render the calm fallback;
                    // crop it to a circle so no hard 240×240 square shows.
                    .clipShape(Circle())
            }
            VStack(spacing: 14) {
                MirsaLiquidProgress(value: isDownloading && !hasKnownSize ? nil : (progress > 0 ? progress : nil), diameter: 112)
                Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(MirsaPalette.textPrimary)
                if isDownloading, let onCancel {
                    Button(action: onCancel) {
                        Text(tr("Cancel", "إلغاء"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(MirsaPalette.textPrimary)
                            .frame(width: 160).padding(.vertical, 10)
                            .background(MirsaPalette.textPrimary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.mirsaPress)
                }
            }
            .padding(28)
            .appsGlass(cornerRadius: 26)
        }
            .transition(.opacity)
    }
}

// MARK: - Install choice

struct InstallChoiceSheet: View {
    let pending: PendingImport
    @ObservedObject var store: AppsStore
    var onPersonal: (() -> Void)? = nil
    let onChoose: (AppLocation) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var showEditor = false
    private var current: PendingImport { store.pending ?? pending }
    @State private var showLogin = false
    @State private var afterLogin: AppLocation?
    @State private var showCertificate = false
    @State private var showCertificateLog = false
    @State private var certificateSelectionPending = false
    @State private var certificateChosen: PersonalIdentityVault.SavedIdentity?
    @ObservedObject private var certificateSigning = PersonalSigningOperation.shared
    @State private var savingPersonal = false
    /// #48: while the default certificate is being resolved, and the error /
    /// kept IPA a failed direct install hands to the chooser.
    @State private var resolvingDefault = false
    @State private var certificateError: String?
    @State private var certificateRetainedURL: URL?
    @EnvironmentObject private var vm: AppViewModel
    @State private var resolvingContainerConflict = false

    var body: some View { loginPresentation }

    private var choiceLayout: some View {
        ZStack {
            AuroraBackground().ignoresSafeArea(edges: .bottom)
            ScrollView {
                VStack(spacing: 18) {
                    Capsule().fill(MirsaPalette.textPrimary.opacity(0.3)).frame(width: 40, height: 5).padding(.top, 8)
                    appHeader
                    if let status = store.pendingInstallMessage ?? store.error {
                        Text(status).font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("install-choice-status")
                    }
                    if store.pendingInstallInProgress || resolvingContainerConflict { ProgressView() }
                    editIPAButton


                    containerChoice

                    alternativeChoices

                    Button(L.t("choice.cancel")) { store.cancelPending(); dismiss() }
                        .disabled(certificateSigning.running)
                        .font(.headline)
                        .foregroundStyle(MirsaPalette.textPrimary.opacity(0.8))
                        .padding(.vertical, 8)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 30)
            }
        }
    }

    private var choiceAppearance: some View {
        choiceLayout
            .presentationBackground { AuroraBackground().ignoresSafeArea(edges: .bottom) }
            .preferredColorScheme(MirsaPalette.scheme)
            .environment(\.layoutDirection, .leftToRight)
            .interactiveDismissDisabled(savingPersonal || certificateSigning.running)
            .disabled(savingPersonal)
            .onChange(of: store.error) { _, error in
            if error != nil { savingPersonal = false }
        }
    }

    private var certificatePresentations: some View {
        choiceAppearance
            .fullScreenCover(isPresented: $showCertificateLog, onDismiss: {
            if certificateSelectionPending {
                certificateSelectionPending = false
                showCertificate = true
            }
        }) {
            ProjectInstallLogView(signing: certificateSigning, projectID: current.id, appName: current.name) {
                showCertificateLog = false
            }
        }
            .sheet(isPresented: $showCertificate, onDismiss: {
            if let identity = certificateChosen {
                certificateChosen = nil
                installWithCertificate(identity: identity)
            }
        }) {
            CertificateInstallSheet(pending: current, store: store, onDone: {
                store.cancelPending()
                dismiss()
            }, initialMessage: certificateError, initialRetainedURL: certificateRetainedURL, onSelect: { identity in
                certificateChosen = identity
                showCertificate = false
            })
        }
    }

    private var editorPresentation: some View {
        certificatePresentations
            .sheet(isPresented: $showEditor) {
            IPAEditorView(pending: current, store: store)
        }
            .task {
            // A Mirsa AI «Inject» choice opens the editor with its tweak already checked.
            if store.injectTweakIDs != nil || current.replacingContainerID != nil { showEditor = true }
        }
    }

    private var conflictPresentation: some View {
        editorPresentation
            .alert(
            conflictTitle,
            isPresented: conflictPresented,
            presenting: store.containerInstallConflict
        ) { conflict in
            Button(tr("Replace existing app, keep its data", "استبدال التطبيق الحالي مع إبقاء بياناته")) {
                resolveContainerConflict(.replaceKeepingData)
            }
            .disabled(!conflict.canReplaceKeepingData)
            Button(tr("Install a separate copy with new data", "تثبيت نسخة منفصلة ببيانات جديدة")) {
                resolveContainerConflict(.newIsolated)
            }
            Button(tr("Cancel", "إلغاء"), role: .cancel) {
                resolveContainerConflict(.cancel)
            }
        } message: { conflict in
            Text(conflictDescription(conflict))
        }
    }

    private var loginPresentation: some View {
        conflictPresentation
            .interactiveDismissDisabled(store.pendingInstallInProgress || resolvingContainerConflict)
            .sheet(isPresented: $showLogin, onDismiss: {
            if let l = afterLogin, store.account != nil {
                afterLogin = nil
                onChoose(l)
            }
        }) {
            LoginSheet(store: store)
                .mirsaSheetBackground()
        }
    }

    private var conflictTitle: String { tr("This container already exists", "الحاوية موجودة مسبقاً") }
    private var conflictPresented: Binding<Bool> {
        // The conflict is resolved only by an explicit choice, never sheet dismissal.
        Binding<Bool>(get: { store.containerInstallConflict != nil }, set: { _ in })
    }
    private func conflictDescription(_ conflict: ContainerInstallConflict) -> String {
        let explanation: String = tr("Replacing keeps this exact guest’s data. A separate copy uses an isolated identity and new data. Cancel changes nothing.",
            "الاستبدال بيحافظ على بيانات هالحاوية نفسها. النسخة المنفصلة إلها هوية وبيانات جديدة. الإلغاء ما بيغيّر شي.")
        return [conflict.incomingName, conflict.existingID, explanation].joined(separator: "\n")
    }

    @ViewBuilder
    private var editIPAButton: some View {
        Button { showEditor = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "slider.horizontal.3").font(.title3)
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr("Edit IPA & inject tweaks", "تعديل التطبيق والتويكس")).font(.headline)
                    Text(SigningSoundText.text(.editSubtitle))
                        .font(.caption).foregroundStyle(MirsaPalette.textPrimary.opacity(0.6))
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
            }
            .foregroundStyle(MirsaPalette.textPrimary).padding(16).appsGlass(cornerRadius: 22, tint: .purple)
        }
            .buttonStyle(.mirsaPress)
            .disabled(store.busy != nil)
    }

    @ViewBuilder
    private var containerChoice: some View {
        optionCard(selected: true,
                   icon: "shippingbox.fill", iconTint: Color(red: 0.5, green: 0.4, blue: 1),
                   title: current.replacingContainerID == nil ? L.t("choice.container") : tr("Confirm re-signing", "تأكيد إعادة التوقيع"),
                   sub: current.replacingContainerID == nil ? L.t("choice.containerSub") : tr("Replace this app only. Keep the existing guest data container.", "استبدال التطبيق نفسه فقط، مع إبقاء مجلد بياناته الحالي."),
                   trailing: "∞", disabled: false) {
            dismissThen(.container)
        }
    }

    @ViewBuilder
    private var alternativeChoices: some View {
        if current.replacingContainerID == nil {
        optionCard(selected: false,
                   icon: "app.badge.fill", iconTint: Color(red: 0.2, green: 0.65, blue: 0.95),
                   title: L.t("choice.real"), sub: L.f("choice.realSub", store.realLimit),
                   trailing: "\(store.slotsLeft)/\(store.realLimit)", disabled: store.slotsLeft == 0) {
            dismissThen(.real)
        }

        optionCard(selected: false,
                   icon: "key.fill", iconTint: Color(red: 0.95, green: 0.7, blue: 0.2),
                   title: personalText("Install with certificate", "تثبيت عبر الشهادة"),
                   sub: personalText("Saved P12, no Apple ID. ∞ does not bypass certificate, profile or device limits.", "شهادتك المحفوظة، بدون Apple ID. علامة ∞ ما بتتجاوز حدود الشهادة أو البروفايل أو الجهاز."),
                   trailing: "∞", disabled: (store.busy != nil && !certificateSigning.running) || resolvingDefault) {
            installWithCertificate()
        }
            .onChange(of: showCertificate) { _, shown in
            if !shown { certificateError = nil; certificateRetainedURL = nil }
        }
        if resolvingDefault { ProgressView() }
        if let onPersonal {
            optionCard(selected: false, icon: "square.stack.3d.up.fill", iconTint: .teal,
                       title: tr("Certificate Library", "مكتبة الشهادة", ckb: "کتێبخانەی بڕوانامە", kmr: "Pirtûkxaneya sertîfîkayê"),
                       sub: tr("Save only. No Apple ID or installation.", "حفظ فقط، بدون Apple ID أو تثبيت."),
                       trailing: "+", disabled: store.busy != nil || savingPersonal) {
                store.error = nil
                savingPersonal = true
                onPersonal()
            }
        }
        if savingPersonal { ProgressView() }

        choiceNotes

        }
    }

    private var choiceNotes: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "bell.badge.fill").foregroundStyle(.yellow)
                Text(L.t("choice.note")).font(.footnote).foregroundStyle(MirsaPalette.textPrimary.opacity(0.85))
            }
            Divider().overlay(.white.opacity(0.15))
            Label(L.f("choice.slots", store.slotsLeft, store.realLimit), systemImage: "square.grid.3x3.fill")
                .font(.caption.weight(.medium)).foregroundStyle(MirsaPalette.textPrimary.opacity(0.75))
            if let a = store.account, let avail = a.appIDsAvailable, let max = a.appIDsMax {
                Label(L.f("choice.appIDs", avail, max), systemImage: "number.circle.fill")
                    .font(.caption.weight(.medium)).foregroundStyle(MirsaPalette.textPrimary.opacity(0.75))
            }
            if store.slotsLeft == 0 {
                Label(L.t("choice.full"), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .appsGlass(cornerRadius: 22)
    }

    private func resolveContainerConflict(_ choice: ContainerInstallConflictChoice) {
        guard !resolvingContainerConflict, !store.pendingInstallInProgress else { return }
        resolvingContainerConflict = true
        Task { @MainActor in
            _ = await store.resolveContainerInstallConflict(choice, vm: vm)
            resolvingContainerConflict = false
        }
    }

    private func dismissThen(_ l: AppLocation) {
        guard store.busy == nil, !store.pendingInstallInProgress, !resolvingContainerConflict,
              store.containerInstallConflict == nil, !certificateSigning.running,
              current.replacingContainerID == nil || l == .container else { return }
        if store.account == nil && !store.hasSavedLogin {
            afterLogin = l
            showLogin = true
        } else {
            onChoose(l)
        }
    }

    /// Sounds are edited once through the purple IPA editor, before any install type.
    private func installWithCertificate(identity: PersonalIdentityVault.SavedIdentity? = nil) {
        guard current.replacingContainerID == nil else { return }
        if certificateSigning.running {
            if certificateSigning.state?.projectID == current.id { showCertificateLog = true }
            return
        }
        guard store.busy == nil else { return }
        certificateError = nil; certificateRetainedURL = nil
        let imported = current
        // Create the same production log state synchronously, before resolving
        // protected certificate storage. No intermediate spinner or picker.
        certificateSigning.start(projectID: imported.id, title: imported.name,
            input: imported.originalIPA, material: identity?.material, pairingPath: "",
            options: CertificateInstall.signingOptions(appID: imported.bundleID),
            certificateSlotID: identity?.id, pendingImport: imported, importStore: store, selectionRequired: {
                if showCertificateLog {
                    certificateSelectionPending = true
                    showCertificateLog = false
                } else { showCertificate = true }
            })
        showCertificateLog = true
    }

    private var appHeader: some View {
        HStack(spacing: 14) {
            Group {
                if let i = current.icon { Image(uiImage: i).resizable().scaledToFill() }
                else { Color.purple.overlay(Text(String(current.name.prefix(1))).font(MirsaFont.sheetTitle).foregroundStyle(.white)) }
            }
            .frame(width: 72, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
            .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
            VStack(alignment: .leading, spacing: 4) {
                Text(L.f("choice.title", current.name)).font(.title3.bold()).foregroundStyle(MirsaPalette.textPrimary)
                Text("\(current.version) · \(ByteCountFormatter.string(fromByteCount: current.sizeBytes, countStyle: .file))")
                    .font(.subheadline).foregroundStyle(MirsaPalette.textPrimary.opacity(0.65))
                Text(current.bundleID).font(.caption2).foregroundStyle(MirsaPalette.textPrimary.opacity(0.45)).lineLimit(1)
            }
            Spacer()
        }
            .padding(16)
            .appsGlass(cornerRadius: 24)
    }

    private func optionCard(selected: Bool, icon: String, iconTint: Color, title: String, sub: String,
                            trailing: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(iconTint.gradient))
                    .shadow(color: iconTint.opacity(0.6), radius: 10)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline).foregroundStyle(MirsaPalette.textPrimary)
                    Text(sub).font(.caption).foregroundStyle(MirsaPalette.textPrimary.opacity(0.65))
                }
                Spacer()
                Text(trailing)
                    .font(.system(.title3, design: .rounded).weight(.bold).monospacedDigit())
                    .foregroundStyle(MirsaPalette.textPrimary.opacity(0.9))
            }
            .padding(16)
            .appsGlass(cornerRadius: 22, tint: selected ? iconTint : nil)
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(selected ? iconTint.opacity(0.8) : .clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.mirsaPress)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
    }
}

// MARK: - Login

struct LoginSheet: View {
    @ObservedObject var store: AppsStore
    @Environment(\.dismiss) private var dismiss
    @State private var email = Keychain.savedEmail ?? ""
    @State private var password = ""

    var body: some View {
        ZStack {
            AuroraBackground()
            VStack(spacing: 18) {
                Image(systemName: "apple.logo")
                    .font(.system(size: 40))
                    .foregroundStyle(MirsaPalette.textPrimary)
                    .padding(.top, 30)
                Text(L.t("login.title")).font(MirsaFont.sheetTitle).foregroundStyle(MirsaPalette.textPrimary)
                Text(L.t("login.sub"))
                    .font(.subheadline).multilineTextAlignment(.center)
                    .foregroundStyle(MirsaPalette.textPrimary.opacity(0.7))

                VStack(spacing: 0) {
                    TextField(L.t("login.email"), text: $email)
                        .textContentType(.username)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(14)
                    Divider().overlay(.white.opacity(0.15))
                    SecureField(L.t("login.password"), text: $password)
                        .textContentType(.password)
                        .padding(14)
                }
                .foregroundStyle(MirsaPalette.textPrimary)
                .appsGlass(cornerRadius: 18)

                Button {
                    Task {
                        await store.signIn(email: email.trimmingCharacters(in: .whitespaces), password: password)
                        if store.account != nil { dismiss() }
                    }
                } label: {
                    Text(L.t("login.button")).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.mirsaPrimary)
                .disabled(email.isEmpty || password.isEmpty || store.busy != nil)

                if store.busy != nil { ProgressView().tint(.white) }

                Text(L.t("login.privacy"))
                    .font(.caption2).multilineTextAlignment(.center)
                    .foregroundStyle(MirsaPalette.textPrimary.opacity(0.5))
                Spacer()
            }
            .padding(.horizontal, 24)
        }
            .preferredColorScheme(MirsaPalette.scheme)
            .sheet(item: $store.prompt) { p in
            PromptSheet(prompt: p) { store.prompt = nil }
                .presentationDetents([.medium, .large])
                .mirsaSheetBackground()
                .interactiveDismissDisabled()
        }
    }
}

// MARK: - 2FA / certificate prompt

struct PromptSheet: View {
    let prompt: SideloadPrompt
    let close: () -> Void
    @State private var code = ""
    @State private var answered = false

    private func answer(_ v: String?) {
        guard !answered else { return }
        answered = true
        PromptBridge.shared.respond(v)
        close()
    }

    var body: some View {
        ZStack {
            AuroraBackground()
            VStack(spacing: 16) {
                switch prompt.kind {
                case .twoFactor: twoFactor
                case .maxCerts: certs
                }
                Button(L.t("choice.cancel")) { answer("abort") }
                    .foregroundStyle(MirsaPalette.textPrimary.opacity(0.7))
                Spacer()
            }
            .padding(24)
        }
            .preferredColorScheme(MirsaPalette.scheme)
            .onDisappear { answer("abort") }
    }

    private var twoFactor: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.shield.fill").font(.system(size: 40)).foregroundStyle(MirsaPalette.textPrimary).padding(.top, 20)
            Text(L.t("twofa.title")).font(MirsaFont.sheetTitle).foregroundStyle(MirsaPalette.textPrimary)
            Text(prompt.sms ? L.t("twofa.subSMS") : L.t("twofa.sub"))
                .font(.subheadline).multilineTextAlignment(.center).foregroundStyle(MirsaPalette.textPrimary.opacity(0.7))
            if let e = prompt.lastError, !e.isEmpty {
                Text(e).font(.caption).foregroundStyle(.orange)
            }
            TextField("000000", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .multilineTextAlignment(.center)
                .font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(MirsaPalette.textPrimary)
                .padding(14)
                .appsGlass(cornerRadius: 18)
            Button { answer("code:" + code) } label: {
                Text(L.t("twofa.submit")).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.mirsaPrimary)
            .disabled(code.count < 6)

            HStack(spacing: 10) {
                if !prompt.sms {
                    ForEach(prompt.phones) { p in
                        Button(L.t("twofa.sms") + " " + p.number) { answer("sms:\(p.id)") }
                            .font(.caption.weight(.semibold))
                    }
                } else {
                    Button(L.t("twofa.devices")) { answer("devices") }.font(.caption.weight(.semibold))
                }
                Button(L.t("twofa.resend")) { answer("resend") }.font(.caption.weight(.semibold))
            }
            .foregroundStyle(MirsaPalette.textPrimary.opacity(0.85))
        }
    }

    private var certs: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L.t("certs.title")).font(.title3.bold()).foregroundStyle(MirsaPalette.textPrimary).padding(.top, 20)
            Text(L.t("certs.sub")).font(.footnote).foregroundStyle(MirsaPalette.textPrimary.opacity(0.7))
            ForEach(prompt.certs) { c in
                HStack {
                    VStack(alignment: .leading) {
                        Text(c.machine.isEmpty ? c.name : c.machine).font(.headline).foregroundStyle(MirsaPalette.textPrimary)
                        Text(c.serial).font(.caption2.monospaced()).foregroundStyle(MirsaPalette.textPrimary.opacity(0.5))
                    }
                    Spacer()
                    Button(L.t("certs.revoke"), role: .destructive) { answer(c.serial) }
                        .buttonStyle(.mirsaSecondary)
                }
                .padding(14)
                .appsGlass(cornerRadius: 18)
            }
        }
    }
}

// MARK: - Settings

struct AppsSettingsSheet: View {
    @AppStorage(MirsaInstallMode.key) private var installMode = "appleID"
    @AppStorage("mirsa.apps.homeLayout") private var homeLayout = false
    @AppStorage("mirsa.home.style") private var homeStyle = "pages"
    @AppStorage(MirsaCompletionFeedback.enabledKey) private var completionFeedback = true
    @AppStorage("mirsa.home.wallpaper") private var wallpaper = "ocean"
    @EnvironmentObject var vm: AppViewModel
    @AppStorage(MirsaTheme.key) private var theme = MirsaTheme.liquid.rawValue
    @ObservedObject var store: AppsStore
    let onSignIn: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var adminCode = ""
    @State private var adminNote: String?
    @State private var showCertificates = false
    @State private var showDailyShortcut = false
    @State private var showBulkRenew = false
    @ObservedObject private var storage = MirsaStorageEngine.shared
    private func claim() async {
        do { _ = try await ForgeClient.json(["action": "admin-claim", "code": adminCode]); NotificationCenter.default.post(name: .mirsaDiagnosticIdentityChanged, object: nil); adminCode = ""; adminNote = tr("Admin access enabled on this device.", "تفعّلت صلاحية المشرف.", ckb: "چالاک کرا.", kmr: "Çalak bû.") }
        catch { adminNote = tr("Invalid or expired code.", "الكود غلط أو منتهي.", ckb: "کۆدەکە هەڵەیە یان بەسەرچووە.", kmr: "Kod çewt an qediyaye.") }
    }

    var body: some View {
        NavigationStack {
            Form { Group {
                adminSection
                accountSection
                installModeSection
                MirsaLoopbackSettings()
                layoutSection
                completionSection
                autoUpdateSection
                temporaryStorageRow
                storageSection
                navigationSection
                MirsaMultitaskSettingsSection()
                MirsaMotionSettingsSection()
                iconSection
                themeSection
                storeStyleSection
                refreshSection
                shortcutSection
                updateSection
                selfInstallSection
                handoffSection
                keyboardSection
                notificationsSection
                anisetteSection
                expirySection
                sourcesSection
                transferSection
                licensesSection
            }.listRowBackground(MirsaPalette.row) }
            .mirsaScreen()
            .sheet(isPresented: $showDailyShortcut) { DailyRefreshShortcutSheet() }
            .sheet(isPresented: $showBulkRenew) {
                BulkRenewSheet(store: store, vm: vm)
                    .presentationDetents([.large])
                    .mirsaSheetBackground()
            }
            .onChange(of: store.pending?.id) { _, new in if new != nil { dismiss() } }
            .navigationTitle(L.t("settings.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L.t("settings.done")) { dismiss() } }
            }
            .sheet(isPresented: $showCertificates) { PersonalCertificateManagerView() }
        }
        // A theme picked here is applied app-wide once the whole sheet closes. Not on a List
        // section: rows fire onDisappear while scrolling, which would rebuild the host and
        // tear the open sheet down mid-edit.
        .onDisappear { MirsaThemeRefresh.apply() }
    }

    private var adminSection: some View {
        Section(tr("Admin access", "صلاحية المشرف", ckb: "دەسەڵاتی بەڕێوەبەر", kmr: "Gihîştina rêveber")) {
            SecureField(tr("One-time code", "كود لمرة وحدة", ckb: "کۆدی یەکجار", kmr: "Koda carekê"), text: $adminCode).textInputAutocapitalization(.characters).autocorrectionDisabled()
            Button(tr("Claim", "تفعيل", ckb: "چالاک بکە", kmr: "Çalak bike")) { Task { await claim() } }.disabled(adminCode.count < 19)
            if let adminNote { Text(adminNote).font(.footnote) }
        }
    }

    private var accountSection: some View {
        Section(L.t("settings.account")) {
            if let a = store.account {
                LabeledContent("Apple ID", value: a.email)
                LabeledContent("Team", value: a.teamName.isEmpty ? a.teamID : "\(a.teamName) (\(a.teamID))")
                if let avail = a.appIDsAvailable, let max = a.appIDsMax {
                    LabeledContent("App IDs", value: "\(avail) / \(max)")
                }
                Button(L.t("settings.signOut"), role: .destructive) { store.signOut() }
            } else {
                Button(L.t("hero.signIn"), action: onSignIn)
            }
        }
    }

    private var installModeSection: some View {
        Section(tr("Install mode", "طريقة التثبيت")) {
            Picker(tr("Install mode", "طريقة التثبيت"), selection: $installMode) {
                Text("Apple ID").tag("appleID")
                Text(tr("My certificate", "شهادتي")).tag("certificate")
            }
            if installMode == "certificate" {
                // The manager owns a NavigationStack (it is also a sheet elsewhere); pushing it
                // nested a second stack with a duplicate bar and back button.
                Button { showCertificates = true } label: {
                    HStack {
                        Label(tr("Certificates", "الشهادات"), systemImage: "signature").foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }.contentShape(Rectangle())
                }
                Text(tr5("Self-install and updates use your certificate and a private HTTPS link valid for 15 minutes, OTA installation does not use VPN. Only the signed IPA and public profile are uploaded, never your P12, password or private key. The profile must cover Mirsa and this device. Keychain data may reset; certificate revocation stops the app. Other Apple ID operations still require VPN.", "تثبيت مرسى وتحديثاته بشهادتك ورابط HTTPS خاص لمدة 15 دقيقة، التثبيت OTA ما بيحتاج VPN. بينرفع ملف IPA الموقّع والبروفايل العام فقط، مو ملف P12 ولا كلمة السر ولا المفتاح الخاص. لازم البروفايل يدعم مرسى وجهازك. ممكن بيانات سلسلة المفاتيح تنمسح، وإلغاء الشهادة بيوقف التطبيق. عمليات Apple ID التانية بعدها بحاجة VPN.", de: "Selbstinstallation und Updates nutzen dein Zertifikat und einen privaten HTTPS-Link, der 15 Minuten gilt. Die OTA-Installation benötigt kein VPN. Hochgeladen werden nur die signierte IPA und das öffentliche Profil, nie deine P12, dein Passwort oder dein privater Schlüssel. Das Profil muss Mirsa und dieses Gerät abdecken. Schlüsselbunddaten können zurückgesetzt werden; ein Zertifikatswiderruf stoppt die App. Andere Apple-ID-Vorgänge benötigen weiterhin VPN.", ckb: "دامەزراندنی میرسا و نوێکردنەوەکان بڕوانامەکەت و بەستەری HTTPSی تایبەت بەکاردەهێنن کە 15 خولەک کار دەکات. دامەزراندنی OTA پێویستی بە VPN نییە. تەنها IPAی واژۆکراو و پرۆفایلی گشتی بار دەکرێن، نە P12 و وشەی نهێنی و کلیلی تایبەتەکەت. پرۆفایلەکە دەبێت میرسا و ئەم ئامێرە بگرێتەوە. ڕەنگە داتای Keychain بسڕدرێتەوە؛ هەڵوەشاندنەوەی بڕوانامە ئەپەکە ڕادەگرێت. کردارەکانی تری Apple ID هێشتا پێویستیان بە VPN هەیە.", kmr: "Xwesazkirin û nûkirin sertîfîkaya te û girêdaneke HTTPS ya taybet a 15 deqîqeyan bi kar tînin. Sazkirina OTA hewceyê VPN nîne. Tenê IPA-ya îmzekirî û profîla giştî tên barkirin, ne P12, şîfre an mifteya te ya taybet. Divê profîl Mirsa û vê amûrê bigire. Dibe ku daneyên Keychain ji nû ve bên saz kirin; betalkirina sertîfîkayê sepanê disekinîne. Karên din ên Apple ID hîn jî hewceyê VPN ne."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var layoutSection: some View {
        Section(tr("Apps layout", "واجهة التطبيقات")) {
            Toggle(tr("Home Screen", "الشاشة الرئيسية"), isOn: $homeLayout)
            Text(tr("Off keeps your current apps view unchanged. Home Screen uses pages and a glass dock.", "لما تطفّي الخيار بتضل الواجهة الحالية نفسها. الشاشة الرئيسية فيها صفحات ودوك زجاجي."))
                .font(.caption).foregroundStyle(.secondary)
            if homeLayout {
                Picker(tr("Style", "الشكل", ckb: "شێواز", kmr: "Şêwaz"), selection: $homeStyle) {
                    Text(tr("Pages", "صفحات", ckb: "پەڕەکان", kmr: "Rûpel")).tag("pages")
                    Text(tr("iPhone", "متل الآيفون", ckb: "وەک ئایفۆن", kmr: "Wek iPhone")).tag("iphone")
                }
            }
            if homeLayout && homeStyle != "iphone" {
                Picker(tr("Wallpaper", "الخلفية"), selection: $wallpaper) {
                    Text(tr("Ocean", "بحر")).tag("ocean")
                    Text(tr("Sunset", "غروب")).tag("sunset")
                    Text(tr("Graphite", "داكن")).tag("graphite")
                }
            }
        }
    }

    private var completionSection: some View {
        Section {
            Toggle(tr("Completion sound & haptic", "صوت واهتزاز عند الانتهاء"), isOn: $completionFeedback)
        }
    }

    private var autoUpdateSection: some View {
        Section { AutoUpdateSettingsView(apps: store.apps) }
    }

    private var temporaryStorageRow: some View {
        MirsaTempCleanRow()
    }

    private var storageSection: some View {
        Section(tr("Storage", "التخزين", ckb: "هەڵگرتن", kmr: "Embar")) {
            NavigationLink {
                MirsaStorageView()
            } label: {
                HStack {
                    Label(tr("Storage", "التخزين", ckb: "هەڵگرتن", kmr: "Embar"), systemImage: "internaldrive")
                    Spacer()
                    Text(storage.totalText).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
            .onAppear {
            if !storage.scanAttempted { storage.scan() }
        }
    }

    private var navigationSection: some View {
        Section {
            NavigationLink {
                MirsaTabBarSettingsView()
            } label: {
                Label(tr("Navigation bar", "شريط التنقل"), systemImage: "menubar.rectangle")
            }
        }
    }

    private var iconSection: some View {
        MirsaAppIconPickerSection()
    }

    private var themeSection: some View {
        Section {
            MirsaThemePicker(selection: $theme)
                .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
        } header: {
            Text(tr("Theme", "الثيم"))
        } footer: {
            if MirsaTheme.from(theme).isNewWaveTheme {
                Text(MirsaTheme.from(theme).detail)
            }
        }
    }

    private var storeStyleSection: some View {
        Section {
            StoreStylePicker()
        } header: { Text(StoreStyle.settingTitle) } footer: { Text(StoreStyle.explanation) }
    }

    private var refreshSection: some View {
        Section {
            Stepper(value: $store.realLimit, in: 1...100) {
                LabeledContent(L.t("settings.limit"), value: "\(store.realLimit)")
            }
            Toggle(L.t("settings.autoRefresh"), isOn: $store.autoRefresh)
            Button { showBulkRenew = true } label: {
                Label(BulkRenewCopy.title, systemImage: "arrow.clockwise.circle")
            }
            .disabled(store.realApps.isEmpty || store.busy != nil)
            .accessibilityIdentifier("settings-bulk-renew")
        } footer: { Text(L.t("settings.limitFoot")) }
    }

    private var shortcutSection: some View {
        Section {
            Button { showDailyShortcut = true } label: {
                Label(tr5("Add daily refresh shortcut", "ضيف شورتكت التجديد اليومي", de: "Kurzbefehl zur täglichen Erneuerung hinzufügen", ckb: "شۆرتکەتی نوێکردنەوەی ڕۆژانە زیاد بکە", kmr: "Kurteriya nûkirina rojane zêde bike"), systemImage: "arrow.triangle.2.circlepath")
            }
        } footer: {
            Text(tr5("Schedule renewal through Shortcuts. Mirsa must open and stay in the foreground; check the result afterward.", "حدّد موعد التجديد من Shortcuts. لازم مرسى يفتح ويضل بالواجهة؛ تأكد من النتيجة بعدين.", de: "Erneuerung über Kurzbefehle planen. Mirsa muss geöffnet im Vordergrund bleiben; danach das Ergebnis prüfen.", ckb: "کاتی نوێکردنەوە لە Shortcuts دیاری بکە. میرسا دەبێت بکرێتەوە و لە پێشەوە بمێنێتەوە؛ دواتر ئەنجامەکە بپشکنە.", kmr: "Nûkirinê bi Shortcuts demdar bike. Divê Mirsa vekirî li pêş bimîne; paşê encamê kontrol bike."))
        }
    }

    private var updateSection: some View {
        Section {
            Button {
                Task { await MirsaUpdater.shared.updateNow(vm: vm) }
            } label: {
                InstallKeyedLabel(key: "mirsa-update") {
                    Label(tr("Update Mirsa", "حدّث مرسى"), systemImage: "arrow.triangle.2.circlepath")
                }
            }
            .disabled(installMode != "certificate" && store.account == nil && !store.hasSavedLogin)
        } footer: {
            Text(MirsaTr.f("checks", "\(MirsaUpdater.currentBuild)"))
        }
    }

    private var selfInstallSection: some View {
        Section {
            Button {
                Task { await store.installSelf(vm: vm) }
            } label: {
                InstallKeyedLabel(key: "self") {
                    Label(L.t("settings.selfInstall"), systemImage: "arrow.down.app")
                }
            }
            .disabled(installMode != "certificate" && store.account == nil && !store.hasSavedLogin)
        } footer: { Text(L.t("settings.selfInstallFoot")) }
    }

    private var handoffSection: some View {
        Section {
            Button(role: .destructive) { MirsaHandoffPresentation.shared.revoke() } label: {
                Label(MirsaHandoffCopy.revoke, systemImage: "link.badge.plus")
            }
            .disabled(true) // No enrollment is persisted in this disabled candidate.
        } footer: { Text(MirsaHandoffCopy.refusal) }
    }

    private var keyboardSection: some View {
        Section {
            NavigationLink { KeyboardBarSettingsView() } label: {
                Label(KeyboardBarSettingsView.title, systemImage: "keyboard")
            }
        }
    }

    private var notificationsSection: some View {
        MirsaNotificationSettings()
    }

    private var anisetteSection: some View {
        Section(L.t("settings.anisette")) {
            TextField("https://ani.sidestore.io", text: $store.anisetteURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
        }
    }

    private var expirySection: some View {
        Section(tr("Days left", "الأيام الباقية")) {
            ExpiryListView(store: store)
        }
    }

    private var sourcesSection: some View {
        Section(tr("Get apps", "جيب تطبيقات")) {
            NavigationLink { GitHubSourcesView() } label: {
                Label(tr("GitHub Updates", "تحديثات GitHub"), systemImage: "shippingbox.and.arrow.backward")
            }
        }

        // Patch #85: file transfer moved here from the file browser
        // (its download menu + Wi-Fi button); all four are plain
        // pages now, and downloads land in the Download Inbox.
    }

    private var transferSection: some View {
        Section(tr("File transfer", "نقل الملفات")) {
            NavigationLink { WebUploadView() } label: {
                Label(tr("Upload from Computer", "رفع من الكمبيوتر"), systemImage: "laptopcomputer.and.arrow.down")
            }
            NavigationLink {
                MirsaFileDownloadLinkView { url in
                    MirsaFileDownloads.shared.start(url: url, onComplete: MirsaFileDownloads.moveToDownloadInbox)
                }
            } label: {
                Label(MirsaTr.ft("Enter link"), systemImage: "link")
            }
            NavigationLink { MirsaWebDAVView(onFile: MirsaFileDownloads.moveToDownloadInbox) } label: {
                Label(MirsaTr.ft("Remote WebDAV"), systemImage: "server.rack")
            }
            NavigationLink { MirsaFileDownloadsView() } label: {
                Label(MirsaTr.ft("Downloads"), systemImage: "arrow.down.circle")
            }
        }
    }

    private var licensesSection: some View {
        Section {
            NavigationLink(L.t("settings.licenses")) { LicensesView() }
        }
    }
}

// MARK: - App info

struct AppInfoSheet: View {
    let app: ManagedApp
    @ObservedObject var store: AppsStore

    var body: some View {
        NavigationStack {
            List { Group {
                LabeledContent(L.t("info.version"), value: app.version)
                LabeledContent(L.t("info.bundle"), value: app.installedBundleID ?? app.id)
                LabeledContent(L.t("info.location"), value: app.location == .container ? L.t("seg.container") : L.t("seg.real"))
                LabeledContent(L.t("info.size"), value: ByteCountFormatter.string(fromByteCount: app.sizeBytes, countStyle: .file))
                if let e = app.expires {
                    LabeledContent(L.t("info.expires"), value: e.formatted(date: .abbreviated, time: .shortened))
                }
                if let s = app.signedSerial {
                    LabeledContent(L.t("info.signedWith"), value: s)
                }
            }.listRowBackground(MirsaPalette.row) }
            .mirsaScreen()
            .navigationTitle(app.name)
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

// MARK: - Licenses

struct LicensesView: View {
    private struct Item: Identifiable {
        var id: String { name }
        let name: String; let license: String; let url: String; let note: String
        var fullNotice: String? = nil
    }
    private var items: [Item] { [
        Item(name: "Mirsa", license: "Mirsa License",
             url: "https://github.com/Alaaaya/Mirsa-iOS/blob/main/LICENSE",
             note: storeText(
                "Credit \"Based on Mirsa\" and share the full corresponding source under the same license.",
                "اذكر \"Based on Mirsa\" وانشر الكود المصدري الكامل بنفس الترخيص.",
                de: "Nenne \"Based on Mirsa\" und veröffentliche den vollständigen zugehörigen Quellcode unter derselben Lizenz.",
                ckb: "\"Based on Mirsa\" بنووسە و تەواوی کۆدی سەرچاوەی پەیوەندیدار بە هەمان مۆڵەتنامە بڵاو بکەرەوە.",
                kmr: "Navê \"Based on Mirsa\" bi bîr bîne û hemû koda çavkaniyê ya têkildar bi heman lîsansê belav bike.")),
        Item(name: "isideload", license: "MIT", url: "https://github.com/nab138/isideload",
             note: "Apple ID sign-in, anisette, development certificates, App IDs, provisioning profiles and app signing."),
        Item(name: "idevice", license: "MIT", url: "https://github.com/jkcoxson/idevice",
             note: "AFC and installation_proxy over the on-device loopback tunnel; pairing and RSD."),
        Item(name: "apple-codesign-quick", license: "LGPL-2.1-or-later", url: "https://github.com/Dadoum/apple-codesign-quick",
             note: "Code signing (used by isideload). Statically linked: Mirsa's full source and build scripts are public so you can relink with a modified version, as the LGPL requires."),
        Item(name: "Original base code", license: "MIT",
             url: "https://github.com/Alaaaya/Mirsa-iOS/blob/848bf273a2f2e85ac76004544e89b2108cb2a635/LICENSE",
             note: "Copyright (c) 2026 Johnny Franks",
             fullNotice: Self.upstreamMITNotice),
    ] }

    // Verbatim upstream notice, kept inside the binary as well as the source.
    // Provenance: Mak5er/AirCard-iOS, initial commit 848bf273.
    static let upstreamMITNotice = """
    MIT License
    
    Copyright (c) 2026 Johnny Franks
    
    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:
    
    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software.
    
    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.
    """ + "\n"

    @State private var showLicenses = false
    @State private var expandedLicenses: Set<String> = []
    private var licensesTitle: String {
        storeText("Licenses", "التراخيص", de: "Lizenzen", ckb: "مۆڵەتنامەکان", kmr: "Lîsans")
    }

    private var version: String {
        let i = Bundle.main.infoDictionary
        let v = i?["CFBundleShortVersionString"] as? String ?? "?"
        let b = i?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }
    private var appIcon: UIImage? {
        guard let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any],
              let p = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let f = (p["CFBundleIconFiles"] as? [String])?.last else { return nil }
        return UIImage(named: f)
    }

    var body: some View {
        List { Group {
            Section {
                VStack(spacing: 10) {
                    if let img = appIcon {
                        Image(uiImage: img).resizable().frame(width: 84, height: 84)
                            .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
                    }
                    Text("Mirsa").font(MirsaFont.sheetTitle)
                    Text(tr("Version ", "الإصدار ") + version).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 8)
                LabeledContent(tr("Developer", "المطوّر"), value: "Alaa")
                Link(destination: URL(string: "https://x.com/rasmtk30")!) {
                    LabeledContent("X", value: "@rasmtk30")
                }
            }
            Section {
                Button { showLicenses = true } label: {
                    HStack {
                        Label(licensesTitle, systemImage: "doc.text").foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(licensesTitle)
                .accessibilityIdentifier("licenses-open")
            }
        }.listRowBackground(MirsaPalette.row) }
            .mirsaScreen()
            .navigationTitle(tr("About", "حول التطبيق"))
            .sheet(isPresented: $showLicenses) {
            NavigationStack {
                List { Group { ForEach(items) { i in licenseRow(i) } }.listRowBackground(MirsaPalette.row) }
                    .mirsaScreen()
                    .navigationTitle(licensesTitle)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(storeText("Done", "تم", de: "Fertig", ckb: "تەواو", kmr: "Temam")) { showLicenses = false }
                        }
                    }
            }
        }
    }

    private func licenseRow(_ i: Item) -> some View {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(i.name).font(.headline).accessibilityIdentifier("license-name-" + i.name)
                    Spacer()
                    Text(i.license).font(.caption.weight(.semibold))
                        .accessibilityIdentifier("license-badge-" + i.name)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Color.accentColor.opacity(0.2)))
                }
                Text(i.note).font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("license-note-" + i.name)
                if let u = URL(string: i.url) {
                    Link(i.url, destination: u).font(.caption)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("license-link-" + i.name)
                }
                if let notice = i.fullNotice {
                    Button {
                        withAnimation { if expandedLicenses.contains(i.name) { expandedLicenses.remove(i.name) } else { expandedLicenses.insert(i.name) } }
                    } label: {
                        HStack {
                            Text(storeText("Full license", "نص الترخيص الكامل", de: "Vollständige Lizenz",
                                           ckb: "دەقی تەواوی مۆڵەتنامە", kmr: "Nivîsa tevahî ya lîsansê"))
                            Spacer()
                            Image(systemName: expandedLicenses.contains(i.name) ? "chevron.down" : "chevron.right").font(.caption)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("license-disclosure-" + i.name)
                    if expandedLicenses.contains(i.name) {
                        Text(notice).font(.footnote).textSelection(.enabled)
                            .environment(\.layoutDirection, .leftToRight)
                            .accessibilityIdentifier("license-full-notice-" + i.name)
                    }
                }
            }
            .padding(.vertical, 4)
    }
}
