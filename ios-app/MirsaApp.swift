import SwiftUI
import AirliftFFI

/// Entry point called from main.m once the Container loader has had its turn.
@_cdecl("mirsa_swift_main")
public func mirsaSwiftMain() {
    #if DEBUG && MIRSA_SESSION_PROCESS_TESTS && targetEnvironment(simulator)
    let ranProcessFixture = MainActor.assumeIsolated { () -> Bool in
        guard MirsaSessionProcessReset46Harness.active else { return false }
        MirsaSessionProcessReset46Harness.runFixtureApp()
        return true
    }
    if ranProcessFixture { return }
    #endif
    MainActor.assumeIsolated { PortableBackup43Startup.prepare() }
    MirsaContainerCleanup.captureProcessStart()
    MirsaApp.main()
}

struct MirsaApp: App {
    @UIApplicationDelegateAdaptor(MirsaDownloadAppDelegate.self) private var downloadDelegate
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var vm = AppViewModel()
    @StateObject private var language = AppLanguageStore.shared
    // Mirsa Multitask fast switch: a relaunch for a container switch shows the target's
    // last frame and defers start-up work the launch does not need (MirsaMultitaskFastRuntime.swift).
    @StateObject private var fastSwitch = MTFastSwitchHost.shared
    // #26: signing interrupted by a crash (jetsam) in the previous run, if any.
    @State private var staleSigningCrash: SigningCrashRecord?

    init() {
        guard PortableBackup43Startup.failure == nil else { return }
        // Route Rust tracing/idevice logs into the app's vm log array.
        al_log_init({ _, msg in
            guard let msg = msg else { return }
            let line = String(cString: msg)
            MirsaNativeLogRelay62.shared.submit(line)
        }, nil)

        // Point the sink at the vm once it's created (set in AppViewModel.init).
        // Ensure ALGetGrappaToken symbol is retained and linked into the binary
        _ = ALGetGrappaToken(0, 0, 0, nil, 0, nil, nil, 0)

        // Apps tab: background refresh of sideloaded apps must be registered
        // before launch finishes.
        AppsStore.registerBackgroundTask()
        MirsaNotifications.register()
        StoreWishlistNotifications.register()
        AppsStore.importHandoffIfNeeded()
        MirsaChrome.apply()
        // Mirsa Multitask: decide once whether this start opens a container right away.
        let deferStartup = MainActor.assumeIsolated { () -> Bool in
            MTFastSwitchHost.shared.begin()
            return MTFastSwitchHost.shared.active
        }
        if !deferStartup { StoreWishlistNotifications.schedule() }
        if !deferStartup {
            Task { @MainActor in
                MirsaInstallActivity.shared.reconcileActivities(foreground: false)
            }
        }
        // Cold/background launch may still be handing a URLSession file to its delegate.
        // Automatic sweeping starts only after the scene becomes active.
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let failure = PortableBackup43Startup.failure { PortableBackup43RecoveryBlockedView(reason: failure) }
                else if let page = MirsaStyleShots.page { MirsaStyleShotHost(page: page) } else if MirsaUITestHarness.active { MirsaUITestHarnessView() } else if AppsStore.isSetupMode { SetupView() } else if fastSwitch.active { MTFastSwitchCoverView(host: fastSwitch) } else { ContentView() }
            }
            .overlay { MirsaCompletionSparkles() }
            .modifier(MirsaTokenHandoffPresentation())
            .background { if PortableBackup43Startup.failure == nil { OpenInProjectPresenter().frame(width: 0, height: 0) } }
            .onOpenURL { url in
                guard PortableBackup43Startup.failure == nil else { return }
                if url.scheme?.lowercased() == "mirsa", !MirsaTokenHandoff.accepts(url) {
                    Task { await AppsStore.shared.resumeAfterLocalDevVPN(vm: vm) }
                }
                if AppsStore.isSetupMode, OpenInTweak.accepts(url) { OpenInProjectCoordinator.shared.receive([url]) }
            }
            .environmentObject(vm)
            .environment(\.layoutDirection, .leftToRight)
            .environment(\.locale, language.current.locale)
            .id(language.current)
            .mirsaKeyboardDismissal()
            .mirsaLeftToRightChrome()
            .task {
                guard PortableBackup43Startup.failure == nil else { return }
                // Fast switch: only the launch runs now; the rest waits (runDeferredStartup)
                // and runs only if the switch does not happen.
                let fast = fastSwitch.active
                if !fast { MirsaLoopback.shared.scene(active: scenePhase == .active) }
                if scenePhase == .active, !fast {
                    MirsaInstallActivity.shared.reconcileActivities(foreground: true)
                }
                if scenePhase == .active, !MirsaUITestHarness.active, !AppsStore.isSetupMode { MirsaMultitaskHostBridge.hostBecameActive() }
                if !MirsaUITestHarness.active, !fast { await ForgeStore.shared.syncFixInbox() }
            }
            .task { if PortableBackup43Startup.failure == nil, !MirsaUITestHarness.active, !fastSwitch.active { await AppStoreSectionModel.shared.refresh() } }
            .task {
                guard PortableBackup43Startup.failure == nil, !MirsaUITestHarness.active, !fastSwitch.active else { return }
                // Initial scene activation is not guaranteed to emit onChange.
                DispatchQueue.global(qos: .utility).async {
                    MirsaManagedTmp.recoverInterruptedWork()
                }
            }
            // #26: a stale signing record means the previous run died
            // mid-signing (jetsam/OOM). Show it once, then it is gone.
            .task { if PortableBackup43Startup.failure == nil, !fastSwitch.active { staleSigningCrash = SigningCrashRecordStore.consumeStale() } }
            .onChange(of: fastSwitch.active) { _, active in
                // The switch did not happen (failure, re-sign, timeout): Mirsa opened instead,
                // so the start-up work the fast path deferred runs now, once.
                if !active, PortableBackup43Startup.failure == nil { runDeferredStartup() }
            }
            .alert(MirsaTr.lit("Signing was interrupted"), isPresented: Binding(
                get: { staleSigningCrash != nil },
                set: { if !$0 { staleSigningCrash = nil } }
            )) {
                Button(MirsaTr.lit("OK")) { staleSigningCrash = nil }
            } message: {
                if let record = staleSigningCrash {
                    Text("\(MirsaTr.lit("App")): \(record.appName)\n\(MirsaTr.lit("Step")): \(record.displayStep)\n\(MirsaTr.lit("Started")): \(record.startedAt.formatted(date: .abbreviated, time: .shortened))" + (record.memoryMB.map { "\n\(MirsaTr.lit("Memory")): \($0) MB" } ?? "") + (record.availableMB.map { "\n\(MirsaTr.lit("Free memory")): \($0) MB" } ?? ""))
                }
            }
            .onChange(of: scenePhase) { _, phase in
                guard PortableBackup43Startup.failure == nil else { return }
                // Fast switch: nothing but the launch (last line) until the switch ends.
                let normal = !fastSwitch.active
                if normal, phase != .inactive { MirsaLoopback.shared.scene(active: phase == .active) }
                if phase == .active, normal {
                    MirsaInstallActivity.shared.reconcileActivities(foreground: true)
                    OpenInProjectCoordinator.shared.presentNext()
                    Task { await AppsStore.shared.resumeAfterLocalDevVPN(vm: vm) }
                }
                if phase == .active, normal, !MirsaUITestHarness.active { Task { await MirsaNotifications.foreground() } }
                if phase == .active, normal, !MirsaUITestHarness.active { DispatchQueue.global(qos: .utility).async { MirsaManagedTmp.sweep() } }
                if phase == .active, normal, !MirsaUITestHarness.active { Task { await ForgeStore.shared.syncFixInbox() } }
                if phase == .active, normal, !MirsaUITestHarness.active, !AppsStore.isSetupMode { MirsaDeviceIdentity.refreshUDIDIfPossible(vm) }
                if phase == .active, !MirsaUITestHarness.active, !AppsStore.isSetupMode { MirsaMultitaskHostBridge.hostBecameActive() }
            }
        }
    }
}

