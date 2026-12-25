import CryptoKit
import Foundation
import SwiftUI

/// Local, offline static X-Ray inspector for an unpacked `.app` bundle and duplicate/space
/// analyzer for local IPA downloads. Zero network calls, zero external brand references.
///
/// Honesty note: static inspection flags common risk signals (broad ATS exceptions,
/// sensitive privacy usage keys, extra frameworks/extensions, version diffs) — it does
/// not claim 100% malware detection.
struct MirsaXRayReport: Identifiable, Equatable, Sendable {
    enum Severity: String, Sendable {
        case info, notice, warning
    }

    struct Finding: Identifiable, Equatable, Sendable {
        let id: String
        let severity: Severity
        let title: String
        let detail: String
    }

    let id = UUID()
    let bundleID: String
    let version: String
    let frameworkCount: Int
    let extensionCount: Int
    let dylibCount: Int
    let privacyKeys: [String]
    let allowsArbitraryLoads: Bool
    let findings: [Finding]
    let inspectedAt: Date

    var warningCount: Int { findings.filter { $0.severity == .warning }.count }
    var noticeCount: Int { findings.filter { $0.severity == .notice }.count }
}

struct MirsaXRayDiff: Equatable, Sendable {
    let addedPrivacyKeys: [String]
    let removedPrivacyKeys: [String]
    let addedFrameworks: Int
    let addedExtensions: Int
    let atsChangedToUnsafe: Bool

    var hasChanges: Bool {
        !addedPrivacyKeys.isEmpty || !removedPrivacyKeys.isEmpty
            || addedFrameworks != 0 || addedExtensions != 0 || atsChangedToUnsafe
    }
}

struct MirsaDuplicateGroup: Identifiable, Equatable, Sendable {
    let id: String // SHA-256 hex digest
    let fileNames: [String]
    let fileSizeBytes: Int64

    var reclaimableBytes: Int64 {
        guard fileNames.count > 1 else { return 0 }
        return fileSizeBytes * Int64(fileNames.count - 1)
    }
}

