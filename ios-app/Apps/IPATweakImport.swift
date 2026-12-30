import Foundation
import SwiftUI

enum IPATweakImportText {
    static func error(_ detail: String) -> String {
        if detail.contains("cancelled") { return tr("Import cancelled.", "انلغت الإضافة.", ckb: "هاوردەکردن هەڵوەشایەوە.", kmr: "Anîn hat betalkirin.") }
        if detail.contains("limits") || detail.contains("disk") {
            return tr("Not enough space or this archive exceeds safe import limits (128 MB per file, 256 MB expanded, 10,000 entries).",
                      "المساحة مو كافية أو الأرشيف أكبر من حدود الإضافة الآمنة (128 MB للملف، 256 MB بعد الفك، 10,000 ملف).",
                      ckb: "شوێن بەس نییە یان ئەرشیفەکە لە سنووری سەلامەتی زیاترە (128 MB بۆ فایل، 256 MB دوای کردنەوە، 10,000 فایل).",
                      kmr: "Cih têr nake an arşîv ji sînorê ewle mezintir e (128 MB her dosya, 256 MB vekirî, 10,000 dosya).")
        }
        return tr("Cannot import this archive. It may be damaged, encrypted, contain unsafe paths or links, or have no valid arm64 tweak. Import ordinary ZIP, .deb, .dylib or link-free .framework files. Nothing was installed.",
                  "ما قدرت أضيف هالأرشيف. ممكن تالف، مشفّر، فيه مسارات أو روابط غير آمنة، أو ما فيه تويك arm64 صالح. اختار ZIP عادي أو deb أو dylib أو framework بلا روابط. ما تثبّت شي.",
                  ckb: "نەتوانرا ئەرشیفەکە هاوردە بکرێت. ڕەنگە خراپ یان نهێنیکراو بێت، ڕێڕەو یان بەستەری ناسەلامەت بگرێتەوە، یان tweaki arm64 دروستی نەبێت. ZIPی ئاسایی، deb، dylib یان frameworkی بێ بەستەر هەڵبژێرە. هیچ شتێک دانەمەزرا.",
                  kmr: "Arşîv nayê anîn. Dibe ku xerab, şîfrekirî, rê an girêdanên neewle tê de bin, an tweakeke arm64 ya derbasdar tê de tune be. ZIPa asayî, deb, dylib an framework bê girêdan hilbijêre. Tiştek nehat sazkirin.")
    }
}

struct IPATweakImportCandidate: Decodable, Identifiable, Sendable {
    let id: String
    let path: String
    let name: String
    let kind: String
    let origin: String
    let sha256: String
    let identity: String
    let ambiguous: Bool
    var targetBundleIDs: [String]? = nil
}

struct IPATweakImportChoice: Identifiable {
    let id = UUID()
    let candidates: [IPATweakImportCandidate]
}

