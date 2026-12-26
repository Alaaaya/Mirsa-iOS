import AppIntents
import UserNotifications

/// Existing renewal action, running in the background without opening Mirsa.
/// Needs the loopback VPN and a valid pairing record, the same as refreshing from the Apps tab.
struct RefreshAppsIntent: AppIntent {
    static var title: LocalizedStringResource { "Renew Mirsa Apps" }
    static var description = IntentDescription("Renew managed apps first, then submit Mirsa renewal in the background. Completion is checked next launch.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Only when expiring within (days, 0 = all)", default: 2) var withinDays: Int

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let vm = AppViewModel.shared ?? AppViewModel()
        if !SideloadService.isLoggedIn && MirsaTokenHandoff.shared.hasPersistedTokenState {
            _ = await MirsaTokenHandoff.shared.restoreForBackgroundRenewal()
        }
        await AutoUpdateRunner.runAll(vm: vm, minimumInterval: 0, includeSelf: false)
        let result = await MirsaRenewalCoordinator.run(
            store: AppsStore.shared, vm: vm,
            withinDays: withinDays > 0 ? withinDays : nil, includeSelf: true, returnWhenSelfAccepted: true, deferSelfUntilReply: true)
        return .result(value: result.succeeded || (result.pendingSelf && result.failed == 0 && result.skipped == 0), dialog: IntentDialog(stringLiteral: result.message))
    }
}

struct MirsaAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RefreshAppsIntent(),
            phrases: [
                "Renew apps in \(.applicationName)",
                "Renew \(.applicationName) apps",
                "جدد التطبيقات في \(.applicationName)",
                "جدد تطبيقات \(.applicationName)",
                "جدّد \(.applicationName)",
            ],
            shortTitle: "Renew Apps",
            systemImageName: "arrow.clockwise.circle"
        )
        AppShortcut(intent: RefreshAllAppsIntent(),
                    phrases: [
                        "Renew all apps with \(.applicationName)",
                        "جدد كل التطبيقات مع \(.applicationName)",
                        "جدد كل التطبيقات في \(.applicationName)",
                        "جدد كلشي مع \(.applicationName)",
                        "Renew everything with \(.applicationName)",
                    ],
                    shortTitle: "Renew All Apps",
                    systemImageName: "arrow.clockwise")
        AppShortcut(intent: RenewMirsaIntent(),
                    phrases: [
                        "Renew Mirsa itself with \(.applicationName)",
                        "Renew Mirsa with \(.applicationName)",
                        "جدد مرسى مع \(.applicationName)",
                        "جدد مرسى بـ\(.applicationName)",
                    ],
                    shortTitle: "Renew Mirsa",
                    systemImageName: "arrow.clockwise.circle.fill")
        AppShortcut(intent: RefreshAppIntent(),
                    phrases: [
                        "Renew an app with \(.applicationName)",
                        "جدد تطبيق مع \(.applicationName)",
                        "جدد تطبيق في \(.applicationName)",
                    ],
                    shortTitle: "Renew App",
                    systemImageName: "app.badge.checkmark")
        AppShortcut(intent: OpenAppInMirsaIntent(),
                    phrases: [
                        "Open an app in \(.applicationName)",
                        "افتح تطبيق في \(.applicationName)",
                    ],
                    shortTitle: "Open App in Mirsa",
                    systemImageName: "app")
        AppShortcut(
            intent: InstallFromLinkIntent(),
            phrases: [
                "Install IPA with \(.applicationName)",
                "ثبّت IPA مع \(.applicationName)",
            ],
            shortTitle: "Install from Link",
            systemImageName: "arrow.down.app"
        )
    }
}

/// One installed real app, picked by the user in Shortcuts.
struct MirsaInstalledAppEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Installed App"
    static var defaultQuery = MirsaInstalledAppQuery()

    var id: String
    var name: String
    var bundleID: String
    var expires: Date?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(bundleID)")
    }

    init(app: ManagedApp) {
        id = app.id
        name = app.name
        bundleID = app.installedBundleID ?? app.id
        expires = app.expires
    }
}

struct MirsaInstalledAppQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [MirsaInstalledAppEntity] {
        await MainActor.run { AppsStore.shared.realApps.filter { identifiers.contains($0.id) }.map(MirsaInstalledAppEntity.init(app:)) }
    }

    func suggestedEntities() async throws -> [MirsaInstalledAppEntity] {
        await MainActor.run { AppsStore.shared.realApps.map(MirsaInstalledAppEntity.init(app:)) }
    }

    func defaultResult() async -> MirsaInstalledAppEntity? {
        try? await suggestedEntities().first
    }
}

/// Renew one installed app the user picks in Shortcuts.
struct RefreshAppIntent: AppIntent {
    static var title: LocalizedStringResource { "Renew App" }
    static var description = IntentDescription("Renew one installed app. Connect LocalDevVPN first.")
    static var openAppWhenRun = false

