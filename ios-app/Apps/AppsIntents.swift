import AppIntents
import UserNotifications

/// Existing renewal action, now explicitly foreground and honest about self-renewal.
/// Needs the loopback VPN and a valid pairing record, the same as refreshing from the Apps tab.
struct RefreshAppsIntent: AppIntent {
    static var title: LocalizedStringResource { "Renew Mirsa Apps" }
    static var description = IntentDescription("Foreground renewal of managed apps, then Mirsa itself last. iOS closes Mirsa when its renewal lands.")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "Only when expiring within (days, 0 = all)", default: 2) var withinDays: Int

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        await AutoUpdateRunner.runAll(vm: AppViewModel.shared, minimumInterval: 0)
        let result = await MirsaRenewalCoordinator.run(
            store: AppsStore.shared, vm: AppViewModel.shared ?? AppViewModel(),
            withinDays: withinDays > 0 ? withinDays : nil)
        return .result(value: result.succeeded, dialog: IntentDialog(stringLiteral: result.message))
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
                    ],
                    shortTitle: "Renew All Apps",
                    systemImageName: "arrow.clockwise")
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
        do { try store.preflightRenewalLibrary(background: true) }
        catch { return .result(dialog: IntentDialog(stringLiteral: error.localizedDescription)) }
        guard let target = store.apps.first(where: { $0.id == app.id && $0.location == .real }) else {
            return .result(dialog: IntentDialog(stringLiteral: tr("App not found in Mirsa.", "التطبيق مو موجود بـMirsa.")))
        }
        let result = await store.refresh(target, vm: vm, backgroundOnly: true)
        return .result(dialog: IntentDialog(stringLiteral: result.message))
    }
}

struct RefreshAllAppsIntent: AppIntent {
    static var title: LocalizedStringResource { "تجديد كل التطبيقات" }
    static var description = IntentDescription("يجدد التطبيقات بالخلفية عند توفر جلسة صالحة وLocalDevVPN. قد يطلب فتح مرسى، ولا يضمن iOS الإكمال أثناء القفل.")
    static var openAppWhenRun = false
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .background }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let result = await MirsaRenewalCoordinator.run(
            store: AppsStore.shared, vm: AppViewModel.shared ?? AppViewModel(), containerPolicy: .all, backgroundOnly: true)
        let succeeded = result.succeeded
        let message = result.message
        let center = UNUserNotificationCenter.current()
        // Authorization is requested by existing foreground notification settings only.
        let settings = await center.notificationSettings()
        let content = UNMutableNotificationContent()
        content.title = "Mirsa"; content.body = message; content.sound = .default
        if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
            try? await center.add(UNNotificationRequest(identifier: "mirsa.refresh-all", content: content, trigger: nil))
        }
        return .result(value: succeeded, dialog: IntentDialog(stringLiteral: message))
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
