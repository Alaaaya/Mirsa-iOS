#!/usr/bin/env python3
"""Exact Notes modifier regression. Darwin additionally typechecks real SwiftUI.
Dependency shells replace app services only; never claims full AppsTab typecheck.
"""
import argparse, hashlib, json, os, pathlib, platform, subprocess, tempfile
p=argparse.ArgumentParser();p.add_argument('--production-ref',required=True);p.add_argument('--report',type=pathlib.Path);a=p.parse_args()
r=pathlib.Path(__file__).resolve().parents[1];path='ios-app/Apps/AppsView.swift';source=(r/path).read_text()
ref=subprocess.check_output(['git','rev-parse',a.production_ref],cwd=r,text=True).strip()
assert (r/path).read_bytes()==subprocess.check_output(['git','show',ref+':'+path],cwd=r)
start=source.index('@MainActor\nprivate struct MirsaNotesRepairAlerts55: ViewModifier {');end=source.index('\nenum AppsSegment',start);modifier=source[start:end]
assert '.modifier(MirsaNotesRepairAlerts55(plan: $notesRepairPlan,' in source
assert 'message: $notesRepairMessage, store: store))' in source
assert 'get: { notesRepairMessage != nil }' not in source
assert 'guard let currentPlan = plan, store.busy == nil else { return }' in modifier
assert modifier.count('Binding<Bool>(get:')==2
shell='''import Foundation
@MainActor final class AppsStore { var busy: String? }
enum MirsaGuestNotesRepair {
    struct Plan { var restoring: Bool; var files: [String] }
    static var calls = 0
    static func restore(_ plan: Plan) throws -> Int { calls += 1; return plan.files.count }
    static func quarantine(_ plan: Plan) throws -> Int { calls += 1; return plan.files.count }
}
func tr(_ en: String, _ ar: String) -> String { en }
enum L { static func t(_ key: String) -> String { key } }
enum MirsaTr { static func lit(_ value: String) -> String { value } }
'''
report={'sourceCommit':ref,'appsViewSHA256':hashlib.sha256(source.encode()).hexdigest(),'modifierSHA256':hashlib.sha256(modifier.encode()).hexdigest(),'nativeSwiftUITypecheck':False,'scope':'exact production Notes modifier; app service shells only; excludes full AppsTab and iPhone runtime'}
with tempfile.TemporaryDirectory(prefix='notes-presentation55-') as td:
    t=pathlib.Path(td);compiler=os.environ.get('SWIFTC','swiftc');sdkflags=[]
    if platform.system()=='Darwin':
        compiler=subprocess.check_output(['xcrun','--sdk','macosx','--find','swiftc'],text=True).strip()
        sdk=subprocess.check_output(['xcrun','--sdk','macosx','--show-sdk-path'],text=True).strip()
        sdkflags=['-sdk',sdk,'-target','x86_64-apple-macosx13.0']
    # Compile and run actual binding/action bodies without pretending SwiftUI exists on Linux.
    body_start=modifier.index('    func body(content: Content) -> some View {');body_end=modifier.index('    private func performRepair()',body_start)
    portable=modifier[:body_start]+modifier[body_end:]
    portable=portable.replace('    private var ','    var ').replace('    private func performRepair','    func performRepair')
    binding='''protocol ViewModifier {}
@propertyWrapper struct Binding<Value> {
    var get: () -> Value; var set: (Value) -> Void
    init(get: @escaping () -> Value, set: @escaping (Value) -> Void) { self.get = get; self.set = set }
    var wrappedValue: Value { get { get() } nonmutating set { set(newValue) } }
}
'''
    tests='''
@main struct Checks {
    @MainActor static func main() {
        var plan: MirsaGuestNotesRepair.Plan? = .init(restoring: false, files: ["one"])
        var message: String? = "notice"
        let store = AppsStore()
        let view = MirsaNotesRepairAlerts55(plan: Binding(get: { plan }, set: { plan = $0 }), message: Binding(get: { message }, set: { message = $0 }), store: store)
        precondition(view.planPresented.wrappedValue && view.messagePresented.wrappedValue)
        view.planPresented.wrappedValue = true; precondition(plan != nil)
        store.busy = "busy"; view.performRepair(); precondition(plan != nil && MirsaGuestNotesRepair.calls == 0)
        store.busy = nil; view.performRepair(); precondition(plan == nil && MirsaGuestNotesRepair.calls == 1 && message == "Files quarantined (1).")
        plan = .init(restoring: true, files: ["one", "two"])
        view.performRepair(); precondition(plan == nil && MirsaGuestNotesRepair.calls == 2 && message == "Files restored (2).")
        view.messagePresented.wrappedValue = false; precondition(message == nil)
        plan = .init(restoring: false, files: [])
        view.planPresented.wrappedValue = false; precondition(plan == nil)
        print("PASS typed bindings, dismissal, busy guard, explicit quarantine/restore actions")
    }
}
'''
    f=t/'Bindings.swift';f.write_text(shell+binding+portable+tests)
    subprocess.run([compiler,*sdkflags,'-swift-version','5','-parse-as-library',str(f),'-o',str(t/'bindings')],check=True,timeout=90)
    subprocess.run([str(t/'bindings')],check=True,timeout=15);report['portableCompiledActions']=True
    if platform.system()=='Darwin':
        compiler=subprocess.check_output(['xcrun','--sdk','macosx','--find','swiftc'],text=True).strip();sdk=subprocess.check_output(['xcrun','--sdk','macosx','--show-sdk-path'],text=True).strip()
        f=t/'Presentation.swift';f.write_text('import SwiftUI\n'+shell+modifier)
        cmd=[compiler,'-sdk',sdk,'-target','x86_64-apple-macosx13.0','-swift-version','5','-typecheck',str(f)]
        subprocess.run(cmd,check=True,timeout=90);report['nativeSwiftUITypecheck']=True;report['sdk']=sdk
if a.report:a.report.parent.mkdir(parents=True,exist_ok=True);a.report.write_text(json.dumps(report,indent=2)+'\n')
print(json.dumps(report))