extension MirsaApp {
    /// Start-up work a fast multitask switch deferred, run once when Mirsa opens instead.
    /// Same steps as the first scene activation of a normal start.
    @MainActor
    func runDeferredStartup() {
        guard !MirsaUITestHarness.active else { return }
        StoreWishlistNotifications.schedule()
        MirsaLoopback.shared.scene(active: scenePhase == .active)
        MirsaInstallActivity.shared.reconcileActivities(foreground: scenePhase == .active)
        OpenInProjectCoordinator.shared.presentNext()
        staleSigningCrash = SigningCrashRecordStore.consumeStale()
        DispatchQueue.global(qos: .utility).async {
            MirsaManagedTmp.recoverInterruptedWork()
            MirsaManagedTmp.sweep()
        }
        Task {
            await AppsStore.shared.resumeAfterLocalDevVPN(vm: vm)
            await MirsaNotifications.foreground()
            await ForgeStore.shared.syncFixInbox()
            await AppStoreSectionModel.shared.refresh()
        }
        if !AppsStore.isSetupMode { MirsaDeviceIdentity.refreshUDIDIfPossible(vm) }
    }
}

@_silgen_name("ALGetGrappaToken")
func ALGetGrappaToken(
    _ inVersion: UInt32,
    _ inDeviceType: UInt32,
    _ inProtocolVersion: UInt32,
    _ outBuf: UnsafeMutablePointer<UInt8>?,
    _ maxLen: Int,
    _ outLen: UnsafeMutablePointer<Int>?,
    _ errBuf: UnsafeMutablePointer<CChar>?,
    _ errLen: Int
) -> Int32

