import SwiftUI

@MainActor
private final class MirsaIGQuarantineModel55: ObservableObject {
    @Published var preview: MirsaIGQuarantine.Preview?
    @Published var tickets: [MirsaIGQuarantine.RestoreTicket] = []
    @Published var message: String?
    @Published var working = false
    private var backend: MirsaIGQuarantine?
    private let gate: MirsaIGQuarantineCoordinator55
    private let app: ManagedApp

    init(app: ManagedApp, store: AppsStore) {
        self.app = app
        gate = MirsaIGQuarantineCoordinator55(
            begin: { store.beginIGQuarantineLease55() },
            end: { store.endIGQuarantineLease55($0) })
    }

    private func start() -> Bool {
        guard gate.start(guestID: app.id, isContainer: app.location == .container) else {
            message = tr("Finish the current app operation before continuing.", "خلّص عملية التطبيق الحالية قبل المتابعة.")
            return false
        }
        working = true; message = nil
        return true
    }

    func review() {
        guard start() else { return }
        preview = nil; tickets = []; backend = nil
        // Read the actual host-owned default on the main actor, never a UI path.
        let name = UserDefaults.standard.string(forKey: "mirsa.notesProbe.lastHostReport")
        Task {
            do {
                let result = try await Task.detached(priority: .utility) {
                    try MirsaIGQuarantineInput55.preview(reportName: name)
                }.value
                if !gate.closed { backend = result.0; preview = result.1 }
                gate.finish(retainForConfirmation: !result.1.selections.isEmpty)
            } catch {
                message = String(describing: error)
                gate.finish(retainForConfirmation: false)
            }
            working = false
        }
    }

    func listRestore() {
        guard start() else { return }
        preview = nil; tickets = []; backend = nil
        Task {
            do {
                let result = try await Task.detached(priority: .utility) { try MirsaIGQuarantineInput55.recovery() }.value
                if !gate.closed {
                    backend = result.0; tickets = result.1.tickets
                    message = result.1.rejected.isEmpty
                        ? (tickets.isEmpty ? tr("No restorable quarantines found.", "ما في ملفات معزولة قابلة للاسترجاع.") : nil)
                        : result.1.rejected.joined(separator: "\n")
                }
            } catch { message = String(describing: error) }
            gate.finish(retainForConfirmation: false); working = false
        }
    }

    func confirm() {
        guard let preview, !preview.selections.isEmpty, let backend, start() else { return }
        self.preview = nil
        Task {
            do {
                let result = try await Task.detached(priority: .utility) { try backend.perform(preview) }.value
                tickets = [result.ticket]
                message = tr("Moved folders", "المجلدات المعزولة") + " \(result.moved.count).\n" +
                    result.failures.joined(separator: "\n")
            } catch { message = String(describing: error) }
            gate.finish(retainForConfirmation: false); working = false
        }
    }

    func restore(_ ticket: MirsaIGQuarantine.RestoreTicket) {
        guard let backend, start() else { return }
        Task {
            do {
                let failures = try await Task.detached(priority: .utility) { try backend.restore(ticket) }.value
                message = failures.isEmpty
                    ? tr("Restore completed. Existing files were not overwritten.", "تم الاسترجاع بدون استبدال أي ملفات موجودة.")
                    : tr("Restore incomplete. Conflicting files were preserved.", "الاسترجاع جزئي. الملفات المتعارضة بقيت محفوظة.") + "\n" + failures.joined(separator: "\n")
                if failures.isEmpty { tickets.removeAll { $0 === ticket } }
            } catch { message = String(describing: error) }
            gate.finish(retainForConfirmation: false); working = false
        }
    }

    func cancelPreview() { guard !working else { return }; preview = nil; gate.cancelPreview() }
    func close() { gate.close() }
}

