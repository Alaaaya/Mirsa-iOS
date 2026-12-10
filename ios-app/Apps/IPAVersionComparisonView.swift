import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct IPAVersionComparisonView: View {
    let original: URL
    let addons: [URL]
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = false
    @State private var busy = false
    @State private var result: IPAVersionComparison.Result?
    @State private var failure: String?
    @State private var task: Task<Void, Never>?
    @State private var runID = UUID()

    private var rtl: Bool { AppLanguageStore.snapshot == .arabic || AppLanguageStore.snapshot == .sorani }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    introduction
                    if busy {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text(personalText("Reading both archives locally…", "عم افحص النسختين محلياً…"))
                        }.frame(maxWidth: .infinity, alignment: .leading).padding().appsGlass(cornerRadius: MirsaRadius.l)
                            .accessibilityIdentifier("ipa-compare-progress")
                    }
                    if let failure { Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(MirsaPalette.warning).textSelection(.enabled) }
                    if let result { comparison(result) }
                }.padding(MirsaSpacing.page)
            }
            .background { AuroraBackground().ignoresSafeArea() }
            .navigationTitle(personalText("Compare versions", "مقارنة النسخ"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(personalText("Close", "إغلاق")) { dismiss() } } }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data]) { selection in
                switch selection {
                case .success(let url): begin(url)
                case .failure(let error): failure = error.localizedDescription
                }
            }
        }
        .preferredColorScheme(.dark)
        .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
        .onDisappear { runID = UUID(); task?.cancel(); task = nil }
    }
    private var introduction: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "square.stack.3d.up.fill").font(.largeTitle).foregroundStyle(MirsaPalette.accentGradient).accessibilityHidden(true)
            Text(personalText("Know what changed before signing", "اعرف شو تغيّر قبل التوقيع")).font(MirsaFont.sheetTitle)
            Text(personalText("Compare this project's IPA with another file. Size, original executable entitlements, frameworks, extensions and your selected add-ons stay on this device. Nothing is installed or signed.", "قارن IPA هالمشروع مع ملف تاني. الحجم وصلاحيات الملف التنفيذي الأصلي والمكتبات والإضافات وتوافق إضافاتك المختارة، كله بينفحص على جهازك. ما بيتثبّت ولا بيتوقّع أي شي."))
                .font(.subheadline).foregroundStyle(.secondary)
            Text(original.lastPathComponent).font(.caption.monospaced()).lineLimit(2).textSelection(.enabled)
            Button { choosing = true } label: {
                Label(personalText("Choose another IPA", "اختار IPA للمقارنة"), systemImage: "doc.badge.plus").frame(maxWidth: .infinity, minHeight: 44)
            }.buttonStyle(.mirsaPrimary).disabled(busy).accessibilityIdentifier("ipa-compare-choose")
        }.padding(MirsaSpacing.card).appsGlass(cornerRadius: MirsaRadius.l)
    }
    @ViewBuilder private func comparison(_ value: IPAVersionComparison.Result) -> some View {
        if !value.sameApp {
            Label(personalText("Different bundle identifiers. These may be different apps, not two versions of one app.", "معرّفات التطبيق مختلفة. ممكن يكونوا تطبيقين مختلفين، مو نسختين لنفس التطبيق."), systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline).foregroundStyle(MirsaPalette.warning)
        }
        VStack(alignment: .leading, spacing: 16) {
            snapshot(value.before, title: personalText("Project copy", "نسخة المشروع"))
            Divider()
            snapshot(value.after, title: personalText("Selected copy", "النسخة المختارة"))
            Divider()
            let delta = value.sizeDelta
            Text(personalText("Archive size change", "فرق حجم الأرشيف")).font(.headline)
            Text((delta > 0 ? "+" : delta < 0 ? "−" : "") + ByteCountFormatter.string(fromByteCount: abs(delta), countStyle: .file))
                .font(.title2.monospacedDigit().bold()).foregroundStyle(MirsaPalette.accentSoft)
                .environment(\.layoutDirection, .leftToRight).accessibilityIdentifier("ipa-compare-size-delta")
        }.padding(MirsaSpacing.card).appsGlass(cornerRadius: MirsaRadius.l)
        if value.before.inventoryIncomplete || value.after.inventoryIncomplete {
            Label(personalText("File inventory is incomplete. Missing entries do not prove removal.", "قائمة الملفات مو كاملة. غياب ملف ما بيأكد إنه انحذف."), systemImage: "exclamationmark.triangle").foregroundStyle(MirsaPalette.warning)
        }
        if let changes = value.entitlementChanges {
            changesCard(personalText("Executable entitlements", "صلاحيات الملف التنفيذي"), symbol: "key.fill", changes: changes)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Label(personalText("Executable entitlements", "صلاحيات الملف التنفيذي"), systemImage: "key.fill").font(.headline)
                Text(personalText("Unavailable in one or both copies. Unknown is not treated as empty or removed.", "الصلاحيات غير متاحة بإحدى النسختين أو كليهما. ما منعتبر المجهول فاضي أو محذوف."))
                    .foregroundStyle(MirsaPalette.warning)
            }.padding(MirsaSpacing.card).appsGlass(cornerRadius: MirsaRadius.l)
        }
        changesCard(personalText("Frameworks and libraries", "المكتبات"), symbol: "shippingbox.fill", changes: value.frameworkChanges)
        changesCard(personalText("App extensions", "إضافات التطبيق"), symbol: "puzzlepiece.extension.fill", changes: value.pluginChanges)
        VStack(alignment: .leading, spacing: 14) {
            Label(personalText("Selected add-on compatibility", "توافق إضافاتك المختارة"), systemImage: "checkmark.shield").font(.headline)
            compatibility(value.before.compatibility, title: personalText("Project copy", "نسخة المشروع"))
            Divider()
            compatibility(value.after.compatibility, title: personalText("Selected copy", "النسخة المختارة"))
        }.padding(MirsaSpacing.card).appsGlass(cornerRadius: MirsaRadius.l)
        Text(personalText("A static comparison cannot guarantee launch, detect every hook conflict, or grant entitlements. Framework lists compare paths, not binary contents. Plug-in entitlements are not compared.", "المقارنة الثابتة ما بتضمن التشغيل، ولا بتكشف كل تعارضات الهوكات، ولا بتمنح صلاحيات. قوائم المكتبات بتقارن المسارات مو محتوى الكود. صلاحيات إضافات التطبيق مو ضمن المقارنة."))
            .font(.caption).foregroundStyle(.secondary)
    }
    private func snapshot(_ value: IPAVersionComparison.Snapshot, title: String) -> some View {
        let archiveSize = ByteCountFormatter.string(fromByteCount: value.bytes, countStyle: .file)
        let minimumOS = "iOS " + value.minimumOS
        let frameworks = personalText("Frameworks", "مكتبات") + " \(value.frameworks.count)"
        let extensions = personalText("Extensions", "إضافات") + " \(value.plugins.count)"
        let summary = [archiveSize, minimumOS, frameworks, extensions].joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(MirsaPalette.accentSoft)
            Text(value.name).font(.headline)
            Text(value.version).font(.subheadline.monospaced())
            Text(value.bundleID).font(.caption.monospaced()).textSelection(.enabled)
            Text(summary)
                .font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func changesCard(_ title: String, symbol: String, changes: [IPAVersionComparison.Change]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Label(title, systemImage: symbol).font(.headline); Spacer(); Text("\(changes.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            if changes.isEmpty { Text(personalText("No differences found.", "ما في اختلافات ظاهرة.")).font(.subheadline).foregroundStyle(.secondary) }
            ForEach(Array(changes.prefix(200))) { change in
                VStack(alignment: .leading, spacing: 5) {
                    Label(change.key, systemImage: change.kind == .added ? "plus.circle.fill" : change.kind == .removed ? "minus.circle.fill" : "pencil.circle.fill")
                        .font(.caption.monospaced()).foregroundStyle(change.kind == .removed ? MirsaPalette.warning : MirsaPalette.accentSoft)
                    if let before = change.before {
                        Text(personalText("Before", "قبل") + "  " + before).font(.caption).foregroundStyle(.secondary)
                    }
                    if let after = change.after { Text(personalText("After", "بعد") + "  " + after).font(.caption) }
                }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                Divider()
            }
            if changes.count > 200 { Text(personalText("Showing the first 200 differences.", "عم نعرض أول 200 اختلاف.")).font(.caption).foregroundStyle(.secondary) }
        }.padding(MirsaSpacing.card).appsGlass(cornerRadius: MirsaRadius.l)
    }
    @ViewBuilder private func compatibility(_ report: AddonCompatibility.Report?, title: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.subheadline.bold())
            if let report {
                Text(personalText("Inspected libraries", "المكتبات المفحوصة") + " \(report.inspected)").font(.caption).foregroundStyle(.secondary)
                if report.needsReview {
                    Text(report.summary).font(.caption).foregroundStyle(MirsaPalette.warning).textSelection(.enabled)
                } else {
                    Label(personalText("No static warnings. Runtime compatibility is not guaranteed.", "ما في تنبيهات ثابتة. توافق التشغيل مو مضمون."), systemImage: "checkmark.circle").font(.caption).foregroundStyle(MirsaPalette.success)
                }
            } else { Text(personalText("No add-ons selected in this project.", "ما في إضافات مختارة بهالمشروع.")).font(.caption).foregroundStyle(.secondary) }
        }
    }
    @MainActor private func begin(_ candidate: URL) {
        guard !busy else { return }
        let ownership = PortableBackup43Ownership.shared
        let lease: PortableBackup43Ownership.MutationLease
        do { lease = try ownership.beginMutation() }
        catch { failure = error.localizedDescription; return }
        busy = true; failure = nil; result = nil
        let id = UUID(); runID = id
        let deviceOS = UIDevice.current.systemVersion
        task = Task { @MainActor in
            defer { ownership.endMutation(lease) }
            let scan = Task.detached(priority: .userInitiated) {
                let scope = candidate.startAccessingSecurityScopedResource()
                defer { if scope { candidate.stopAccessingSecurityScopedResource() } }
                return try IPAVersionComparison.compare(original, candidate, addons: addons, deviceOS: deviceOS)
            }
            do {
                let value = try await withTaskCancellationHandler { try await scan.value } onCancel: { scan.cancel() }
                guard !Task.isCancelled, runID == id else { return }
                result = value
            } catch {
                guard !Task.isCancelled, runID == id else { return }
                failure = error.localizedDescription
            }
            busy = false; task = nil
        }
    }
}
