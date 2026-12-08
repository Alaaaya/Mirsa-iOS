import SwiftUI
import UniformTypeIdentifiers
import UIKit

/// The host supplies native schema validation/merge and its writer lease, never raw vault roots.
/// validateStaged may merge index records in the staged copy to preserve unrelated list entries.
struct PortableBackup43Configuration {
    let available: Set<PortableBackup43.Section>
    let beginExclusiveAccess: @MainActor () async throws -> Void
    let endExclusiveAccess: @MainActor () -> Void
    let exportRoots: @MainActor (Set<PortableBackup43.Section>) async throws -> [PortableBackup43.Section: URL]
    let restoreRoots: @MainActor (Set<PortableBackup43.Section>) async throws -> [PortableBackup43.Section: URL]
    let makeValidator: @MainActor () -> (PortableBackup43.Section, URL, Set<String>) throws -> Void
    let inspectRestore: @MainActor (URL, Set<PortableBackup43.Section>) async throws -> String
    let didRestore: @MainActor () throws -> Void
}

extension PortableBackup43.Section {
    var title43: String {
        switch self {
        case .settings: return tr("Selected settings", "الإعدادات المختارة")
        case .workspaces: return tr("Project workspaces", "مجلدات المشاريع")
        case .lists: return tr("Project lists", "قوائم المشاريع")
        case .staged: return tr("Staged additions", "الإضافات المحفوظة")
        case .files: return tr("General files", "الملفات العامة")
        }
    }
}