enum MirsaIPAXRayEngine {
    /// Inspects an unpacked `.app` bundle directory entirely offline.
    static func inspect(appURL: URL, previous: MirsaXRayReport? = nil) -> MirsaXRayReport {
        let fm = FileManager.default
        let infoURL = appURL.appendingPathComponent("Info.plist")
        let info = (try? Data(contentsOf: infoURL))
            .flatMap { (try? PropertyListSerialization.propertyList(from: $0, format: nil)) as? [String: Any] } ?? [:]

        let bundleID = (info["CFBundleIdentifier"] as? String) ?? ""
        let version = (info["CFBundleShortVersionString"] as? String) ?? (info["CFBundleVersion"] as? String) ?? ""

        let frameworksURL = appURL.appendingPathComponent("Frameworks")
        let pluginsURL = appURL.appendingPathComponent("PlugIns")

        let frameworkItems = (try? fm.contentsOfDirectory(atPath: frameworksURL.path)) ?? []
        let frameworkCount = frameworkItems.filter { $0.hasSuffix(".framework") }.count
        let dylibCount = frameworkItems.filter { $0.hasSuffix(".dylib") }.count

        let pluginItems = (try? fm.contentsOfDirectory(atPath: pluginsURL.path)) ?? []
        let extensionCount = pluginItems.filter { $0.hasSuffix(".appex") }.count

        let privacyKeys = info.keys
            .filter { $0.hasPrefix("NS") && $0.hasSuffix("UsageDescription") }
            .sorted()

        let ats = info["NSAppTransportSecurity"] as? [String: Any]
        let allowsArbitraryLoads = (ats?["NSAllowsArbitraryLoads"] as? Bool) == true

        var findings: [MirsaXRayReport.Finding] = []

        if allowsArbitraryLoads {
            findings.append(MirsaXRayReport.Finding(
                id: "ats-arbitrary",
                severity: .warning,
                title: tr5("Allows unencrypted HTTP", "يسمح باتصالات HTTP غير مشفرة", de: "Erlaubt unverschlüsseltes HTTP", ckb: "ڕێگە بە HTTPی ناپاریزراو دەدات", kmr: "Destûrê dide HTTP ya neşîfrekirî"),
                detail: tr5("NSAllowsArbitraryLoads is enabled in Info.plist.",
                            "خيار NSAllowsArbitraryLoads مفعّل داخل Info.plist.",
                            de: "NSAllowsArbitraryLoads ist aktiviert.",
                            ckb: "NSAllowsArbitraryLoads چالاککراوە.",
                            kmr: "NSAllowsArbitraryLoads çalak e.")
            ))
        }

        if dylibCount > 0 {
            findings.append(MirsaXRayReport.Finding(
                id: "embedded-dylibs",
                severity: dylibCount >= 5 ? .warning : .notice,
                title: tr5("Embedded dynamic libraries (\(dylibCount))", "مكتبات ديناميكية مضمّنة (\(dylibCount))", de: "Eingebettete Bibliotheken (\(dylibCount))", ckb: "کتێبخانە داینامیکییەکان (\(dylibCount))", kmr: "Pirtûkxaneyên dînamîk (\(dylibCount))"),
                detail: tr5("Review injected or third-party .dylib files before installing.",
                            "راجع ملفات .dylib المضمّنة أو المحقونة قبل التثبيت.",
                            de: "Prüfe eingebettete .dylib-Dateien vor der Installation.",
                            ckb: "پێش دامەزراندن فایلەکانی .dylib بپشکنە.",
                            kmr: "Berî sazkirinê pelên .dylib kontrol bike.")
            ))
        }

        let sensitiveKeys = ["NSLocationAlwaysAndWhenInUseUsageDescription", "NSContactsUsageDescription", "NSMicrophoneUsageDescription", "NSCameraUsageDescription"]
        let matchedSensitive = privacyKeys.filter { sensitiveKeys.contains($0) }
        if !matchedSensitive.isEmpty {
            findings.append(MirsaXRayReport.Finding(
                id: "sensitive-privacy",
                severity: .notice,
                title: tr5("Sensitive permissions (\(matchedSensitive.count))", "صلاحيات حساسة (\(matchedSensitive.count))", de: "Sensible Berechtigungen (\(matchedSensitive.count))", ckb: "مۆڵەتە هەستیارەکان (\(matchedSensitive.count))", kmr: "Destûrên hestiyar (\(matchedSensitive.count))"),
                detail: matchedSensitive.joined(separator: ", ")
            ))
        }

        if let schemes = info["CFBundleURLTypes"] as? [[String: Any]] {
            let count = schemes.compactMap { $0["CFBundleURLSchemes"] as? [String] }.flatMap { $0 }.count
            if count > 8 {
                findings.append(MirsaXRayReport.Finding(
                    id: "many-url-schemes",
                    severity: .notice,
                    title: tr5("Many URL schemes (\(count))", "روابط فتح كثيرة (\(count))", de: "Viele URL-Schemata (\(count))", ckb: "بەستەری کردنەوەی زۆر (\(count))", kmr: "Gelek şemayên URL (\(count))"),
                    detail: tr5("May conflict with other installed apps.",
                                "قد تتعارض مع تطبيقات أخرى مثبّتة.",
                                de: "Kann mit anderen Apps kollidieren.",
                                ckb: "ڕەنگە لەگەڵ ئەپی تر بەرکەوتن بکات.",
                                kmr: "Dibe ku bi sepanên din re li hev neke.")
                ))
            }
        }

        let report = MirsaXRayReport(
            bundleID: bundleID,
            version: version,
            frameworkCount: frameworkCount,
            extensionCount: extensionCount,
            dylibCount: dylibCount,
            privacyKeys: privacyKeys,
            allowsArbitraryLoads: allowsArbitraryLoads,
            findings: findings,
            inspectedAt: Date()
        )

        if let previous {
            let d = diff(previous: previous, current: report)
            if d.atsChangedToUnsafe || !d.addedPrivacyKeys.isEmpty {
                var extra = report.findings
                if d.atsChangedToUnsafe {
                    extra.insert(MirsaXRayReport.Finding(
                        id: "diff-ats",
                        severity: .warning,
                        title: tr5("Update weakened transport security", "التحديث أضعف حماية الاتصال", de: "Update schwächt Transportsicherheit", ckb: "نوێکردنەوە ئاسایشی پەیوەندی لاواز کرد", kmr: "Nûkirin ewlehiya girêdanê qels kir"),
                        detail: tr5("Previous version did not enable NSAllowsArbitraryLoads.",
                                    "النسخة السابقة لم تكن تفعّل NSAllowsArbitraryLoads.",
                                    de: "Vorherige Version nutzte kein NSAllowsArbitraryLoads.",
                                    ckb: "وەشانی پێشوو NSAllowsArbitraryLoadsی تێدا نەبوو.",
                                    kmr: "Guhertoya berê NSAllowsArbitraryLoads neçar dikir.")
                    ), at: 0)
                }
                if !d.addedPrivacyKeys.isEmpty {
                    extra.insert(MirsaXRayReport.Finding(
                        id: "diff-privacy",
                        severity: .notice,
                        title: tr5("New permissions added (\(d.addedPrivacyKeys.count))", "أُضيفت صلاحيات جديدة (\(d.addedPrivacyKeys.count))", de: "Neue Berechtigungen (\(d.addedPrivacyKeys.count))", ckb: "مۆڵەتی نوێ زیادکرا (\(d.addedPrivacyKeys.count))", kmr: "Destûrên nû hatin zêdekirin (\(d.addedPrivacyKeys.count))"),
                        detail: d.addedPrivacyKeys.joined(separator: ", ")
                    ), at: 0)
                }
                return MirsaXRayReport(
                    bundleID: bundleID,
                    version: version,
                    frameworkCount: frameworkCount,
                    extensionCount: extensionCount,
                    dylibCount: dylibCount,
                    privacyKeys: privacyKeys,
                    allowsArbitraryLoads: allowsArbitraryLoads,
                    findings: extra,
                    inspectedAt: report.inspectedAt
                )
            }
        }
        return report
    }

