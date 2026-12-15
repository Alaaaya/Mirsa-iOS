"""Source invariants only. NOT Swift compilation, behavior or security clearance."""
import pathlib, re, subprocess, unittest
ROOT = pathlib.Path(__file__).resolve().parents[2]
BASE = "0f583491ce1b0a5ba107eb5f2dab2ad72f7ff895"
def read(p): return (ROOT / p).read_text()
def old(p): return subprocess.check_output(["git", "show", BASE + ":" + p], cwd=ROOT, text=True)
def section(s, first, last): return s[s.index(first):s.index(last,s.index(first))]
class InstalledSourceChecks(unittest.TestCase):
    def test_certificate_card_exact(self):
        path="ios-app/Apps/CertificateInstall.swift"
        first="                    ForEach(identities) { id in"
        last="                    if working { ProgressView() }"
        current = section(read(path), first, last)
        # Sound preparation adds only a busy interlock to the existing action.
        self.assertEqual(current.count(" || soundEditor.busy"), 1)
        self.assertEqual(section(old(path), first, last), current.replace(" || soundEditor.busy", "", 1))
    def test_certificate_backend_exact(self):
        path="ios-app/Apps/CertificateOTA.swift"
        marker="import SwiftUI\nstruct OwnCertificateDeviceSetup"
        self.assertEqual(old(path).split(marker)[0], read(path).split("/// Ends a UIKit background task")[0])
    def test_no_setup_ui(self):
        for path in ["ios-app/Apps/CertificateInstall.swift", "ios-app/Apps/CertificateOTA.swift", "ios-app/Apps/AppsView.swift"]:
            self.assertNotIn("OwnCertificateDeviceSetup", read(path))
        self.assertNotIn("if let udid = storedUDID", read("ios-app/Apps/CertificateInstall.swift"))
    def test_same_intent_types(self):
        path="ios-app/Apps/AppsIntents.swift"
        pattern=r"struct (\w+): AppIntent"
        self.assertEqual(re.findall(pattern,old(path)),re.findall(pattern,read(path)))
        self.assertNotIn("RenewMirsaIntent",read(path))
    def test_single_app_unchanged(self):
        path="ios-app/Apps/AppsIntents.swift"
        self.assertEqual(section(old(path),"struct RefreshAppIntent:","struct RefreshAllAppsIntent:"),section(read(path),"struct RefreshAppIntent:","struct RefreshAllAppsIntent:"))
    def test_existing_entries_shared(self):
        self.assertEqual(read("ios-app/Apps/AppsIntents.swift").count("await MirsaRenewalCoordinator.run("),2)
        self.assertIn("await MirsaRenewalCoordinator.run(",read("ios-app/Apps/AppsView.swift"))
        self.assertNotIn("MirsaRenewalCoordinator.run(",read("ios-app/Apps/DailyRefreshShortcutView.swift"))
    def test_foreground_intents(self):
        s=read("ios-app/Apps/AppsIntents.swift")
        self.assertIn("openAppWhenRun: Bool = true",section(s,"struct RefreshAppsIntent","struct MirsaAppShortcuts"))
        self.assertIn("openAppWhenRun = true",section(s,"struct RefreshAllAppsIntent","struct OpenAppInMirsaIntent"))
    def test_self_renew_uses_existing_installself_without_false_success(self):
        s=read("ios-app/Apps/MirsaNativeRefresh.swift")
        self.assertIn("static let isReady = false",s)
        self.assertLess(s.index("guard Self.isReady else"), s.index("MirsaSelfRenewReceipt.recordPending"))
        self.assertIn("includeLegacySelf: false",s)          # no second, hidden self path
        self.assertEqual(s.count("await store.installSelf(vm: vm, from: nil, feedback: false)"),1)
        self.assertNotIn("succeeded: true",s)
        self.assertIn("!pendingSelf && selfOK && report.failed.isEmpty",s)
        self.assertIn("if hadInterruptedInstall && !completedUpdate && !renewed",read("ios-app/Apps/AppsStore.swift"))
        self.assertNotIn("if includeLegacySelf, withinDays != nil",read("ios-app/Apps/AppsStore.swift"))
        self.assertIn("let result: MirsaRenewalResult?",read("ios-app/Apps/AppsStore.swift"))
        self.assertIn("result?.succeeded",read("ios-app/Apps/AppsStore.swift"))
    def test_detailed_app_and_container_results_preserved(self):
        s=read("ios-app/Apps/MirsaNativeRefresh.swift")
        for text in ["refreshAllDetailed", "report.renewed.count", "report.attempted", "report.failed", ".container", "await store.resign(app)", "app.name", "defer { running = false }"]:
            self.assertIn(text,s)
    def test_five_language_guide(self):
        s=read("ios-app/Apps/DailyRefreshShortcutView.swift")
        rows=[l for l in s.splitlines() if "static var " in l and "tr5(" in l]
        self.assertEqual(len(rows),6)
        for l in rows:
            for language in ["de:", "ckb:", "kmr:"]: self.assertIn(language,l)
    def test_shared_shortcuts_replace_manual_steps(self):
        s=read("ios-app/Apps/DailyRefreshShortcutView.swift")
        base="Link(destination: DailyRenewalCopy.baseURL)"
        automation="Link(destination: DailyRenewalCopy.automationURL)"
        self.assertIn(base,s)
        self.assertIn(automation,s)
        self.assertLess(s.index(base),s.index(automation))
        self.assertIn("https://www.icloud.com/shortcuts/9969c57fc21f44edbe8de4f7f630424b",s)
        self.assertIn("https://www.icloud.com/shortcuts/c1c2ad3bca324d69a47ab65fc51d365d",s)
        self.assertIn("١. ضيف شورتكت التجديد",s)
        self.assertIn("٢. ضيف أتمتة الشروق",s)
        self.assertIn("select your LocalDevVPN and Mirsa actions if asked",s)
        self.assertIn("Then add the sunrise automation",s)
        self.assertIn("Automatic VPN disconnection is not guaranteed.",s)
        self.assertNotIn("recipeText",s)
        self.assertNotIn("UIPasteboard",s)
        self.assertNotIn("Try renewing now",s)
        self.assertEqual(s.count("Link(destination:"),2)
        self.assertIn("DailyRefreshShortcutSheet()",read("ios-app/Apps/AppsView.swift"))
        for false_promise in ["without opening Mirsa", "turn “Show When Run” off", "runs on its own"]:
            self.assertNotIn(false_promise,s)

    def test_installed_signing_implementation_preserved(self):
        p="rust-core/src/personal_sign.rs"
        s=read(p)
        insertion='#[path = "native_exact_refresh.rs"]\npub(crate) mod exact_refresh;\n#[path = "native_automatic_handoff.rs"]\npub(crate) mod automatic_handoff;\n'
        self.assertEqual(old(p),s.replace(insertion,""))
        p="rust-core/src/personal_nested.rs"
        self.assertEqual(old(p),read(p).replace("pub(super) fn authorized(", "fn authorized("))
    def test_explicit_resign_outcomes(self):
        s=read("ios-app/Apps/AppsStore.swift")
        body=section(s,"    func resign(_ app:", "    // MARK: Real apps")
        self.assertIn("async -> ContainerResignOutcome",body)
        self.assertIn("return .skipped(",body)
        self.assertIn("return .failed(error ??",body)
        self.assertIn("return .completed",body)
        self.assertIn("return .failed(error.localizedDescription)",body)
        self.assertNotIn("else { return }",body)
    def test_checkmark_only_explicit_completion(self):
        s=section(read("ios-app/Apps/MirsaNativeRefresh.swift"),"    private static func containerLine", "    private static func failure")
        self.assertIn('case .completed: return',s)
        self.assertEqual(s.count("✓"),1)
        self.assertIn("case .failed(let reason)",s)
        self.assertIn("case .skipped(let reason)",s)
    def test_remainder_unattempted_after_stop(self):
        s=read("ios-app/Apps/MirsaNativeRefresh.swift")
        self.assertIn("if stopped {",s)
        self.assertIn("Not attempted after an earlier failure or skip.",s)
        self.assertIn("case .failed, .skipped: stopped = true",s)
        self.assertIn("outcome = await store.resign(app)",s)
        self.assertNotIn("if let error = store.error",s)
    def test_default_changed_certificate_only(self):
        s=read("ios-app/Apps/MirsaNativeRefresh.swift")
        self.assertIn("containerPolicy: ContainerPolicy = .changedCertificateOnly",s)
        self.assertIn("containers = report.containers",s)
        self.assertIn("for result in containers",s)
        part=section(read("ios-app/Apps/AppsIntents.swift"),"struct RefreshAppsIntent","struct MirsaAppShortcuts")
        self.assertNotIn("containerPolicy: .all",part)
    def test_all_only_existing_all_intent(self):
        s=read("ios-app/Apps/AppsIntents.swift")
        self.assertEqual(s.count("containerPolicy: .all"),1)
        self.assertIn("containerPolicy: .all",section(s,"struct RefreshAllAppsIntent","struct OpenAppInMirsaIntent"))
        for p in ["ios-app/Apps/AppsView.swift","ios-app/Apps/DailyRefreshShortcutView.swift"]:
            self.assertNotIn("containerPolicy: .all",read(p))
    def test_changed_certificate_path_explicitly_skips(self):
        s=read("ios-app/Apps/AppsStore.swift")
        part=section(s,"    func resignContainerIfCertChanged", "    @discardableResult\n    func resign(")
        self.assertIn("guard a.signedSerial != serial",part)
        self.assertIn("Certificate unchanged; not attempted.",part)
        for status in [".completed", ".failed(", ".skipped("]: self.assertIn(status,part)
        self.assertIn("report.containers = await resignContainerIfCertChanged()",s)

    def test_floating_add_menu_keeps_only_imports(self):
        s=section(read("ios-app/Apps/AppsView.swift"),"    private var fab:",'.accessibilityIdentifier("apps-fab")')
        self.assertIn("MirsaAddMenu(onFiles: { showPicker = true }, onLink: { showURLImport = true }, onBrowser: { showBrowser = true })",s)
        for token in ["showHidden", "eye.slash", "apps-hidden", "التطبيقات المخفية"]:
            self.assertNotIn(token,s)
        menu=read("ios-app/Apps/MirsaAddMenu.swift")
        for token in ["من الملفات","من رابط","المتصفح"]: self.assertIn(token,menu)

    def test_private_calculator_entry_keeps_existing_pin(self):
        dock=section(read("ios-app/Apps/ExpandableGlassDock.swift"),"static func actions(for tab:", "case .sources:")
        for token in ['"apps-files"', '"apps-link"', '"apps-calculator"', '"Calculator"', '"آلة حاسبة"', '"Taschenrechner"', '"ژمێرەر"', '"Hesêbker"']:
            self.assertIn(token,dock)
        for token in ['"apps-hidden"', 'التطبيقات المخفية']:
            self.assertNotIn(token,dock)
        s=read("ios-app/Apps/AppsView.swift")
        for token in ['case "apps-hidden"', 'publisher(for: .mirsaShowHidden)', 'post(name: .mirsaShowHidden', 'onTitleLongPress']:
            self.assertNotIn(token,s)
        self.assertIn('case "apps-calculator": showCalculator = true',s)
        self.assertIn('MirsaCalculatorView(store: hiddenStore)',s)
        self.assertIn('pendingPrivateLaunch = $0',s)
        self.assertIn('if scenePhaseForUpdates == .active { launchIfIdle(app) }',s)
        calc=read("ios-app/Apps/MirsaCalculatorView.swift")
        for token in ['store.unlock(code)', 'try store.setPIN(code)', 'first == code', 'if !store.hasPIN && store.health == .ok', 'calculatorEntry: true']:
            self.assertIn(token,calc)
        self.assertNotIn('HiddenPINPad',calc)
        gate=read("ios-app/Apps/HiddenAppsView.swift")
        self.assertIn('calculatorEntry && (!store.isUnlocked || store.health != .ok)',gate)
        self.assertIn('Button { onLaunch?(app) }',gate)
        self.assertIn('hidden.unhide(HiddenAppID(.main, app.id))',gate)
        self.assertIn('.buttonStyle(.borderless)',gate)
        self.assertNotIn('LAContext',calc)

    def test_code_recovery_and_change_are_authorized(self):
        store=read("ios-app/Apps/HiddenAppsStore.swift")
        auth=section(store,"    func authenticatePINRecovery(", "    func cancelPINRecovery(")
        self.assertIn("context.canEvaluatePolicy(.deviceOwnerAuthentication",auth)
        self.assertIn("context.evaluatePolicy(.deviceOwnerAuthentication",auth)
        self.assertIn("guard recoveryRequest == request",auth)
        self.assertIn("!Task.isCancelled",auth)
        reset=section(store,"    func recoverPIN(", "    private func replacePIN(")
        self.assertIn("guard recoveryAuthorized",reset)
        self.assertIn("recoveryAuthorized = false",reset)
        self.assertIn("isUnlocked = false",reset)
        self.assertNotIn("hiddenIDs",reset)
        change=section(store,"    func changeUnlockedPIN(", "    /// A successful system challenge")
        self.assertIn("guard isUnlocked",change)
        view=read("ios-app/Apps/MirsaCalculatorView.swift")
        self.assertIn("recoverySequence.press(key)",view)
        self.assertIn("if verified { showRecovery = true }",view)
        self.assertIn("if p == .background { store.cancelPINRecovery()",view)
        gate=read("ios-app/Apps/HiddenAppsView.swift")
        self.assertIn('Button(tr5("Change code", "غيّر الرمز"',gate)
        changeview=read("ios-app/Apps/HiddenCodeChangeView.swift")
        self.assertIn("HiddenPINPad(mode: .create",changeview)
        self.assertIn("try store.recoverPIN(code)",changeview)
        self.assertIn("try store.changeUnlockedPIN(code)",changeview)

    def test_calculator_arithmetic_and_code_candidates(self):
        import shutil, tempfile
        swift=shutil.which("swift")
        if not swift: self.skipTest("Swift unavailable on this host; CI runs this model")
        checks = """
var c = MirsaCalculatorModel()
func enter(_ text: String) { for ch in text { c.press(String(ch)) } }
enter("12"); c.press("+"); enter("3"); c.press("=")
assert(c.display == "15")
assert(c.takeCodeCandidate() == nil)
c.clear(); enter("9"); c.press("÷"); enter("0"); c.press("=")
assert(c.display == "Error")
c.clear(); enter("001234"); assert(c.takeCodeCandidate() == "001234")
assert(c.takeCodeCandidate() == nil)
c.clear(); enter("1234"); c.press("+"); enter("0")
assert(c.takeCodeCandidate() == nil)
c.press("="); assert(c.takeCodeCandidate() == nil)
enter("5678"); assert(c.takeCodeCandidate() == "5678")
c.clear(); enter("12"); c.press("."); enter("34")
assert(c.takeCodeCandidate() == nil)
c.clear(); enter("20"); c.press("%"); assert(c.display == "0.2")
c.clear(); enter("2"); c.press("+"); enter("3"); c.press("×"); enter("4"); c.press("=")
assert(c.display == "20")
c.clear(); enter("1234"); c.press("AC"); assert(c.takeCodeCandidate() == nil)
c.clear(); enter("0"); c.press("."); enter("1"); c.press("+"); enter("0"); c.press("."); enter("2"); c.press("=")
assert(c.display == "0.3")
var recovery = MirsaCalculatorRecoverySequence()
let sequence = Array(repeating: "+", count: 5) + Array(repeating: "−", count: 5) + Array(repeating: "=", count: 5)
for key in sequence.dropLast() { assert(!recovery.press(key)) }
assert(recovery.press("="))
assert(!recovery.press("="))
recovery.clear()
for key in sequence.prefix(8) { assert(!recovery.press(key)) }
assert(!recovery.press("7"))
for key in sequence.suffix(7) { assert(!recovery.press(key)) }
recovery.clear()
for key in sequence.prefix(10) { assert(!recovery.press(key)) }
recovery.clear()
for _ in 0..<5 { assert(!recovery.press("=")) }
print("Calculator arithmetic, standalone-code and recovery sequence checks passed")
"""
        with tempfile.TemporaryDirectory() as d:
            path=pathlib.Path(d)/"calculator.swift"
            path.write_text(read("ios-app/Apps/MirsaCalculatorModel.swift")+checks)
            subprocess.run([swift,str(path)],check=True,cwd=ROOT)

if __name__=="__main__": unittest.main()
