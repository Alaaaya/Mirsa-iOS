#!/usr/bin/env python3
"""Source-backed binding/action checks. Not a substitute for native whole-target CI."""
import os, pathlib, re, subprocess, tempfile
ROOT = pathlib.Path(__file__).resolve().parents[1]
source = (ROOT / 'ios-app/Apps/AppsView.swift').read_text()
apps = source.split('struct AppsTab: View {', 1)[1].split('// MARK: - Hero card', 1)[0]
choice = source.split('struct InstallChoiceSheet: View {', 1)[1].split('// MARK: - Login', 1)[0]


def declaration(text, signature):
    start = text.index(signature)
    brace = text.index('{', start)
    depth = 1
    end = brace + 1
    while depth:
        depth += (text[end] == '{') - (text[end] == '}')
        end += 1
    return text[start:end]


chain = ['contentLayout', 'importPresentations', 'installPresentations',
         'settingsPresentations', 'dockLaunchEvents', 'sceneLaunchEvents',
         'utilityPresentations', 'shortcutAlert', 'infoPresentation',
         'errorAlert', 'launchAlert', 'repairAlert', 'startupTasks']
for previous, name in zip(chain, chain[1:]):
    body = declaration(apps, f'private var {name}: some View')
    assert body.split('{', 1)[1].strip().startswith(previous + '\n'), name
assert 'var body: some View { startupTasks }' in apps
for name in ['shortcutAlert', 'errorAlert', 'launchAlert', 'repairAlert']:
    assert declaration(apps, f'private var {name}: some View').count('.alert(') == 1
assert not re.search(r'\.(?:alert|sheet|confirmationDialog)\([^\n]*Binding\(', source)
assert '@ViewBuilder\n    private var homeLayoutContent: some View' in apps
assert '@ViewBuilder\n    private var homeVariants: some View' in apps
assert '@ViewBuilder\n    private var listLayoutContent: some View' in apps
assert 'AnyView(' not in source
assert source.count('.alert(') == 6
assert source.count('.confirmationDialog(') == 1
assert 'Binding<Bool>(get: { store.containerInstallConflict != nil }, set: { _ in })' in choice
for action in ['.replaceKeepingData', '.newIsolated', '.cancel']:
    assert f'resolveContainerConflict({action})' in choice
for callback in ['Task { await store.delete(app, vm: vm) }',
                 'if scenePhaseForUpdates == .active { launchIfIdle(app) }',
                 'store.cancelGuestLaunch(background: scenePhaseForUpdates != .active)',
                 'store.cancelGuestLaunch(background: true)',
                 'store.confirmLaunch(a)', 'Task { await store.installSelf(vm: vm) }']:
    assert callback in apps, callback
names = ['pendingInstallBinding', 'diagnosticShareBinding', 'shortcutPresented',
         'errorPresented', 'launchPresented', 'repairPresented']
bindings = '\n'.join(declaration(apps, f'private var {name}: Binding').replace('private var ', 'var ', 1) for name in names)
fixture = '''import Foundation
@propertyWrapper struct Binding<Value> {
    let get: () -> Value
    let set: (Value) -> Void
    init(get: @escaping () -> Value, set: @escaping (Value) -> Void) { self.get = get; self.set = set }
    var wrappedValue: Value { get { get() } nonmutating set { set(newValue) } }
}
struct PendingImport { let id: Int }
struct ManagedApp { let id: String }
struct ForgeShareItem { let url: URL }
final class AppsStore {
    var pending: PendingImport? = PendingImport(id: 7)
    var explicitIncomingInstall = false
    var error: String? = "error"
    var launchCandidate: ManagedApp? = ManagedApp(id: "guest")
    var busy: String?
    var needsRepair = true
    var cancellations = 0
    func cancelPending() { cancellations += 1; pending = nil }
}
@propertyWrapper struct TestState<Value> {
    final class Box { var value: Value; init(_ value: Value) { self.value = value } }
    let box: Box
    init(wrappedValue: Value) { box = Box(wrappedValue) }
    var wrappedValue: Value { get { box.value } nonmutating set { box.value = newValue } }
}
struct PresentationState {
    let store = AppsStore()
    @TestState var showURLImport = false
    @TestState var showPicker = false
    @TestState var diagnosticShareURL: URL? = URL(fileURLWithPath: "/safe/report")
    @TestState var shortcutError: String? = "shortcut"
BINDINGS
}
@main struct Checks {
    static func main() {
        let s = PresentationState()
        precondition(s.pendingInstallBinding.wrappedValue?.id == 7)
        s.showURLImport = true
        precondition(s.pendingInstallBinding.wrappedValue == nil)
        s.pendingInstallBinding.wrappedValue = nil
        precondition(s.store.cancellations == 0)
        s.showURLImport = false; s.showPicker = true
        precondition(s.pendingInstallBinding.wrappedValue == nil)
        s.pendingInstallBinding.wrappedValue = nil
        precondition(s.store.cancellations == 0)
        s.showPicker = false; s.store.explicitIncomingInstall = true
        precondition(s.pendingInstallBinding.wrappedValue == nil)
        s.pendingInstallBinding.wrappedValue = nil
        precondition(s.store.cancellations == 0)
        s.store.explicitIncomingInstall = false
        s.pendingInstallBinding.wrappedValue = PendingImport(id: 9)
        precondition(s.store.pending?.id == 7 && s.store.cancellations == 0)
        s.pendingInstallBinding.wrappedValue = nil
        precondition(s.store.pending == nil && s.store.cancellations == 1)
        precondition(s.diagnosticShareBinding.wrappedValue?.url == s.diagnosticShareURL)
        s.diagnosticShareBinding.wrappedValue = nil
        precondition(s.diagnosticShareURL == nil)
        precondition(s.shortcutPresented.wrappedValue && s.errorPresented.wrappedValue)
        s.shortcutPresented.wrappedValue = true; s.errorPresented.wrappedValue = true
        precondition(s.shortcutError != nil && s.store.error != nil)
        s.shortcutPresented.wrappedValue = false; s.errorPresented.wrappedValue = false
        precondition(s.shortcutError == nil && s.store.error == nil)
        precondition(s.launchPresented.wrappedValue)
        s.launchPresented.wrappedValue = true
        precondition(s.store.launchCandidate != nil)
        s.launchPresented.wrappedValue = false
        precondition(s.store.launchCandidate == nil)
        precondition(s.repairPresented.wrappedValue)
        s.store.busy = "busy"; precondition(!s.repairPresented.wrappedValue)
        s.store.busy = nil; s.store.error = "error"; precondition(!s.repairPresented.wrappedValue)
        s.store.error = nil; s.repairPresented.wrappedValue = true
        precondition(s.store.needsRepair)
        s.repairPresented.wrappedValue = false
        precondition(!s.store.needsRepair)
        print("PASS actual typed presentation bindings, cancellation guards, dismissal, and repair visibility")
    }
}
'''.replace('BINDINGS', bindings)
with tempfile.TemporaryDirectory(prefix='apps-boundaries55-') as tmp:
    path = pathlib.Path(tmp); file = path / 'Bindings.swift'; file.write_text(fixture)
    swiftc = os.environ.get('SWIFTC', 'swiftc')
    subprocess.run([swiftc, '-swift-version', '5', '-parse-as-library', str(file), '-o', str(path / 'bindings')], check=True, timeout=90)
    subprocess.run([str(path / 'bindings')], check=True, timeout=15)
print('PASS ordered opaque presentation boundaries, all alert isolation, explicit conflict choices and result-builder siblings')
print('Native whole-production-target xcodebuild remains mandatory before FULL.')