    @Parameter(title: "App") var app: MirsaInstalledAppEntity

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = AppsStore.shared
        let vm = AppViewModel.shared ?? AppViewModel()
        vm.refreshNetworkStatus()
        guard vm.vpnUp else {
            return .result(dialog: IntentDialog(stringLiteral: tr("Enable LocalDevVPN and check your pairing file.", "فعّل LocalDevVPN وتأكد من صحة ملف الاقتران.")))
        }
        if !SideloadService.isLoggedIn && MirsaTokenHandoff.shared.hasPersistedTokenState {
            _ = await MirsaTokenHandoff.shared.restoreForBackgroundRenewal()
        }
        guard await store.ensureSession() else {
            return .result(dialog: IntentDialog(stringLiteral: L.t("err.notSignedIn")))
        }
        guard let target = store.apps.first(where: { $0.id == app.id && $0.location == .real }) else {
            return .result(dialog: IntentDialog(stringLiteral: tr("App not found in Mirsa.", "التطبيق مو موجود بـMirsa.")))
        }
        store.error = nil
        await store.refresh(target, vm: vm)
        if let e = store.error {
            return .result(dialog: IntentDialog(stringLiteral: "\(target.name): \(e)"))
        }
        return .result(dialog: IntentDialog(stringLiteral: L.f("toast.refreshed", 1)))
    }
}

struct RefreshAllAppsIntent: AppIntent {
    static var title: LocalizedStringResource { "Renew All Apps" }
    static var description = IntentDescription("Renew all apps first, then submit Mirsa renewal in the background. Connect LocalDevVPN first. Completion is checked next launch.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let vm = AppViewModel.shared ?? AppViewModel()
        if !SideloadService.isLoggedIn && MirsaTokenHandoff.shared.hasPersistedTokenState {
            _ = await MirsaTokenHandoff.shared.restoreForBackgroundRenewal()
        }
        await AutoUpdateRunner.runAll(vm: vm, minimumInterval: 0, includeSelf: false)
        let result = await MirsaRenewalCoordinator.run(
            store: AppsStore.shared, vm: vm, containerPolicy: .all, includeSelf: true, returnWhenSelfAccepted: true, deferSelfUntilReply: true)
        if result.pendingSelf {
            return .result(value: result.failed == 0 && result.skipped == 0, dialog: IntentDialog(stringLiteral: result.message))
        }
        let succeeded = result.succeeded
        let message = result.message
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
            let content = UNMutableNotificationContent()
            content.title = "Mirsa"; content.body = message; content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: "mirsa.refresh-all", content: content, trigger: nil))
        }
        return .result(value: succeeded, dialog: IntentDialog(stringLiteral: message))
    }
}

/// Put this action LAST. Accepted is pending, never a completed-renewal claim.
struct RenewMirsaIntent: AppIntent {
    static var title: LocalizedStringResource { "Renew Mirsa" }
    static var description = IntentDescription("Submit Mirsa self-renewal without opening it. Use as the last shortcut action. Completion is verified next launch.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let vm = AppViewModel.shared ?? AppViewModel()
        let store = AppsStore.shared
        vm.refreshNetworkStatus()
        guard vm.vpnUp else {
            throw MirsaNativeRefreshError.failed("Enable LocalDevVPN and check your pairing file.")
        }
        guard store.busy == nil else {
            throw MirsaNativeRefreshError.failed("Mirsa is busy. Try again later.")
        }
        if !SideloadService.isLoggedIn && MirsaTokenHandoff.shared.hasPersistedTokenState {
            _ = await MirsaTokenHandoff.shared.restoreForBackgroundRenewal()
        }
        guard await store.ensureSession() else {
            throw MirsaNativeRefreshError.failed(store.error ?? L.t("err.notSignedIn"))
        }
        try Task.checkCancellation()
        try MirsaShortcutSelfRenew61.shared.enqueue(store: store, vm: vm)
        return .result(dialog: IntentDialog(stringLiteral: "Mirsa renewal queued. Keep LocalDevVPN connected while renewal runs. Completion is checked next launch."))
    }
}

struct OpenAppInMirsaIntent: AppIntent {
    static var title: LocalizedStringResource { "Open App in Mirsa" }
    static var openAppWhenRun = true
    @Parameter(title: "App ID") var appID: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let app = AppsStore.shared.apps.first(where: { $0.id == appID }) else {
            return .result(dialog: IntentDialog(stringLiteral: tr("App not found in Mirsa.", "التطبيق مو موجود بـMirsa.")))
        }
        AppsStore.shared.launch(app)
        return .result(dialog: IntentDialog(stringLiteral: app.name))
    }
}