struct PortableBackup43Sheet: View {
    let configuration: PortableBackup43Configuration
    @State private var selected = Set<PortableBackup43.Section>()
    @State private var busy = false
    @State private var message: String?
    @State private var picker: PortableBackup43Picker.Request?
    @State private var incoming: URL?
    @State private var confirming = false
    @State private var restoreDescription = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label(tr("Your projects, kept private", "مشاريعك، بنسخة خاصة"), systemImage: "externaldrive.badge.checkmark")
                        .font(.headline)
                    Text(tr("Certificates, passwords, device pairing and private keys are not included. Only choose ordinary non-secret files for the general files section.", "الشهادات وكلمات السر واقتران الجهاز والمفاتيح الخاصة ما بتنحفظ. اختار بس ملفات عادية خالية من الأسرار بقسم الملفات العامة."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section(tr("Include", "المحتويات")) {
                    ForEach(PortableBackup43.Section.allCases.filter { configuration.available.contains($0) && $0 != .lists }, id: \.self) { section in
                        Toggle(section.title43, isOn: Binding(get: { selected.contains(section) }, set: { enabled in
                            if enabled { selected.insert(section); if section == .workspaces { selected.insert(.lists) } }
                            else { selected.remove(section); if section == .workspaces { selected.remove(.lists) } }
                        }))
                    }
                }
                Section {
                    Button { Task { await exportBackup() } } label: { Label(tr("Save a portable backup", "حفظ نسخة قابلة للنقل"), systemImage: "square.and.arrow.up") }
                    Button { picker = .init(exporting: nil) } label: { Label(tr("Browse backups in Files", "تصفّح النسخ بالملفات"), systemImage: "folder") }
                } footer: {
                    Text(tr("Choose a location in Files. iCloud Drive is available only if the system offers it for this signed app and account. A local copy works without iCloud.", "اختار مكان بتطبيق الملفات. iCloud Drive بيتوفر بس إذا النظام بيسمح فيه لهالنسخة الموقعة وحسابك. النسخة المحلية ما بدها iCloud."))
                }.disabled(busy || selected.isEmpty)
                if busy { ProgressView(tr("Working…", "عم يشتغل…")) }
                if let message { Text(message).font(.footnote).textSelection(.enabled) }
            }
            .navigationTitle(tr("Portable backup", "النسخ القابلة للنقل"))
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button(tr("Done", "تم")) { dismiss() }.disabled(busy) } }
            .interactiveDismissDisabled(busy)
            .onAppear { if selected.isEmpty { selected = configuration.available.intersection([.settings]) } }
            .onDisappear { if !busy { clearIncoming() } }
            .sheet(item: $picker) { request in
                PortableBackup43Picker(request: request) { result in
                    picker = nil
                    if let output = request.exporting { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()); return }
                    if case let .success(urls) = result, let url = urls.first {
                        busy = true
                        Task {
                            defer { busy = false }
                            do {
                                let snapshot = try await Task.detached { try PortableBackup43AppleFiles.snapshot(url) }.value
                                do {
                                    restoreDescription = try await configuration.inspectRestore(snapshot, selected)
                                    incoming = snapshot; confirming = true
                                } catch {
                                    try? FileManager.default.removeItem(at: snapshot.deletingLastPathComponent())
                                    throw error
                                }
                            } catch { message = error.localizedDescription }
                        }
                    } else if case let .failure(error) = result { message = error.localizedDescription }
                }
            }
            .confirmationDialog(tr("Restore the selected sections? Matching files will be replaced. Unrelated files stay as they are.", "ترجّع الأقسام المختارة؟ الملفات المطابقة بتنبدّل، وباقي الملفات بتضل متل ما هي."), isPresented: $confirming, titleVisibility: .visible) {
                Button(tr("Restore", "استعادة"), role: .destructive) { Task { await restoreBackup() } }
                Button(tr("Cancel", "إلغاء"), role: .cancel) { clearIncoming() }
            } message: { Text(restoreDescription) }
        }
    }
    private func clearIncoming() {
        if let incoming { try? FileManager.default.removeItem(at: incoming.deletingLastPathComponent()) }
        incoming = nil
    }
    @MainActor private func exportBackup() async {
        guard !busy, !selected.isEmpty else { return }
        busy = true; message = nil
        defer { busy = false }
        do {
            try await configuration.beginExclusiveAccess()
            defer { configuration.endExclusiveAccess() }
            let roots = try await configuration.exportRoots(selected)
            try validateRoots(roots)
            let folder = PortableBackup43AppleFiles.systemURL(FileManager.default.temporaryDirectory).appendingPathComponent("portable43-export-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.protectionKey: FileProtectionType.complete])
            let output = folder.appendingPathComponent("Mirsa-\(UUID().uuidString.prefix(8)).mirsabackup")
            do {
                try await Task.detached { try PortableBackup43.export(roots: roots, to: output, digest: PortableBackup43AppleFiles.hash) }.value
                picker = .init(exporting: output)
            } catch { try? FileManager.default.removeItem(at: folder); throw error }
        } catch { message = error.localizedDescription }
    }
    @MainActor private func restoreBackup() async {
        guard let input = incoming, !busy, !selected.isEmpty else { return }
        busy = true; message = nil
        defer { busy = false; clearIncoming() }
        do {
            try await configuration.beginExclusiveAccess()
            defer { configuration.endExclusiveAccess() }
            let roots = try await configuration.restoreRoots(selected), validate = configuration.makeValidator()
            try validateRoots(roots)
            try await Task.detached {
                try PortableBackup43.restore(from: input, roots: roots, digest: PortableBackup43AppleFiles.hash, validateStagedEntries: validate)
            }.value
            try configuration.didRestore()
            message = tr("Backup restored. Review additions before signing or installing.", "رجعت النسخة. راجع الإضافات قبل التوقيع أو التثبيت.")
        } catch { message = error.localizedDescription }
    }
    private func validateRoots(_ roots: [PortableBackup43.Section: URL]) throws {
        guard !roots.isEmpty, Set(roots.keys).isSubset(of: selected) else { throw PortableBackup43.Failure.invalid }
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
        let forbidden = Set([home, home + "/Documents", home + "/Library", home + "/Library/Application Support", home + "/tmp"])
        for root in roots.values {
            guard root.path.hasPrefix(home + "/"), !forbidden.contains(root.path), PortableBackup43.permitted(root.lastPathComponent) else { throw PortableBackup43.Failure.forbidden }
            try PortableBackup43.checkedRoot(root)
        }
    }
}

struct PortableBackup43Picker: UIViewControllerRepresentable {
    struct Request: Identifiable { let id = UUID(); let exporting: URL? }
    let request: Request
    let completion: (Result<[URL], Error>) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(completion) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker: UIDocumentPickerViewController
        if let url = request.exporting { picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true) }
        else { picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true) }
        picker.allowsMultipleSelection = false; picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let completion: (Result<[URL], Error>) -> Void
        init(_ completion: @escaping (Result<[URL], Error>) -> Void) { self.completion = completion }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { completion(.success(urls)) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { completion(.success([])) }
    }
}
