import SwiftUI

/// Return true only after a native importer has durably saved the input, not when its sheet opens.
/// The host serializes this callback with other import routes; cancellation returns false.
struct PortableBackup43IncomingSheet: View {
    let importFile: @MainActor (URL) async throws -> Bool
    @State private var pending: [PortableBackup43Inbox.Pending] = []
    @State private var rejected: [PortableBackup43Inbox.Rejected] = []
    @State private var discardingBatch: String?
    @State private var busy = false
    @State private var message: String?
    @State private var discarding: PortableBackup43Inbox.Pending?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(tr("Shared files wait here until you import or discard them. They are never automatically signed, executed or installed.", "الملفات المشتركة بتضل هون لحتى تستوردها أو تحذفها. ما بتتوقّع أو بتشتغل أو بتتثبّت لحالها."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(rejected) { batch in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(tr("A shared batch is damaged. Other files are still available.", "دفعة مشتركة تالفة. باقي الملفات بعدها متاحة."))
                        Text(batch.reason).font(.caption).foregroundStyle(.secondary)
                        Button(tr("Discard damaged batch", "حذف الدفعة التالفة"), role: .destructive) { discardingBatch = batch.id }
                    }
                }.disabled(busy)
                if pending.isEmpty && rejected.isEmpty && !busy { Text(tr("No shared files waiting", "ما في ملفات مشتركة ناطرة")) }
                ForEach(pending) { item in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(item.item.filename).lineLimit(2)
                        Text(ByteCountFormatter.string(fromByteCount: Int64(item.item.bytes), countStyle: .file)).font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button(tr("Import", "استيراد")) { Task { await consume([item]) } }.buttonStyle(.bordered)
                            Spacer()
                            Button(tr("Discard", "حذف"), role: .destructive) { discarding = item }.buttonStyle(.borderless)
                        }
                    }.padding(.vertical, 4)
                }.disabled(busy)
                if !pending.isEmpty { Button(tr("Import all in order", "استيراد الكل بالترتيب")) { Task { await consume(pending) } }.disabled(busy) }
                if busy { ProgressView() }
                if let message { Text(message).font(.footnote).textSelection(.enabled) }
            }
            .navigationTitle(tr("Shared files", "الملفات المشتركة"))
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button(tr("Done", "تم")) { dismiss() }.disabled(busy) } }
            .interactiveDismissDisabled(busy)
            .task { await reload() }
            .alert(tr("Discard this damaged shared batch?", "تحذف هالدفعة المشتركة التالفة؟"), isPresented: Binding(get: { discardingBatch != nil }, set: { if !$0 { discardingBatch = nil } })) {
                Button(tr("Discard", "حذف"), role: .destructive) {
                    guard let name = discardingBatch else { return }
                    Task {
                        busy = true; defer { busy = false; discardingBatch = nil }
                        do {
                            if let group = PortableBackup43AppleFiles.group() {
                                try await Task.detached { try PortableBackup43Inbox.discardBatch(name, in: group) }.value
                                await reload()
                            }
                        } catch { message = error.localizedDescription }
                    }
                }
                Button(tr("Cancel", "إلغاء"), role: .cancel) { discardingBatch = nil }
            }
            .confirmationDialog(tr("Discard this shared input? Imported projects are not removed.", "حذف هالملف المشترك؟ المشاريع المستوردة ما بتنحذف."), isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }), titleVisibility: .visible) {
                if let item = discarding { Button(tr("Discard", "حذف"), role: .destructive) { Task { await discard(item) } } }
                Button(tr("Cancel", "إلغاء"), role: .cancel) { discarding = nil }
            }
        }
    }
    @MainActor private func reload() async {
        guard let group = PortableBackup43AppleFiles.group() else {
            message = tr("Shared storage is unavailable for this signed build. Use the existing Open in Mirsa route.", "التخزين المشترك مو متاح بهالتوقيع. استخدم فتح في مرسى."); return
        }
        do {
            let scan = try await Task.detached { try PortableBackup43Inbox.scan(in: group, digest: PortableBackup43AppleFiles.fileHash) }.value
            pending = scan.pending; rejected = scan.rejected
        }
        catch { message = error.localizedDescription }
    }
    @MainActor private func consume(_ items: [PortableBackup43Inbox.Pending]) async {
        guard !busy, let group = PortableBackup43AppleFiles.group() else { return }
        busy = true; message = nil
        defer { busy = false }
        do {
            for item in items {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("share43-host-" + UUID().uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.protectionKey: FileProtectionType.complete])
                defer { try? FileManager.default.removeItem(at: folder) }
                let local = folder.appendingPathComponent(item.item.filename)
                try await Task.detached {
                    let bytes = try PortableBackup43Inbox.copy(item.url, to: local, maxBytes: PortableBackup43Inbox.maxFile)
                    guard bytes == item.item.bytes, try PortableBackup43AppleFiles.fileHash(local) == item.item.sha256 else { throw PortableBackup43.Failure.integrity }
                }.value
                guard try await importFile(local) else { break }
                try await Task.detached { try PortableBackup43Inbox.acknowledge(batchID: item.batchID, itemID: item.item.id, in: group) }.value
                pending.removeAll { $0.id == item.id }
            }
        } catch { message = error.localizedDescription }
        await reload()
    }
    @MainActor private func discard(_ item: PortableBackup43Inbox.Pending) async {
        guard !busy, let group = PortableBackup43AppleFiles.group() else { return }
        busy = true; defer { busy = false; discarding = nil }
        do { try await Task.detached { try PortableBackup43Inbox.acknowledge(batchID: item.batchID, itemID: item.item.id, in: group) }.value }
        catch { message = error.localizedDescription }
        await reload()
    }
}
