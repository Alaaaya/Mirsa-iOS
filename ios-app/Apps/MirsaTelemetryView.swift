import SwiftUI
import UniformTypeIdentifiers

/// Per-app launches + crash viewer. Own file; the parent adds one line in ProjectView:
///   MirsaTelemetryView(bundleID: project.bundleID)
struct MirsaTelemetryView: View {
    let bundleID: String
    var injectedImages: Set<String> = []
    var store: MirsaTelemetryStore = .shared
    @State private var launches: [MirsaLaunchRecord] = []
    @State private var crashes: [MirsaCrashReport] = []
    @State private var importing = false
    @State private var error: String?
    @State private var shareRaw = false
    @State private var pulling = false
    @State private var pullSummary: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(tr("Launches & crashes", "التشغيل والانهيارات")).font(.headline)
                Spacer()
                Button { importing = true } label: { Image(systemName: "square.and.arrow.down").frame(width: 40, height: 40) }
                    .appsGlass(cornerRadius: 12, interactive: true)
                    .accessibilityLabel(tr("Import crash log", "استيراد سجل انهيار"))
            }
            Button { Task { await pullPairedReports() } } label: {
                HStack {
                    if pulling { ProgressView() } else { Image(systemName: "iphone.and.arrow.forward") }
                    Text(tr("Read this app’s device reports", "قراءة تقارير هذا التطبيق من الجهاز"))
                }.frame(maxWidth: .infinity).padding(12)
            }.appsGlass(cornerRadius: 14, interactive: true).disabled(pulling)
            if let summary = pullSummary { Text(summary).font(.caption).foregroundStyle(.secondary) }
            Text(tr("Only launch attempts Mirsa itself made are listed (not proof the app started or crashed). Launches from the home screen are unknown.",
                    "فقط محاولات التشغيل اللي سوّاها Mirsa (مش دليل إنو التطبيق اشتغل أو انهار). التشغيل من الشاشة الرئيسية غير معروف."))
                .font(.footnote).foregroundStyle(.secondary)
            if let e = error { Text(e).font(.footnote).foregroundStyle(.red) }
            if launches.isEmpty && crashes.isEmpty {
                Text(tr("No reports yet. Read them over pairing, or import an .ips file.", "لا توجد تقارير بعد. اقرأها عبر الاقتران أو استورد ملف ips.")).foregroundStyle(.secondary)
            }
            ForEach(launches.prefix(5)) { l in
                HStack {
                    Image(systemName: "play.circle")
                    Text(l.date, style: .relative); Spacer()
                    Text(tr("launch attempt", "محاولة تشغيل")).font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(crashes) { c in
                NavigationLink { MirsaCrashDetailView(report: c, injectedImages: injectedImages) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.readableReason).font(.subheadline).lineLimit(2)
                        if c.bundleID == nil { Text(tr("Linked manually by you, not verified", "ربط يدوي منك، غير متحقق")).font(.caption2).foregroundStyle(.orange) }
                        Text(c.date.map { $0.formatted() } ?? tr("unknown time", "وقت غير معروف")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(16).appsGlass(cornerRadius: 20)
        .onAppear(perform: reload)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .data, .plainText], allowsMultipleSelection: false) { res in
            guard case .success(let urls) = res, let u = urls.first else { return }
            let ok = u.startAccessingSecurityScopedResource(); defer { if ok { u.stopAccessingSecurityScopedResource() } }
            do {
                let d = try Data(contentsOf: u, options: .mappedIfSafe)
                let r = try store.importCrash(d)
                if r.bundleID == nil { store.associate(crashID: r.id, bundleID: bundleID) }   // owner imported it from this app's page
                error = nil
            } catch { self.error = tr("Could not read this crash log", "تعذر قراءة سجل الانهيار") }
            reload()
        }
    }
    @MainActor
    private func pullPairedReports() async {
        guard !pulling else { return }
        pulling = true; error = nil; pullSummary = nil
        defer { pulling = false; reload() }
        do {
            let batch = try await Task.detached { () throws -> (reports: [Data], skipped: Int, unsupported: Int) in
                guard let names = try SideloadService.devTool("crashes") as? [String] else {
                    throw SideloadError.message("تعذر قراءة قائمة تقارير الجهاز.")
                }
                // Explicit foreground batch, bounded in report count and per-file bytes in Rust.
                let candidates = names.filter(MirsaCrashAttribution.validReportName).sorted(by: >)
                guard candidates.count <= 100 else {
                    throw SideloadError.message("يوجد أكثر من ١٠٠ تقرير. افتح أدوات الجهاز لتقليل العدد ثم أعد المحاولة.")
                }
                var matched: [Data] = []
                var skipped = 0, unsupported = 0
                for name in candidates {
                    let output = FileManager.default.temporaryDirectory.appendingPathComponent("crash-" + UUID().uuidString + ".ips")
                    defer { try? FileManager.default.removeItem(at: output) }
                    do {
                        _ = try SideloadService.devTool("crash_pull", arg: name, outPath: output.path)
                        let data = try Data(contentsOf: output, options: .mappedIfSafe)
                        guard let report = try? MirsaCrashParser.parse(data) else { unsupported += 1; continue }
                        guard report.bundleID == bundleID else { continue }
                        matched.append(data)
                    } catch { skipped += 1 }
                }
                return (matched, skipped, unsupported)
            }.value
            for data in batch.reports { _ = try store.importCrash(data, provenance: .pairedDevice) }
            pullSummary = tr("Reports read for this app", "التقارير المقروءة لهذا التطبيق") + " (\(batch.reports.count))"
            if batch.skipped > 0 {
                pullSummary = (pullSummary ?? "") + " · " + tr("Unreadable reports skipped", "تقارير تعذّرت قراءتها") + " (\(batch.skipped))"
            }
            if batch.unsupported > 0 {
                pullSummary = (pullSummary ?? "") + " · " + tr("Unsupported report formats", "تقارير بصيغة غير مدعومة") + " (\(batch.unsupported))"
            }
        } catch { self.error = error.localizedDescription }
    }
    private func reload() { launches = store.launches(for: bundleID); crashes = store.crashes(for: bundleID) }
}

