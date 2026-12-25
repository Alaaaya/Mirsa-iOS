#!/usr/bin/env python3
"""Linux-safe source gates for Mirsa Multitask (containers). Not a UIKit build.

Checks what the portable XCTest (scripts/test-multitask.py) cannot: the feature imports
no networking or analytics, never names or writes container data paths, is gated by an
off-by-default Settings toggle, is wired into Mirsa's own container loader in the right
order, follows the Hark themes, and ships Arabic and English text for every string.
"""
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
APPS = ROOT / "ios-app/Apps"
SWIFT = ["MirsaMultitaskCore.swift", "MirsaMultitaskRuntime.swift", "MirsaMultitaskOverlay.swift", "MirsaMultitaskSettings.swift",
         "MirsaMultitaskFastSwitch.swift", "MirsaMultitaskFastRuntime.swift"]
OBJC = ["MirsaMultitaskRelaunch.m", "MirsaMultitaskPrewarm.m"]


def read(rel):
    return (ROOT / rel).read_text()


def feature(name):
    return (APPS / name).read_text()


def code_only(text):
    """Strip // comments so prose in design notes does not trip the gates."""
    return "\n".join(line.split("//", 1)[0] for line in text.splitlines())


class MultitaskSourceTests(unittest.TestCase):
    def test_files_live_in_the_app_target_not_a_dylib(self):
        project = read("project.yml")
        self.assertIn("      - path: ios-app\n", project)
        for name in SWIFT + OBJC:
            self.assertTrue((APPS / name).is_file(), name)
            self.assertNotIn("- Apps/" + name, project)
            self.assertNotIn("dlopen", code_only(feature(name)))
        self.assertTrue((ROOT / "tests/MirsaMultitaskTests.swift").is_file())

    def test_written_from_scratch_marker(self):
        for name in SWIFT + OBJC:
            self.assertIn("from scratch", feature(name), name)

    def test_no_networking_or_analytics(self):
        banned = [r"\bURLSession\b", r"\bURLRequest\b", r"^\s*import\s+Network\b", r"\bNWConnection\b",
                  r"\bNWPathMonitor\b", r"\bCFNetwork\b", r"\bCFStream", r"https?://", r"\bsocket\s*\(",
                  r"\bWKWebView\b", r"\bForgeClient\b", r"\bMirsaTelemetry", r"[Aa]nalytics", r"\bURLCache\b",
                  r"UIApplication\.shared\.open\(", r"openURL", r"#import\s+<Network", r"#import\s+<CFNetwork"]
        for name in SWIFT + OBJC:
            text = code_only(feature(name))
            for pattern in banned:
                self.assertIsNone(re.search(pattern, text, re.M), f"{name}: {pattern}")
        for name in SWIFT:
            imports = set(re.findall(r"^import\s+(\w+)", feature(name), re.M))
            # `os` only for local unified logging / signposts of the switch timing.
            allowed = {"Foundation", "UIKit", "SwiftUI"} | ({"os"} if name == "MirsaMultitaskFastRuntime.swift" else set())
            self.assertTrue(imports <= allowed, f"{name}: {imports}")
        self.assertEqual(set(re.findall(r"^import\s+(\w+)", feature("MirsaMultitaskFastSwitch.swift"), re.M)), {"Foundation"})
        objc_imports = set(re.findall(r"^#(?:import|include)\s+<([^>]+)>", feature("MirsaMultitaskRelaunch.m"), re.M))
        self.assertTrue(objc_imports <= {"Foundation/Foundation.h", "objc/runtime.h", "objc/message.h", "signal.h", "unistd.h"}, objc_imports)
        prewarm_imports = set(re.findall(r"^#(?:import|include)\s+<([^>]+)>", feature("MirsaMultitaskPrewarm.m"), re.M))
        self.assertTrue(prewarm_imports <= {"Foundation/Foundation.h", "fcntl.h", "sys/stat.h", "unistd.h", "string.h",
                                            "limits.h", "mach-o/loader.h"}, prewarm_imports)

    def test_never_touches_container_data(self):
        banned = [r"\bcontainerData\b", r"\bdataDir\s*\(", r"Container/Data", r"\bcontainerApps\b", r"\bappDir\s*\(",
                  r"\bgetenv\s*\(", r"\bsetenv\s*\(", r"CFFIXED_USER_HOME", r"\bNSTemporaryDirectory\b",
                  r"\bNSUserDefaults\b", r"aircard\.guest\.", r"Documents"]
        for name in SWIFT + OBJC:
            text = code_only(feature(name))
            for pattern in banned:
                self.assertIsNone(re.search(pattern, text), f"{name}: {pattern}")
        # Only the store writes or deletes files, and each sink is behind MTPathGuard.
        for name in ["MirsaMultitaskCore.swift", "MirsaMultitaskOverlay.swift", "MirsaMultitaskSettings.swift",
                     "MirsaMultitaskFastSwitch.swift", "MirsaMultitaskFastRuntime.swift"]:
            text = code_only(feature(name))
            for sink in [r"removeItem", r"write\(to:", r"createDirectory", r"\bFileHandle", r"\bfopen", r"\bmoveItem", r"\bcopyItem"]:
                self.assertIsNone(re.search(sink, text), f"{name}: {sink}")
        runtime = code_only(feature("MirsaMultitaskRuntime.swift"))
        self.assertEqual(runtime.count("removeItem"), 1)
        self.assertEqual(runtime.count(".write(to:"), 1)
        for sink in ["try? FileManager.default.removeItem", "try data.write(to:"]:
            before = runtime[:runtime.index(sink)]
            self.assertIn("guard MTPathGuard.isAllowedWrite(url.path, hostHome: homePath)", before[-400:], sink)
        for sink in [r"\bmoveItem", r"\bcopyItem", r"\bFileHandle", r"\bfopen"]:
            self.assertIsNone(re.search(sink, runtime), sink)
        core = code_only(feature("MirsaMultitaskCore.swift"))
        self.assertIn('if comps.contains("Container") { return false }', core)
        self.assertIn('home + "/Library/Application Support/" + folder + "/"', core)
        self.assertIn('home + "/Library/Caches/" + folder + "/"', core)

    def test_defaults_written_only_by_mirsa_itself(self):
        runtime = code_only(feature("MirsaMultitaskRuntime.swift"))
        host = runtime[runtime.index("enum MirsaMultitaskHostBridge"):]
        guest = runtime[runtime.index("enum MirsaMultitaskGuest"):runtime.index("enum MirsaMultitaskHostBridge")]
        self.assertNotIn("UserDefaults.standard.set", guest)
        self.assertNotIn("UserDefaults.standard.set", code_only(feature("MirsaMultitaskOverlay.swift")))
        self.assertEqual(host.count("UserDefaults.standard.set("), 1)
        self.assertIn("UserDefaults.standard.set(journal.encoded, forKey: MirsaMultitaskKeys.handle)", host)
        # A handle drag inside a container goes to the journal in Mirsa's own folder.
        self.assertIn("store.update { $0.handleJournal = position }", feature("MirsaMultitaskOverlay.swift"))

    def test_toggle_defaults_off_and_gates_everything(self):
        core = feature("MirsaMultitaskCore.swift")
        self.assertIn('static let enabled = "mirsa.multitask.enabled"', core)
        self.assertIn("static let enabledDefault = false", core)
        settings = feature("MirsaMultitaskSettings.swift")
        self.assertIn("@AppStorage(MirsaMultitaskKeys.enabled) private var enabled = MirsaMultitaskKeys.enabledDefault", settings)
        runtime = feature("MirsaMultitaskRuntime.swift")
        prepare = runtime[runtime.index("static func prepare(bundlePath"):runtime.index("static func arm()")]
        self.assertIn("guard MTGate.enabled(from: defaults.object(forKey: MirsaMultitaskKeys.enabled)) else { return }", prepare)
        self.assertLess(prepare.index("context = nil"), prepare.index("guard MTGate.enabled"))
        arm = runtime[runtime.index("static func arm()"):runtime.index('@_cdecl("mirsa_multitask_guest_prepare")')]
        self.assertIn("guard let context, let store, MTGate.overlayAllowed(enabled: true, guestRunning: true) else { return }", arm)
        self.assertIn("guard isEnabled else { return }", runtime[runtime.index("static func hostBecameActive"):])
        overlay = feature("MirsaMultitaskOverlay.swift")
        self.assertIn("guard shared == nil, let context = MirsaMultitaskGuest.context", overlay)

    def test_settings_toggle_is_in_apps_settings(self):
        view = read("ios-app/Apps/AppsView.swift")
        sheet = view[view.index("struct AppsSettingsSheet"):]
        self.assertEqual(sheet.count("MirsaMultitaskSettingsSection()"), 1)
        self.assertLess(sheet.index("navigationSection\n"), sheet.index("MirsaMultitaskSettingsSection()"))

    def test_loader_integration_order(self):
        loader = read("ios-app/Apps/GuestLoader.m")
        self.assertIn("extern void mirsa_multitask_guest_prepare(const char *bundlePath);", loader)
        self.assertIn("extern void mirsa_multitask_guest_arm(void);", loader)
        run = loader[loader.index("static int MirsaLoadAndRunGuest"):loader.index("/// Direct one-tap in-process launch")]
        self.assertEqual(run.count("mirsa_multitask_guest_prepare("), 1)
        self.assertEqual(run.count("mirsa_multitask_guest_arm()"), 1)
        prepare = run.index("mirsa_multitask_guest_prepare(bundlePath.fileSystemRepresentation)")
        # Before HOME moves to the guest and before +[NSBundle mainBundle] is swapped.
        self.assertLess(prepare, run.index("if (dataPath.length) MirsaPrepareDataDir(dataPath);"))
        self.assertLess(prepare, run.index("method_setImplementation(m, (IMP)MirsaGuestMainBundle)"))
        arm = run.index("mirsa_multitask_guest_arm();")
        # Only after the guest loaded and has an entry point, right before it runs.
        self.assertGreater(arm, run.index("if (!h || off == 0)"))
        self.assertLess(arm, run.index("int rc = entry(1, gargv, *_NSGetEnviron(), apple);"))
        runtime = feature("MirsaMultitaskRuntime.swift")
        self.assertIn('@_cdecl("mirsa_multitask_guest_prepare")', runtime)
        self.assertIn('@_cdecl("mirsa_multitask_guest_arm")', runtime)
        # Switches go through AppsStore.launch with all its checks, never a hand-written launch record.
        self.assertIn("store.launch(app)", runtime)
        self.assertIn("$0.location == .container", runtime)
        # A deliberate switch clears the loader's crash marker before the process ends.
        self.assertIn("gClearCrashMarker = clearMarker;", loader)
        self.assertLess(run.index("gClearCrashMarker = clearMarker;"), arm)
        overlay = feature("MirsaMultitaskOverlay.swift")
        leave = overlay[overlay.index("private func leave()"):]
        self.assertLess(leave.index("MirsaGuestEndedDeliberately()"), leave.index("MirsaMultitaskRelaunchHost($0)"))

    def test_host_hooks(self):
        app = read("ios-app/MirsaApp.swift")
        self.assertEqual(app.count("MirsaMultitaskHostBridge.hostBecameActive()"), 2)
        self.assertEqual(app.count("reconcileActivities(foreground: true)"), 2)

    def test_full_screen_overlay_adds_no_chrome_and_never_takes_key(self):
        overlay = code_only(feature("MirsaMultitaskOverlay.swift"))
        for chrome in ["UINavigationBar", "UIToolbar", "UINavigationController(", "UITabBar(", "makeKeyAndVisible", "makeKey()"]:
            self.assertNotIn(chrome, overlay)
        self.assertIn("window.isHidden = false", overlay)
        self.assertIn("if hit === self || hit === rootViewController?.view { return nil }", overlay)

    def test_liquid_glass_handle_and_switcher(self):
        overlay = feature("MirsaMultitaskOverlay.swift")
        self.assertIn("if #available(iOS 26.0, *)", overlay)
        self.assertIn("UIGlassEffect(style: clear ? .clear : .regular)", overlay)
        self.assertIn("MTGlass.makeView(style: style, clear: true, interactive: true)", overlay)
        self.assertIn("UIAccessibility.isReduceTransparencyEnabled", overlay)
        self.assertIn("MTHandlePosition.snap(center:", overlay)
        # Cards: tap switches, swipe up closes; buttons for minimize, close all, back.
        self.assertIn("v.onTap = { [weak self] id in self?.onEvent?(.tapCard(id)) }", overlay)
        self.assertIn("v.onClose = { [weak self] id in self?.onEvent?(.swipeUpCard(id)) }", overlay)
        self.assertIn("for event in MTLayout.buttonOrder", overlay)
        self.assertIn("preferredStyle: .alert", overlay)
        self.assertIn("override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .bottom }", overlay)
        self.assertIn("MTGestureClassifier.classify(sample, rtl: language.isRTL)", overlay)

    def test_every_theme_has_tokens(self):
        style = read("ios-app/Apps/MirsaStyle.swift")
        cases = re.search(r"enum MirsaTheme: String[^{]*\{\s*case ([^\n]+)", style).group(1)
        themes = [c.strip() for c in cases.split(",")]
        core = feature("MirsaMultitaskCore.swift")
        known = re.search(r"static let knownThemes = \[([^\]]+)\]", core).group(1)
        self.assertEqual(sorted(themes), sorted(re.findall(r'"(\w+)"', known)))
        for theme in themes:
            if theme != "liquid":
                self.assertIn(f'case "{theme}":', core)
        self.assertIn('static let theme = "mirsa.theme"', core)
        self.assertIn("MirsaTheme.key", style)
        self.assertIn('static let key = "mirsa.theme"', style)

    def test_localization_ar_en_for_every_key(self):
        core = feature("MirsaMultitaskCore.swift")
        keys_block = core[core.index("enum MTStringKey"):core.index("enum MTStrings")]
        keys = []
        for line in re.findall(r"case ([^\n]+)", keys_block):
            keys += [k.strip() for k in line.split(",")]
        table = core[core.index("private static let table"):core.index("/// The text for `key`")]
        for key in keys:
            m = re.search(r"\." + key + r": \[(.*?)\],\n", table, re.S)
            self.assertIsNotNone(m, key)
            entry = m.group(1)
            for lang in ["en", "ar", "de", "ckb", "kmr"]:
                hit = re.search(r"\." + lang + r': "((?:[^"\\]|\\.)+)"', entry)
                self.assertIsNotNone(hit, f"{key} {lang}")
                self.assertTrue(hit.group(1).strip(), f"{key} {lang}")
            ar = re.search(r'\.ar: "((?:[^"\\]|\\.)+)"', entry).group(1)
            self.assertTrue(re.search(r"[\u0600-\u06FF]", ar), f"{key} ar is not Arabic")
        self.assertEqual(language_cases(core), {"ar", "en", "de", "ckb", "kmr"})
        lang = read("ios-app/Apps/AppLanguage.swift")
        self.assertIn('static let key = "mirsa.appLanguage"', lang)
        self.assertIn('static let language = "mirsa.appLanguage"', core)

    def test_rtl_support(self):
        overlay = feature("MirsaMultitaskOverlay.swift")
        core = feature("MirsaMultitaskCore.swift")
        self.assertIn("var isRTL: Bool { self == .ar || self == .ckb }", core)
        self.assertIn("language.isRTL ? .forceRightToLeft : .forceLeftToRight", overlay)
        self.assertIn("MTLayout.initialScrollFraction(rtl: language.isRTL)", overlay)
        self.assertIn(".environment(\\.layoutDirection, direction)", feature("MirsaMultitaskSettings.swift"))
        self.assertGreaterEqual(overlay.count("semanticContentAttribute = direction"), 4)

    # MARK: fast switch (MirsaMultitaskFastSwitch.swift / MirsaMultitaskFastRuntime.swift / MirsaMultitaskPrewarm.m)

    def test_fast_switch_marker_written_only_for_switch_and_restore(self):
        overlay = code_only(feature("MirsaMultitaskOverlay.swift"))
        self.assertEqual(overlay.count("state.fastSwitch = fast?.0"), 2)
        perform = overlay[overlay.index("private func perform(_ effect: MTEffect)"):overlay.index("private func presentSwitcher()")]
        for case, has in [("case .switchTo(let id):", True), ("case .restore(let id):", True), ("case .returnToHost:", False),
                          ("case .closeAll(let ids):", False), ("case .closeCard(let id, let returnsToHost):", False)]:
            start = perform.index(case)
            nxt = perform.find("case .", start + len(case))
            body = perform[start:nxt if nxt > 0 else len(perform)]
            self.assertEqual("MTGuestFastSwitch.prepareSwitch" in body, has, case)
            self.assertEqual("state.fastSwitch = fast?.0" in body, has, case)
            if has:
                # Prewarm and marker happen before the process is asked to end.
                self.assertLess(body.index("prepareSwitch"), body.index("leave()"))
        host = code_only(feature("MirsaMultitaskFastRuntime.swift"))
        begin = host[host.index("func begin()"):host.index("private func decisionReason")]
        self.assertIn("MTFastSwitchPolicy.decide(enabled: enabled, marker: state.fastSwitch, pending: state.pending,", begin)
        # Single use: the marker is dropped by the first start that sees it, fast or not.
        self.assertIn("state.fastSwitch = nil", begin)
        self.assertLess(begin.index("state.fastSwitch = nil"), begin.index("guard case .fast(let id, _) = decision"))
        self.assertIn("state.fastSwitchUsedNonce = marker.nonce", begin)
        self.assertIn("guard !AppsStore.isSetupMode, !MirsaUITestHarness.active else { return }", begin)
        runtime = code_only(feature("MirsaMultitaskRuntime.swift"))
        arm = runtime[runtime.index("static func arm()"):runtime.index('@_cdecl("mirsa_multitask_guest_prepare")')]
        for line in ["state.launchCover = nil", "state.timeline = nil", "state.fastSwitch = nil"]:
            self.assertIn(line, arm)

    def test_fast_switch_keeps_every_launch_check(self):
        runtime = code_only(feature("MirsaMultitaskRuntime.swift"))
        ready = runtime[runtime.index("private static func launchWhenReady"):]
        self.assertLess(ready.index("fast.willLaunch(appID: appID)"), ready.index("store.launch(app)"))
        self.assertLess(ready.index("store.launch(app)"), ready.index("fast.didLaunch(appID: appID, store: store)"))
        self.assertIn("store.busy == nil", ready)
        self.assertIn("$0.location == .container", ready)
        # The fast files never write a loader record, launch a guest or relaunch by themselves.
        for name in ["MirsaMultitaskFastSwitch.swift", "MirsaMultitaskFastRuntime.swift", "MirsaMultitaskPrewarm.m"]:
            text = code_only(feature(name))
            for banned in ["aircard.guest", "MirsaGuestLaunchNow", "MirsaRelaunchSelf", "MirsaGuestLaunchCommit",
                           "MirsaGuestLaunchBegin", "MirsaMultitaskRelaunchHost", "store.launch(", ".launch(app"]:
                self.assertNotIn(banned, text, f"{name}: {banned}")
        # AppsStore.launch keeps its checks (team, certificate, re-sign, ownership lease, token commit).
        store = read("ios-app/Apps/AppsStore.swift")
        launch = store[store.index("func launch(_ app: ManagedApp, jitTargetHost: String?)"):store.index("private func relaunchViaNotification")]
        for check in ["guard containerOperationsAllowed(), !pendingInstallInProgress else { return }",
                      "if containerTeamMismatch { error = L.t(\"err.teamMismatch\"); return }",
                      "if containerCertMismatch { error = L.t(\"err.certMismatch\"); return }",
                      "performStagedContainerResign(app", "PortableBackup43Ownership.shared.beginMutation()",
                      "MirsaGuestLaunchCommit(token) != 0", "if MirsaRelaunchSelf(token) != 0"]:
            self.assertIn(check, launch, check)
        self.assertNotIn("MTFastSwitch", launch)
        # Helpers the fast path reads are read-only.
        helper = store[store.index("var guestLaunchHandedOff: Bool"):store.index("static func openInstalledApp")]
        self.assertNotIn("=", helper.replace("==", "").replace("!=", "").replace("$0.location == .container", ""))
        main = read("ios-app/Apps/main.m")
        self.assertLess(main.index("MirsaGuestLaunchIfRequested(argc, argv);"), main.index("mirsa_swift_main();"))

    def test_fast_switch_prewarm_is_read_only_and_never_runs_app_code(self):
        prewarm = code_only(feature("MirsaMultitaskPrewarm.m"))
        for banned in ["dlopen", "dlsym", "mmap", "O_WRONLY", "O_RDWR", "O_CREAT", "unlink", "rename(", "write(",
                       "writeToFile", "createFile", "removeItem", "moveItem", "copyItem", "NSUserDefaults", "getenv",
                       "Container/Data", "Documents", "setenv", "posix_spawn", "system("]:
            self.assertNotIn(banned, prewarm, banned)
        self.assertEqual(prewarm.count("open("), 2)
        self.assertEqual(prewarm.count("O_RDONLY | O_NOFOLLOW | O_CLOEXEC"), 2)
        self.assertIn("F_RDADVISE", prewarm)
        self.assertIn("F_ADDFILESIGS_RETURN", prewarm)
        self.assertIn("if (files >= MTMaxFiles || budget <= 0) break;", prewarm)
        fast = code_only(feature("MirsaMultitaskFastSwitch.swift"))
        self.assertIn('!comps.contains(".."), !comps.contains(".") else { return nil }', fast)
        self.assertIn('return "/" + (comps.dropLast() + [targetAppID + ".app"]).joined(separator: "/")', fast)
        runtime = code_only(feature("MirsaMultitaskFastRuntime.swift"))
        # Guest side reaches only sibling bundles of the running one; host side asks AppsStore.
        self.assertIn("MTPrewarmLimits.siblingBundlePath(runningBundlePath: context.bundlePath, targetAppID: appID)", runtime)
        self.assertIn("AppsStore.shared.multitaskBundlePath(for: appID)", runtime)
        # A cached record is used only when the bundle on disk is unchanged.
        guest = code_only(feature("MirsaMultitaskRuntime.swift"))
        self.assertIn("record.usable(for: MTPrewarm.currentFingerprint(appID: appID, bundlePath: bundlePath), now: Date())", guest)
        self.assertIn("let hit = cached?.usable(for: result.record?.fingerprint, now: Date()) ?? false", runtime)

    def test_fast_switch_cover_and_fallback_home(self):
        app = read("ios-app/MirsaApp.swift")
        self.assertIn("else if fastSwitch.active { MTFastSwitchCoverView(host: fastSwitch) } else { ContentView() }", app)
        self.assertLess(app.index("AppsStore.isSetupMode { SetupView() }"), app.index("MTFastSwitchCoverView(host: fastSwitch)"))
        # Deferred while the cover is up, run once if Mirsa opens instead.
        self.assertIn("!MirsaUITestHarness.active, !fastSwitch.active { await AppStoreSectionModel.shared.refresh() }", app)
        self.assertIn("if !active, PortableBackup43Startup.failure == nil { runDeferredStartup() }", app)
        deferred = app[app.index("func runDeferredStartup()"):]
        for step in ["AppStoreSectionModel.shared.refresh()", "ForgeStore.shared.syncFixInbox()", "MirsaManagedTmp.recoverInterruptedWork()",
                     "SigningCrashRecordStore.consumeStale()", "resumeAfterLocalDevVPN", "StoreWishlistNotifications.schedule()"]:
            self.assertIn(step, deferred, step)
        runtime = code_only(feature("MirsaMultitaskFastRuntime.swift"))
        self.assertIn("MTStrings.f(.switchFailed, language, appName)", runtime)
        self.assertIn("MTCoverMachine.hostMaxCoverSeconds", runtime)
        self.assertIn("MTCoverMachine.guestMaxCoverSeconds", runtime)
        # Covers show only Mirsa's own snapshot cache.
        self.assertIn("store.snapshotURL(appID: id).flatMap { UIImage(contentsOfFile: $0.path) }", runtime)
        overlay = code_only(feature("MirsaMultitaskOverlay.swift"))
        self.assertIn("store.snapshotURL(appID: context.appID).flatMap { UIImage(contentsOfFile: $0.path) }", overlay)
        self.assertLess(overlay.index("showLaunchCoverIfHandedOver()"), overlay.index("if let record = MirsaMultitaskGuest.pendingRestore {"))

    def test_fast_switch_timing_is_local_only(self):
        runtime = code_only(feature("MirsaMultitaskFastRuntime.swift"))
        self.assertIn('OSSignposter(subsystem: "com.alaa.mirsa", category: "multitask-switch")', runtime)
        self.assertIn('Logger(subsystem: "com.alaa.mirsa", category: "multitask-switch")', runtime)
        # Log lines carry numbers and reasons only, never a path or an app name.
        for line in re.findall(r'MTSwitchLog\.event\([^\n]+', runtime):
            self.assertNotIn("Path", line)
            self.assertNotIn("appName", line)
            self.assertNotIn("appID", line.split(",", 1)[1])


def language_cases(core):
    block = core[core.index("enum MTLanguage"):core.index("enum MTStringKey")]
    return set(x.strip() for x in re.search(r"case ([^\n]+)", block).group(1).split(","))


if __name__ == "__main__":
    unittest.main()
