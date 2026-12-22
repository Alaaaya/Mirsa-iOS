import SwiftUI
import UniformTypeIdentifiers

struct MirsaContainerTweaksSheet: View {
    @ObservedObject var store: AppsStore
    let app: ManagedApp
    @Environment(\.dismiss) private var dismiss
    @AppStorage("mirsa.containerTweaks.safeMode") private var safeMode = false
    @State private var global = false
    @State private var items: [MirsaContainerTweaks.Item] = []
    @State private var importing = false
    @State private var deleting: MirsaContainerTweaks.Item?
    @State private var error: String?
    @State private var failures = 0

    private var root: URL { AppsStore.tweaksFolder(for: app.id, global: global) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker(personalText("Scope", "النطاق"), selection: $global) {
                        Text(app.name).tag(false)
                        Text(personalText("All containers", "كل الحاويات")).tag(true)
                    }
                    .pickerStyle(.segmented)
                    .disabled(store.busy != nil)
                }
                Section {
                    Button { importing = true } label: {
                        Label(personalText("Add a tweak", "إضافة تويك"), systemImage: "plus")
                    }
                    .disabled(store.busy != nil)
                    ForEach(items) { item in
                        Toggle(item.name, isOn: Binding(
                            get: { item.enabled },
                            set: { enabled in
                                do {
                                    try store.toggleContainerTweak(item, enabled: enabled, app: app, global: global)
                                    reload()
                                } catch { self.error = error.localizedDescription }
                            }))
                        .disabled(store.busy != nil || item.issue != nil)
                        .swipeActions(allowsFullSwipe: false) {
                            Button(role: .destructive) { deleting = item } label: {
                                Label(personalText("Remove", "إزالة"), systemImage: "trash")
                            }
                            .disabled(store.busy != nil)
                        }
                    }
                    if items.isEmpty {
                        Text(personalText("No tweaks here yet.", "ما في تويكس هون بعد."))
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    Text(personalText(
                        "New tweaks start disabled. Enable only code you trust, then close and relaunch the container. No reinstall is needed. Global tweaks run in every container and can access its data.",
                        "التويك الجديد بيكون معطّل. فعّل بس كود بتوثق فيه، وسكّر الحاوية وافتحها من جديد بدون إعادة تثبيت. التويكس العامة بتشتغل بكل الحاويات وبتقدر توصل لبياناتها."))
                }
                Section {
                    Toggle(personalText("Skip all tweaks", "تخطي كل التويكس"), isOn: $safeMode)
                    if failures > 0 {
                        Label(personalText(
                            "\(failures) tweak(s) failed on the last launch.",
                            "فشل تحميل \(failures) تويك بآخر تشغيل."),
                              systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                } footer: {
                    Text(personalText(
                        "Recovery mode skips both folders. If a tweak crashes a container, reopen Mirsa, turn this on, then launch again.",
                        "وضع الاستعادة بيتخطى المجلدين. إذا تويك سبّب انهيار، افتح مرسى وفعّل هالخيار وجرب التشغيل."))
                }
                Section(personalText("Compatibility", "التوافق")) {
                    Text(personalText(
                        "Imports use your existing signing account. Only standalone arm64 dylibs with supported dependencies can be prepared. The built-in runtime supports Objective-C hooks and symbol rebinding, not arbitrary inline patches. Guest constructors run before these tweaks. JIT and iOS security limits still apply. Reimport tweaks after a signing-certificate change.",
                        "الاستيراد بيستخدم حساب التوقيع الحالي. المدعوم ملفات arm64 dylib المستقلة ذات الاعتماديات المتوافقة. محرك الربط المدمج بيدعم هوكات Objective-C وإعادة ربط الرموز، مو كل تعديلات تعليمات المعالج. مهيئات التطبيق بتشتغل قبل التويكس. حدود JIT وحماية iOS بتضل سارية. إذا تغيّرت شهادة التوقيع، استورد التويكس من جديد."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(root.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            .navigationTitle(personalText("Container tweaks", "تويكس الحاوية"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(personalText("Done", "تم")) { dismiss() }
                }
            }
            .task { reload() }
            .onChange(of: global) { _, _ in reload() }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    guard let source = urls.first else { return }
                    Task {
                        do {
                            try await store.importContainerTweak(source, app: app, global: global)
                            reload()
                        } catch { self.error = error.localizedDescription }
                    }
                case .failure(let e): error = e.localizedDescription
                }
            }
            .confirmationDialog(personalText("Remove this tweak?", "إزالة هالتويك؟"), isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                    Button(personalText("Remove", "إزالة"), role: .destructive) {
                        guard let item = deleting else { return }
                        deleting = nil
                        do {
                            try store.removeContainerTweak(item, app: app, global: global)
                            reload()
                        } catch { self.error = error.localizedDescription }
                    }
                }
            .alert(personalText("Tweak import", "استيراد التويك"), isPresented: Binding(
                get: { error != nil }, set: { if !$0 { error = nil } })) {
                    Button(personalText("OK", "حسناً"), role: .cancel) { error = nil }
                } message: { Text(error ?? "") }
        }
    }

    private func reload() {
        failures = 0
        do { items = try MirsaContainerTweaks.items(at: root) }
        catch {
            items = []
            self.error = error.localizedDescription
            return
        }
        // A guest-written diagnostic must never hide the management/recovery controls.
        do {
            let report = root.appendingPathComponent(".last-load.json")
            try MirsaContainerTweaks.validate(report)
            guard FileManager.default.fileExists(atPath: report.path) else { return }
            let a = try FileManager.default.attributesOfItem(atPath: report.path)
            guard a[.type] as? FileAttributeType == .typeRegular,
                  let bytes = a[.size] as? NSNumber, bytes.int64Value <= 256 * 1024 else { return }
            let data = try Data(contentsOf: report)
            guard data.count <= 256 * 1024,
                  let entries = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
            failures = entries.filter { $0["error"] != nil }.count
        } catch { /* Diagnostics are optional; package management remains available. */ }
    }
}