struct MirsaCrashDetailView: View {
    let report: MirsaCrashReport
    var injectedImages: Set<String> = []
    @State private var showRaw = false
    var body: some View {
        let shown = MirsaRedactor.shareText(report, redacted: !showRaw)
        let text = MirsaRedactor.shareText(report, redacted: true)   // copy/share are ALWAYS redacted
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(report.readableReason).font(.headline)
                let matches = MirsaCrashAttribution.matchingFrames(in: report, injectedImages: injectedImages)
                if !matches.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(tr("Selected add-ons in the crashing thread", "الإضافات المختارة ضمن الخيط المنهار"), systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.semibold))
                        ForEach(Array(matches.enumerated()), id: \.offset) { _, frame in
                            let line = "#\(frame.index)  \(frame.image ?? "")  \(frame.symbol ?? "")"
                            Text(showRaw ? line : MirsaRedactor.redact(line))
                                .font(.system(.caption, design: .monospaced))
                        }
                        Text(tr("Image names match the selected add-ons. This does not prove which build was injected or the cause of the crash.", "أسماء المكتبات تطابق الإضافات المختارة. هذا لا يثبت نسخة الإضافة المحقونة أو سبب الانهيار."))
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(14).appsGlass(cornerRadius: 16).foregroundStyle(.orange)
                }
                if report.frames.allSatisfy({ !$0.symbolicated }) {
                    Text(tr("Frames are not symbolicated.", "الإطارات غير مفككة الرموز.")).font(.footnote).foregroundStyle(.secondary)
                }
                Text(shown).font(.system(.caption, design: .monospaced))
                Toggle(tr("Show unredacted on screen only", "إظهار بدون إخفاء على الشاشة فقط"), isOn: $showRaw)
                if showRaw { Text(tr("Copy and Share still use the redacted text.", "النسخ والمشاركة يبقوا مخفيين.")).font(.footnote).foregroundStyle(.orange) }
                HStack(spacing: 12) {
                    Button { UIPasteboard.general.string = text } label: { Label(tr("Copy", "نسخ"), systemImage: "doc.on.doc") }
                    ShareLink(item: text) { Label(tr("Share", "مشاركة"), systemImage: "square.and.arrow.up") }
                }
            }.padding(16)
        }
        .mirsaScreen()
        .navigationBarTitleDisplayMode(.inline)
    }
}