struct MirsaIGQuarantineSheet55: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: MirsaIGQuarantineModel55
    @State private var confirmMove = false
    @State private var restoreTicket: MirsaIGQuarantine.RestoreTicket?

    init(app: ManagedApp, store: AppsStore) {
        _model = StateObject(wrappedValue: MirsaIGQuarantineModel55(app: app, store: store))
    }

    private var confirmationSummary: String {
        guard let preview = model.preview else { return "" }
        let count = preview.selections.reduce(0) { $0 + $1.entries.count }
        let bytes = preview.selections.reduce(Int64(0)) { $0 + $1.bytes }
        return "\(count) " + tr("entries", "عنصر") + " · " +
            ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) + "\n" +
            preview.selections.map { $0.relativePath }.joined(separator: "\n") + "\n\n" +
            tr("Authentication data is not selected. Files remain available for manual restore. No automatic deletion.",
               "بيانات الدخول مو محددة. الملفات بتبقى للاسترجاع اليدوي بدون حذف تلقائي.")
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(tr("Instagram Notes quarantine", "عزل Notes لإنستغرام"), systemImage: "archivebox")
                    Text(tr("The probe finds metadata only. The actual Notes read path is unavailable. This is not a proven repair or proof of the crash cause.",
                            "التشخيص بيجمع بيانات وصفية فقط. مسار قراءة Notes الفعلي غير معروف. هذا مو إصلاح مثبت ولا دليل على سبب الانهيار."))
                        .font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
                    Text(tr("Whole Caches is blocked because authentication-sensitive contents cannot safely be excluded. Login data, preferences and guest Keychain items are not selected.",
                            "عزل Caches كامل محظور لأن استثناء بيانات تسجيل الدخول مو مضمون. بيانات الدخول والتفضيلات وعناصر Keychain الخاصة بالتطبيق مو ضمن الاختيار."))
                        .font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
                    Button(tr("Review available Notes", "مراجعة ملفات Notes المتاحة")) { model.review() }
                    Button(tr("Find saved quarantines", "عرض الملفات المعزولة المحفوظة")) { model.listRestore() }
                }.disabled(model.working)
                if let preview = model.preview {
                    Section(tr("Exact preview", "المعاينة الدقيقة")) {
                        ForEach(preview.selections, id: \.relativePath) { item in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.relativePath).font(.caption.monospaced()).textSelection(.enabled)
                                Text("\(item.entries.count) " + tr("entries", "عنصر") + " · " +
                                    ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))
                                    .font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                            }
                        }
                        ForEach(preview.blockedReasons, id: \.self) { Text($0).font(.footnote).foregroundStyle(MirsaPalette.textSecondary) }
                        if preview.selections.isEmpty {
                            Text(tr("No eligible Notes folders. Nothing can be quarantined.", "ما في مجلدات Notes مؤهلة. ما رح يتم عزل شيء."))
                        } else {
                            Button(tr("Confirm listed quarantine", "تأكيد عزل الملفات المعروضة")) { confirmMove = true }
                            Button(tr("Cancel preview", "إلغاء المعاينة"), role: .cancel) { model.cancelPreview() }
                        }
                    }.disabled(model.working)
                }
                if !model.tickets.isEmpty {
                    Section(tr("Restore", "استرجاع")) {
                        ForEach(model.tickets, id: \.quarantineName) { ticket in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(ticket.quarantineName).font(.caption.monospaced())
                                ForEach(ticket.originalPaths, id: \.self) { Text($0).font(.caption).textSelection(.enabled) }
                                Button(tr("Restore these folders", "استرجاع هالمجلدات")) { restoreTicket = ticket }
                            }
                        }
                    }.disabled(model.working)
                }
                if model.working { ProgressView() }
                if let message = model.message { Section { Text(message).font(.footnote).textSelection(.enabled) } }
            }
            .scrollContentBackground(.hidden)
            .background { AuroraBackground(paused: true) }
            .navigationTitle(tr("Notes quarantine", "عزل Notes"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("Done", "تم")) { model.close(); dismiss() }.disabled(model.working)
                }
            }
            .confirmationDialog(tr("Move only the exact Notes paths shown above?", "عزل مسارات Notes المعروضة فقط؟"), isPresented: $confirmMove, titleVisibility: .visible) {
                Button(tr("Quarantine listed Notes", "عزل Notes المعروضة")) { model.confirm() }
                Button(L.t("choice.cancel"), role: .cancel) {}
            } message: {
                Text(confirmationSummary)
            }
            .confirmationDialog(tr("Restore without overwriting existing files?", "استرجاع بدون استبدال الملفات الموجودة؟"),
                isPresented: Binding(get: { restoreTicket != nil }, set: { if !$0 { restoreTicket = nil } }), titleVisibility: .visible) {
                Button(tr("Restore", "استرجاع")) {
                    if let ticket = restoreTicket { model.restore(ticket) }
                    restoreTicket = nil
                }
                Button(L.t("choice.cancel"), role: .cancel) { restoreTicket = nil }
            }
        }
        .mirsaSheetBackground()
        .interactiveDismissDisabled(model.working)
        .onDisappear { model.close() }
    }
}