    static func diff(previous: MirsaXRayReport, current: MirsaXRayReport) -> MirsaXRayDiff {
        let oldSet = Set(previous.privacyKeys)
        let newSet = Set(current.privacyKeys)
        return MirsaXRayDiff(
            addedPrivacyKeys: newSet.subtracting(oldSet).sorted(),
            removedPrivacyKeys: oldSet.subtracting(newSet).sorted(),
            addedFrameworks: current.frameworkCount - previous.frameworkCount,
            addedExtensions: current.extensionCount - previous.extensionCount,
            atsChangedToUnsafe: !previous.allowsArbitraryLoads && current.allowsArbitraryLoads
        )
    }

    /// Streams files in chunks to compute SHA-256 without loading huge IPAs into RAM.
    /// Call off the main actor.
    static func findDuplicates(in directory: URL, extensions: Set<String> = ["ipa", "tipa", "mirsa"]) -> [MirsaDuplicateGroup] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var bySize: [Int64: [URL]] = [:]
        for url in urls {
            guard extensions.contains(url.pathExtension.lowercased()),
                  let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  vals.isRegularFile == true,
                  let size = vals.fileSize, size > 0 else { continue }
            bySize[Int64(size), default: []].append(url)
        }

        var groups: [MirsaDuplicateGroup] = []
        for (size, candidates) in bySize where candidates.count > 1 {
            var byDigest: [String: [String]] = [:]
            for url in candidates {
                guard let digest = sha256Hex(of: url) else { continue }
                byDigest[digest, default: []].append(url.lastPathComponent)
            }
            for (digest, names) in byDigest where names.count > 1 {
                groups.append(MirsaDuplicateGroup(id: digest, fileNames: names.sorted(), fileSizeBytes: size))
            }
        }
        return groups.sorted { $0.reclaimableBytes > $1.reclaimableBytes }
    }

    private static func sha256Hex(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        let chunkSize = 256 * 1024
        while true {
            guard let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Standalone 5-language X-Ray summary card ready to embed in install preview / preflight.
struct MirsaIPAXRayCard: View {
    let report: MirsaXRayReport

    var body: some View {
        VStack(alignment: .leading, spacing: MirsaSpacing.s) {
            HStack {
                Label(
                    tr5("App X-Ray", "فحص الأشعة للتطبيق", de: "App-Röntgen", ckb: "پشکنینی قووڵ", kmr: "Kontrola kûr"),
                    systemImage: "shield.lefthalf.filled"
                )
                .font(MirsaFont.sectionTitle)
                .foregroundStyle(MirsaPalette.textPrimary)
                Spacer()
                Text(report.warningCount > 0 ? "\(report.warningCount)" : "✓")
                    .font(MirsaFont.badge)
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(report.warningCount > 0 ? MirsaPalette.warning : MirsaPalette.success, in: Capsule())
            }

            HStack(spacing: MirsaSpacing.m) {
                metric(tr5("Frameworks", "الأطر", de: "Frameworks", ckb: "چوارچێوە", kmr: "Çarçove"), "\(report.frameworkCount)")
                metric(tr5("Dylibs", "المكتبات", de: "Dylibs", ckb: "کتێبخانە", kmr: "Pirtûkxane"), "\(report.dylibCount)")
                metric(tr5("Plugins", "الامتدادات", de: "Plugins", ckb: "پێوەکراو", kmr: "Pêvek"), "\(report.extensionCount)")
            }

            if report.findings.isEmpty {
                Text(tr5(
                    "No common risk signals found in static metadata (offline check).",
                    "لا توجد علامات خطر شائعة في البيانات الثابتة (فحص محلي).",
                    de: "Keine auffälligen statischen Risikosignale gefunden.",
                    ckb: "هیچ نیشانەیەکی مەترسی باو نەدۆزرایەوە.",
                    kmr: "Tu nîşanên rîskê nehatin dîtin."
                ))
                .font(MirsaFont.caption)
                .foregroundStyle(MirsaPalette.success)
            } else {
                ForEach(report.findings.prefix(5)) { finding in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(finding.title)
                            .font(MirsaFont.secondary.weight(.semibold))
                            .foregroundStyle(finding.severity == .warning ? MirsaPalette.warning : MirsaPalette.textPrimary)
                        Text(finding.detail)
                            .font(MirsaFont.caption)
                            .foregroundStyle(MirsaPalette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(MirsaSpacing.card)
        .mirsaCard()
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(MirsaFont.cardTitle).foregroundStyle(MirsaPalette.textPrimary)
            Text(label).font(MirsaFont.caption).foregroundStyle(MirsaPalette.textSecondary)
        }
    }
}

/// Standalone 5-language duplicate/space-saver summary card.
struct MirsaDuplicateSpaceCard: View {
    let groups: [MirsaDuplicateGroup]

    private var totalReclaimable: Int64 {
        groups.reduce(0) { $0 + $1.reclaimableBytes }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MirsaSpacing.s) {
            HStack {
                Label(
                    tr5("Duplicate Finder", "كشف التكرار وتوفير المساحة", de: "Duplikate finden", ckb: "دۆزینەوەی دووبارە", kmr: "Dubareyan bibîne"),
                    systemImage: "square.stack.3d.down.right"
                )
                .font(MirsaFont.sectionTitle)
                .foregroundStyle(MirsaPalette.textPrimary)
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: totalReclaimable, countStyle: .file))
                    .font(MirsaFont.badge)
                    .foregroundStyle(MirsaPalette.onAccent)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(MirsaPalette.accentGradient, in: Capsule())
            }
            if groups.isEmpty {
                Text(tr5(
                    "No duplicate IPA or recipe files detected.",
                    "لا توجد ملفات IPA أو وصفات مكرّرة.",
                    de: "Keine doppelten IPA- oder Rezeptdateien gefunden.",
                    ckb: "هیچ فایلی دووبارە نەدۆزرایەوە.",
                    kmr: "Pelên dubare nehatin dîtin."
                ))
                .font(MirsaFont.caption)
                .foregroundStyle(MirsaPalette.textSecondary)
            } else {
                ForEach(groups.prefix(5)) { group in
                    Text(group.fileNames.joined(separator: " • "))
                        .font(MirsaFont.caption)
                        .foregroundStyle(MirsaPalette.textSecondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(MirsaSpacing.card)
        .mirsaCard()
    }
}