struct IPATweakImportSelectionView: View {
    let choice: IPATweakImportChoice
    let finish: ([String]?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<String>()
    private var valid: Bool {
        let chosen = choice.candidates.filter { selected.contains($0.id) }
        return !chosen.isEmpty && Set(chosen.map(\.identity)).count == chosen.count
    }
    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(tr("Choose additions to keep. Matching .deb copies were removed in favor of the identical direct dylib. Different versions with the same name need your choice.",
                                "اختار الإضافات اللي بدك تحتفظ فيها. نسخة deb المطابقة انشالت لصالح dylib نفسه. إذا في نسخ مختلفة بنفس الاسم، اختار وحدة.",
                                ckb: "زیادکراوەکان هەڵبژێرە. کۆپی debی هاوشێوە بە dylibی ڕاستەوخۆ جێگیر کراوە. لە وەشانە جیاوازەکانی هەمان ناو یەکێک هەڵبژێرە.",
                                kmr: "Pêvekan hilbijêre. Kopiya deb ya heman bi dyliba rasterast hat guhertin. Ji guhertoyên cuda yên bi heman navî yekê hilbijêre."))
                            .font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
                        ForEach(choice.candidates) { candidate in
                            Button {
                                if selected.contains(candidate.id) { selected.remove(candidate.id) }
                                else {
                                    for other in choice.candidates where other.identity == candidate.identity { selected.remove(other.id) }
                                    selected.insert(candidate.id)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: selected.contains(candidate.id) ? "checkmark.circle.fill" : "circle")
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(candidate.name).font(.headline)
                                        Text(candidate.origin + " · " + candidate.path).font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                                        Text(String(candidate.sha256.prefix(12))).font(.caption.monospaced()).foregroundStyle(MirsaPalette.textSecondary)
                                    }
                                    Spacer(minLength: 0)
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(14).appsGlass(cornerRadius: 16)
                            }.buttonStyle(.plain)
                        }
                        Text(tr("Only code and complete framework bundles are kept. Scripts are never executed. Review trust before signing or installing.",
                                "بينحفظ الكود والفريمورك كامل بس. السكربتات ما بتشتغل أبداً. راجع الثقة قبل التوقيع أو التثبيت.",
                                ckb: "تەنیا کۆد و frameworkی تەواو دەپارێزرێت. سکریپت جێبەجێ ناکرێت. پێش واژۆکردن یان دامەزراندن متمانە بپشکنە.",
                                kmr: "Tenê kod û frameworkên tevahî tên parastin. Skrîpt qet nayên meşandin. Berî îmzekirin an sazkirinê baweriyê kontrol bike."))
                            .font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
                    }.padding(20)
                }
            }
            .navigationTitle(tr("Choose additions", "اختيار الإضافات", ckb: "زیادکراوەکان هەڵبژێرە", kmr: "Pêvekan hilbijêre"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(tr("Cancel", "إلغاء", ckb: "هەڵوەشاندنەوە", kmr: "Betal")) { finish(nil); dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(tr("Add", "إضافة", ckb: "زیادکردن", kmr: "Zêde bike")) { finish(Array(selected)); dismiss() }.disabled(!valid)
                }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .onAppear { selected = Set(choice.candidates.filter { !$0.ambiguous }.map(\.id)) }
    }
}


// An archive's filter is a routing hint, never permission to execute its code.
// Unsupported or incomplete filters remain manual-only; never broaden a filter.
enum TweakBundleMetadata {
    static func validBundleID(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return value.utf8.count <= 255 && parts.count >= 2 && parts.allSatisfy { part in
            !part.isEmpty && part.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) ||
                (48...57).contains($0) || $0 == 45
            }
        }
    }

    static func targets(_ data: Data) -> [String]? {
        guard !data.isEmpty, data.count <= 65_536,
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dictionary = plist as? [String: Any],
              let filter = dictionary["Filter"] as? [String: Any],
              // Classes, executables and version constraints cannot be faithfully
              // resolved against a saved bundle ID alone. Do not ignore them.
              Set(filter.keys) == Set(["Bundles"]),
              let bundles = filter["Bundles"] as? [String],
              !bundles.isEmpty, bundles.count <= 256,
              bundles.allSatisfy({ validBundleID($0) }) else { return nil }
        return Array(Set(bundles)).sorted()
    }

    static func read(_ candidate: IPATweakImportCandidate, session: URL) -> [String]? {
        // Framework Info.plist describes the framework, not its target app.
        guard candidate.kind == "dylib" else { return nil }
        let parts = candidate.path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, !candidate.path.contains("\\"), !candidate.path.contains("\0"),
              !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        let file = session.appendingPathComponent(candidate.path).deletingPathExtension().appendingPathExtension("plist")
        do {
            var current = session
            for part in file.pathComponents.dropFirst(session.pathComponents.count) {
                current.appendPathComponent(part)
                guard try current.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { return nil }
            }
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, let size = values.fileSize,
                  size > 0, size <= 65_536 else { return nil }
            // A hard read bound holds even if the entry changes after stat.
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: 65_537) ?? Data()
            guard data.count == size else { return nil }
            return targets(data)
        } catch { return nil }
    }

    /// All selected roots are attached together. A union would route unrelated
    /// code to apps targeted by only one component. Missing metadata is manual.
    static func commonTargets(_ groups: [[String]?]) -> [String]? {
        guard !groups.isEmpty else { return nil }
        var result: Set<String>?
        for group in groups {
            guard let group, !group.isEmpty, group.count <= 256,
                  group.allSatisfy({ validBundleID($0) }) else { return nil }
            let values = Set(group)
            result = result.map { $0.intersection(values) } ?? values
        }
        guard let result, !result.isEmpty else { return nil }
        return result.sorted()
    }
}
