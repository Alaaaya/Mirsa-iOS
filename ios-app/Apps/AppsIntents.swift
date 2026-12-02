import AppIntents
import UserNotifications

/// "Renew Apps" — for a Shortcuts personal automation (e.g. daily, or when
/// joining home Wi-Fi) so sideloaded real apps never hit their 7-day expiry.
/// Needs the loopback VPN and a valid pairing record, the same as refreshing from the Apps tab.
struct RefreshAppsIntent: AppIntent {
    static var title: LocalizedStringResource { "\(tr("Renew Mirsa Apps", "جدد تطبيقات مرسى"))" }
    static var description = IntentDescription("Re-signs and reinstalls every app Mirsa installed as a real app, and re-signs Container apps when the certificate changed.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Only when expiring within (days, 0 = all)", default: 2) var withinDays: Int

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = AppsStore.shared
        guard await store.ensureSession() else {
            return .result(dialog: IntentDialog(stringLiteral: L.t("err.notSignedIn")))
        }
        await store.refreshAccount()
        let n = await store.refreshAll(vm: AppViewModel.shared, withinDays: withinDays > 0 ? withinDays : nil)
        if let e = store.error, n == 0, !store.realApps.isEmpty {
            store.error = nil
            return .result(dialog: IntentDialog(stringLiteral: e))
        }
        return .result(dialog: IntentDialog(stringLiteral: L.f("toast.refreshed", n)))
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
            ],
            shortTitle: "\(tr("Renew Apps", "جدد التطبيقات"))",
            systemImageName: "arrow.clockwise.circle"
        )
        AppShortcut(intent: RefreshAllAppsIntent(),
                    phrases: [
                        "Renew all apps with \(.applicationName)",
                        "جدد كل التطبيقات مع \(.applicationName)",
                        "جدد كل التطبيقات في \(.applicationName)",
                    ],
                    shortTitle: "\(tr("Renew All Apps", "جدد كل التطبيقات"))",
                    systemImageName: "arrow.clockwise")
        AppShortcut(intent: RefreshAppIntent(),
                    phrases: [
                        "Renew an app with \(.applicationName)",
                        "جدد تطبيق مع \(.applicationName)",
                        "جدد تطبيق في \(.applicationName)",
                    ],
                    shortTitle: "\(tr("Renew App", "جدد تطبيق"))",
                    systemImageName: "app.badge.checkmark")
        AppShortcut(intent: OpenAppInMirsaIntent(),
                    phrases: [
                        "Open an app in \(.applicationName)",
                        "افتح تطبيق في \(.applicationName)",
                    ],
                    shortTitle: "\(tr("Open App in Mirsa", "افتح تطبيق في مرسى"))",
                    systemImageName: "app")
        AppShortcut(
            intent: InstallFromLinkIntent(),
            phrases: [
                "Install IPA with \(.applicationName)",
                "ثبّت IPA مع \(.applicationName)",
            ],
            shortTitle: "\(tr("Install from Link", "ثبّت من رابط"))",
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
    static var title: LocalizedStringResource { "\(tr("Renew App", "جدد تطبيق"))" }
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
    static var title: LocalizedStringResource { "\(tr("Renew All Apps", "جدد كل التطبيقات"))" }
    static var description = IntentDescription("Renew all installed apps. Connect LocalDevVPN first.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let store = AppsStore.shared
        let vm = AppViewModel.shared ?? AppViewModel()
        vm.refreshNetworkStatus()
        var succeeded = false
        var message = tr("Enable LocalDevVPN and check your pairing file.", "فعّل LocalDevVPN وتأكد من صحة ملف الاقتران.")
        if vm.vpnUp {
            if store.busy != nil {
                message = tr("Mirsa is busy. Try again later.", "Mirsa مشغول. جرّب بعد شوي.")
            } else if await store.ensureSession() {
                store.error = nil
                await store.refreshAccount()
                let report = await store.refreshAllDetailed(vm: vm, withinDays: nil)
                var containerError: String?
                for app in store.apps where app.location == .container {
                    store.error = nil
                    await store.resign(app)
                    if let e = store.error { containerError = e; break }
                }
                if report.attempted == 0 && containerError == nil {
                    message = tr("No installed apps to renew.", "ما في تطبيقات مثبّتة للتجديد.")
                    succeeded = true
                } else {
                    var lines = [L.f("refresh.report.ok", report.renewed.count, report.attempted)]
                    for f in report.failed { lines.append("• \(f.name): \(f.reason)") }
                    if let e = containerError { lines.append("• \(tr("Container apps", "تطبيقات الكونتينر")): \(e)") }
                    message = lines.joined(separator: "\n")
                    succeeded = report.failed.isEmpty && containerError == nil
                }
            } else {
                message = tr("Sign in to Mirsa first.", "سجّل دخولك بـMirsa أولاً.")
            }
        }
        let center = UNUserNotificationCenter.current()
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        let content = UNMutableNotificationContent()
        content.title = "Mirsa"; content.body = message; content.sound = .default
        try? await center.add(UNNotificationRequest(identifier: "mirsa.refresh-all", content: content, trigger: nil))
        return .result(value: succeeded, dialog: IntentDialog(stringLiteral: message))
    }
}

struct OpenAppInMirsaIntent: AppIntent {
    static var title: LocalizedStringResource { "\(tr("Open App in Mirsa", "افتح تطبيق في مرسى"))" }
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
