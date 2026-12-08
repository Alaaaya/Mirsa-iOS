import SwiftUI
import UniformTypeIdentifiers

/// Export selections are explicit and never infer that an entire app container is ordinary data.
struct PortableBackup43NativeView: View {
    @StateObject private var host = PortableBackup43NativeHost()
    @ObservedObject private var library = PersonalAppsLibrary.shared
    @ObservedObject private var additions = IPATweakLibrary.shared
    @State private var showingBackup = false
    @State private var choosingFiles = false
    @State private var selectingFiles = false
    @State private var message: String?
    var body: some View {
        List {
            Section {
                Label(tr("Portable copies in Files", "نسخ قابلة للنقل بالملفات"), systemImage: "externaldrive")
                    .font(.headline)
                Text(tr("Choose what to export below, then open backup controls. To restore, open the controls and browse a backup. Its incoming projects are confirmed separately.", "اختار شو بدك تصدّر تحت، وبعدين افتح أدوات النسخ. للاستعادة افتح الأدوات وتصفّح نسخة. مشاريع النسخة بتتأكد منها بشكل منفصل."))
                    .font(.footnote).foregroundStyle(.secondary)
                Text(tr("No certificates, private keys, accounts or pairing data. Files and additions stay inert until you choose to sign or install.", "بدون شهادات أو مفاتيح خاصة أو حسابات أو بيانات اقتران. الملفات والإضافات ما بتشتغل لحتى تختار توقيعها أو تثبيتها."))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section(tr("Projects to export", "المشاريع للتصدير")) {
                if let error = library.loadError { Text(error).foregroundStyle(.orange) }
                ForEach(library.apps) { app in
                    Toggle(isOn: Binding(get: { host.projectIDs.contains(app.id) }, set: { enabled in
                        if enabled { host.projectIDs.insert(app.id) } else { host.projectIDs.remove(app.id) }
                    })) {
                        VStack(alignment: .leading) {
                            Text(app.name)
                            Text(app.bundleID).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if library.apps.isEmpty { Text(tr("No local projects", "ما في مشاريع محلية")).foregroundStyle(.secondary) }
            }
            Section(tr("Additions to export", "الإضافات للتصدير")) {
                if let error = additions.loadError { Text(error).foregroundStyle(.orange) }
                ForEach(additions.items) { item in
                    Toggle(item.name, isOn: Binding(get: { host.additionIDs.contains(item.id) }, set: { enabled in
                        if enabled { host.additionIDs.insert(item.id) } else { host.additionIDs.remove(item.id) }
                    }))
                }
                if additions.items.isEmpty { Text(tr("No saved additions", "ما في إضافات محفوظة")).foregroundStyle(.secondary) }
            }
            Section {
                Button { choosingFiles = true } label: {
                    Label(tr("Choose ordinary files", "اختيار ملفات عادية"), systemImage: "doc.badge.plus")
                }.disabled(selectingFiles)
                ForEach(host.files, id: \.path) { file in Text(file.lastPathComponent).font(.footnote) }
                if selectingFiles { ProgressView() }
            } footer: {
                Text(tr("Only choose files you know contain no passwords, credentials or personal secrets. Restored general files go to Mirsa/PortableFiles43 in Files.", "اختار بس ملفات متأكد إنها ما فيها كلمات سر أو بيانات دخول أو أسرار شخصية. الملفات العامة المستعادة بتنحفظ ضمن Mirsa/PortableFiles43 بتطبيق الملفات."))
            }
            Section {
                Button { showingBackup = true } label: {
                    Label(tr("Open backup and restore", "فتح النسخ والاستعادة"), systemImage: "arrow.triangle.2.circlepath")
                }.disabled(selectingFiles || library.loadError != nil || additions.loadError != nil)
                if let message = message ?? host.notice { Text(message).font(.footnote).foregroundStyle(.orange).textSelection(.enabled) }
            }
        }
        .navigationTitle(tr("Portable backup", "النسخ القابلة للنقل"))
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                selectingFiles = true
                Task {
                    defer { selectingFiles = false }
                    do { try await host.selectFiles(urls) }
                    catch { message = error.localizedDescription }
                }
            case .failure(let error): message = error.localizedDescription
            }
        }
        .sheet(isPresented: $showingBackup) { PortableBackup43Sheet(configuration: host.configuration) }
        .onDisappear { if !showingBackup && !selectingFiles { host.cleanup() } }
    }
}

struct PortableBackup43RecoveryBlockedView: View {
    let reason: String
    var body: some View {
        ContentUnavailableView {
            Label(tr("Storage recovery needs attention", "استعادة الملفات بدها مراجعة"), systemImage: "externaldrive.badge.exclamationmark")
        } description: {
            Text(tr("Mirsa has not opened the project stores or enabled signing. Your transaction journal is preserved. Reopen after resolving the storage error.", "مرسى ما فتح مخازن المشاريع ولا فعّل التوقيع. سجل الاستعادة محفوظ. افتح التطبيق من جديد بعد حل مشكلة التخزين.") + "\n" + reason)
        }
    }
}
