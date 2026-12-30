import SwiftUI

/// Pure editing model for libraries a project already links (original IPA is never modified; the plan
/// is applied on the disposable signing copy). Reset = empty plan.
enum ExistingLibraryPlan {
    /// Executable lives at the app root, so its owner path has no "/".
    static func isMain(_ owner: String) -> Bool { !owner.contains("/") }

    /// Owning framework folder name for a bundled binary, e.g. "Frameworks/Foo.framework/Foo" -> "Foo.framework".
    static func frameworkName(_ owner: String) -> String {
        owner.split(separator: "/").first(where: { $0.hasSuffix(".framework") || $0.hasSuffix(".appex") }).map(String.init)
            ?? (owner.split(separator: "/").last.map(String.init) ?? owner)
    }

    static func isVerifiedRuntime(_ lib: ExistingProjectLibrary) -> Bool {
        lib.kind == "runtime" && lib.provenance == "verifiedMirsaRuntime" && lib.owner == "Frameworks/MirsaLoadOrder.txt"
    }

    static func ownerLabel(_ owner: String) -> String {
        if owner == "Frameworks/MirsaLoadOrder.txt" {
            return tr("Mirsa runtime list", "قائمة تحميل مرسى", ckb: "لیستی بارکردنی میرسا", kmr: "Lîsteya barkirina Mirsa")
        }
        return isMain(owner) ? tr("Main executable", "الملف الرئيسي", ckb: "فایلی سەرەکی", kmr: "Pelê sereke") : frameworkName(owner)
    }

    static func provenanceLabel(_ lib: ExistingProjectLibrary) -> String {
        if isVerifiedRuntime(lib) {
            return tr("Via verified Mirsa runtime", "عبر محمّل مرسى المتحقق منه", ckb: "لە ڕێگەی بارکەری پشتڕاستکراوەی میرسا", kmr: "Bi barkera piştrastkirî ya Mirsa")
        }
        return isMain(lib.owner)
            ? tr("Via main executable", "عبر الملف الرئيسي", ckb: "لە ڕێگەی فایلی سەرەکییەوە", kmr: "Bi riya pelê sereke")
            : tr("Via ", "عبر ", ckb: "لە ڕێگەی ", kmr: "Bi riya ") + frameworkName(lib.owner)
    }

    static func stateLabel(_ lib: ExistingProjectLibrary) -> String {
        lib.bundledPath != nil
            ? tr("Bundled in the app", "موجودة داخل التطبيق", ckb: "لەناو ئەپەکەدایە", kmr: "Di nav sepanê de ye")
            : tr("Location unresolved", "المكان غير محدد", ckb: "شوێنەکەی دیارینەکراوە", kmr: "Cih nehatiye diyarkirin")
    }

    static func removeTitle() -> String { tr("Remove this library?", "تشيل هالمكتبة؟", ckb: "ئەم کتێبخانەیە لابدرێت؟", kmr: "Ev pirtûkxane were rakirin?") }
    static func removeWarning() -> String {
        tr("If the app or another library needs it, the app can crash or fail to open. Shared files and files used by frameworks are kept. Only the signed copy changes.",
           "إذا التطبيق أو مكتبة تانية محتاجتها، ممكن التطبيق يسكّر أو ما يفتح. الملفات المشتركة وملفات الفريموركات بتضل. النسخة الموقّعة بس بتتغيّر.",
           ckb: "ئەگەر ئەپەکە یان کتێبخانەیەکی تر پێویستی پێی بێت، ڕەنگە ئەپەکە دابخرێت یان نەکرێتەوە. فایلە هاوبەشەکان و فایلەکانی فرەیمۆرک دەمێننەوە. تەنها کۆپی واژۆکراو دەگۆڕێت.",
           kmr: "Ger sepan an pirtûkxaneyek din hewceyî wê be, sepan dikare bigire an venebe. Pelên hevpar û yên frameworkan dimînin. Tenê kopiya îmzekirî diguherîne.")
    }

    static let explainer: () -> String = {
        tr("These libraries came with the app already. Having a file inside the app does not mean Mirsa injected it. Removing or reordering only changes the copy that gets signed.",
           "هاي المكتبات كانت أصلاً مع التطبيق. وجود ملف جوّا التطبيق ما يعني إنّو Mirsa حقنو. الحذف أو الترتيب بيغيّر النسخة اللي بتنوقّع بس.",
           ckb: "ئەم کتێبخانانە لە سەرەتاوە لەگەڵ ئەپەکە بوون. بوونی فایل لەناو ئەپەکە مانای ئەوە نییە Mirsa تێیکردووە. سڕینەوە یان ڕیزکردن تەنها ئەو کۆپییە دەگۆڕێت کە واژۆ دەکرێت.",
           kmr: "Ev pirtûkxane ji destpêkê ve bi sepanê re bûn. Heye ku pelek di nav sepanê de be wateya wê nîne ku Mirsa danî. Jêbirin an rêzkirin tenê kopiya ku tê îmzekirin diguherîne.")
    }

    /// Libraries of one owner in their effective order, removed ones kept (flagged) so they can be restored.
    static func effective(_ libs: [ExistingProjectLibrary], owner: String, edits: [ExistingLibraryEdit]) -> [(lib: ExistingProjectLibrary, removed: Bool)] {
        let mine = libs.filter { $0.owner == owner }
        let edit = edits.first { $0.owner == owner }
        let removed = Set(edit?.removed ?? [])
        let order = edit?.order ?? []
        let ordered = mine.sorted {
            (order.firstIndex(of: $0.loadPath) ?? Int.max, mine.firstIndex(of: $0) ?? 0) < (order.firstIndex(of: $1.loadPath) ?? Int.max, mine.firstIndex(of: $1) ?? 0)
        }
        return ordered.map { ($0, removed.contains($0.loadPath)) }
    }

    private static func normalized(_ edits: [ExistingLibraryEdit]) -> [ExistingLibraryEdit] {
        edits.filter { !$0.removed.isEmpty || !$0.order.isEmpty || !($0.disabled ?? []).isEmpty }
    }

    static func toggleRemoved(_ lib: ExistingProjectLibrary, in edits: [ExistingLibraryEdit]) -> [ExistingLibraryEdit] {
        var out = edits
        var e = out.first { $0.owner == lib.owner } ?? ExistingLibraryEdit(owner: lib.owner)
        if let i = e.removed.firstIndex(of: lib.loadPath) { e.removed.remove(at: i) }
        else { e.removed.append(lib.loadPath); e.disabled?.removeAll { $0 == lib.loadPath }; e.order.removeAll { $0 == lib.loadPath } }
        out.removeAll { $0.owner == lib.owner }
        out.append(e)
        return normalized(out)
    }

    static func isDisabled(_ lib: ExistingProjectLibrary, in edits: [ExistingLibraryEdit]) -> Bool {
        edits.first { $0.owner == lib.owner }?.disabled?.contains(lib.loadPath) ?? false
    }

    static func toggleDisabled(_ lib: ExistingProjectLibrary, in edits: [ExistingLibraryEdit]) -> [ExistingLibraryEdit] {
        guard lib.kind != "file" else { return edits }
        var out = edits
        var e = out.first { $0.owner == lib.owner } ?? ExistingLibraryEdit(owner: lib.owner)
        var disabled = e.disabled ?? []
        if let i = disabled.firstIndex(of: lib.loadPath) { disabled.remove(at: i) }
        else { disabled.append(lib.loadPath); e.removed.removeAll { $0 == lib.loadPath }; e.order.removeAll { $0 == lib.loadPath } }
        e.disabled = disabled.isEmpty ? nil : disabled
        out.removeAll { $0.owner == lib.owner }; out.append(e)
        return normalized(out)
    }

    /// Moves a kept library up (-1) or down (+1) among the kept libraries of its owner. Writes a full order list.
    static func move(_ lib: ExistingProjectLibrary, by delta: Int, libs: [ExistingProjectLibrary], in edits: [ExistingLibraryEdit]) -> [ExistingLibraryEdit] {
        var kept = effective(libs, owner: lib.owner, edits: edits).filter { !$0.removed && $0.lib.kind != "file" && !isDisabled($0.lib, in: edits) }.map(\.lib.loadPath)
        guard let i = kept.firstIndex(of: lib.loadPath), kept.indices.contains(i + delta) else { return edits }
        kept.swapAt(i, i + delta)
        var out = edits.filter { $0.owner != lib.owner }
        let removed = edits.first { $0.owner == lib.owner }?.removed ?? []
        out.append(ExistingLibraryEdit(owner: lib.owner, removed: removed, order: kept, disabled: edits.first { $0.owner == lib.owner }?.disabled))
        return normalized(out)
    }


    struct TweakGroup: Identifiable {
        let id: String
        let entries: [ExistingProjectLibrary]
        var representative: ExistingProjectLibrary { entries[0] }
        var name: String {
            let path = representative.bundledPath ?? representative.loadPath
            let last = URL(fileURLWithPath: path).lastPathComponent
            return last.lowercased().hasSuffix(".dylib") ? String(last.dropLast(6)) : last
        }
        var associatedBundles: [String] {
            var seen = Set<String>()
            var out: [String] = []
            for entry in entries {
                for bundle in entry.associatedBundles ?? [] where !bundle.isEmpty {
                    if seen.insert(bundle).inserted { out.append(bundle) }
                }
            }
            return out.sorted()
        }
        var associatedBundleNote: String? {
            let bundles = associatedBundles
            guard !bundles.isEmpty else { return nil }
            let joined = bundles.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ")
            return tr5("Bundle: \(joined)", "الحزمة المرافقة: \(joined)", de: "Bundle: \(joined)", ckb: "گورزەی هاوپێچ: \(joined)", kmr: "Pakêta pêve: \(joined)")
        }
        var canRemove: Bool {
            entries.allSatisfy {
                $0.bundledPath != nil && $0.tweakIdentity != nil && $0.injectionEvidence == "recognizedNameOrDirectHookDependency"
            }
        }
        private var targetNames: Set<String> {
            Set(entries.map { entry in
                let parts = (entry.kind == "file" ? (entry.bundledPath ?? entry.owner) : entry.owner).split(separator: "/")
                if let i = parts.firstIndex(where: { $0.hasSuffix(".appex") }) {
                    return parts[...i].joined(separator: "/")
                }
                return "main"
            })
        }
        var targetNote: String {
            let extensions = targetNames.filter { $0 != "main" }.count
            let main = targetNames.contains("main")
            let count = String(extensions)
            if main && extensions > 0 {
                return tr5("Targets: main + \(count) extensions", "الأهداف: الرئيسي + \(count) إضافات", de: "Ziele: Haupt-App + \(count) Erweiterungen", ckb: "ئامانج: سەرەکی + \(count) پاشکۆ", kmr: "Armanc: sereke + \(count) pêvek")
            }
            return main
                ? tr5("Target: main", "الهدف: الرئيسي", de: "Ziel: Haupt-App", ckb: "ئامانج: سەرەکی", kmr: "Armanc: sereke")
                : tr5("Targets: \(count) extensions", "الأهداف: \(count) إضافات", de: "Ziele: \(count) Erweiterungen", ckb: "ئامانج: \(count) پاشکۆ", kmr: "Armanc: \(count) pêvek")
        }
    }

    /// The scanner provides a content-verified identity and explicit injection evidence.
    /// Basenames and @rpath alone never qualify or merge arbitrary app libraries.
    static func tweakGroups(_ libraries: [ExistingProjectLibrary]) -> [TweakGroup] {
        let candidates = libraries.filter {
            guard let identity = $0.tweakIdentity, !identity.isEmpty,
                  let evidence = $0.injectionEvidence, !evidence.isEmpty else { return false }
            return $0.bundledPath != nil
        }
        let grouped = Dictionary(grouping: candidates, by: { $0.tweakIdentity! })
        return grouped.map { TweakGroup(id: $0.key, entries: $0.value.sorted { $0.id < $1.id }) }
            .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    /// Merges strict removable `existing_libraries` rows with broader read-only `injected_dylibs`
    /// rows (e.g. root `.dylib` + companion `.bundle`), preserving every removable entry and exact identity.
    static func mergedDetected(existing: [ExistingProjectLibrary], injected: [ExistingProjectLibrary]) -> [ExistingProjectLibrary] {
        var bundleMap: [String: [String]] = [:]
        for item in injected {
            let bundles = item.associatedBundles ?? []
            guard !bundles.isEmpty else { continue }
            if let bp = item.bundledPath { bundleMap[bp.lowercased(), default: []].append(contentsOf: bundles) }
            if let tid = item.tweakIdentity { bundleMap[tid, default: []].append(contentsOf: bundles) }
        }
        var merged: [ExistingProjectLibrary] = existing.map { row in
            var copy = row
            var extra = copy.associatedBundles ?? []
            if let bp = copy.bundledPath, let found = bundleMap[bp.lowercased()] { extra.append(contentsOf: found) }
            if let tid = copy.tweakIdentity, let found = bundleMap[tid] { extra.append(contentsOf: found) }
            if !extra.isEmpty {
                copy.associatedBundles = Array(Set(extra)).sorted()
            }
            return copy
        }
        let existingPaths = Set(existing.compactMap { $0.bundledPath?.lowercased() })
        let existingIdentities = Set(existing.compactMap { $0.tweakIdentity })
        var seenIDs = Set(existing.map(\.id))
        for item in injected {
            let pathCovered = item.bundledPath.map { existingPaths.contains($0.lowercased()) } ?? false
            let identityCovered = item.tweakIdentity.map { existingIdentities.contains($0) } ?? false
            if pathCovered || identityCovered { continue }
            if seenIDs.insert(item.id).inserted { merged.append(item) }
        }
        return merged
    }

    static func isRemovalSelected(_ group: TweakGroup, in edits: [ExistingLibraryEdit]) -> Bool {
        group.entries.allSatisfy { lib in
            edits.contains { $0.owner == lib.owner && $0.removed.contains(lib.loadPath) }
        }
    }

    static func setRemoval(_ selected: Bool, group: TweakGroup, in edits: [ExistingLibraryEdit]) -> [ExistingLibraryEdit] {
        var result = edits
        for lib in group.entries {
            var edit = result.first { $0.owner == lib.owner } ?? ExistingLibraryEdit(owner: lib.owner)
            edit.removed.removeAll { $0 == lib.loadPath }
            edit.expectedTargets?.removeValue(forKey: lib.loadPath)
            if selected {
                guard let path = lib.bundledPath, let identity = lib.tweakIdentity else { continue }
                var expected = edit.expectedTargets ?? [:]
                expected[lib.loadPath] = ExistingLibraryExpectedTarget(bundledPath: path, tweakIdentity: identity)
                edit.expectedTargets = expected
                edit.removed.append(lib.loadPath)
                edit.disabled?.removeAll { $0 == lib.loadPath }
                edit.order.removeAll { $0 == lib.loadPath }
            }
            result.removeAll { $0.owner == lib.owner }
            result.append(edit)
        }
        return normalized(result)
    }

    static func reset() -> [ExistingLibraryEdit] { [] }

    /// Exact owner → load command pairs that will be removed together in one pass.
    static func removalSummary(libraries: [ExistingProjectLibrary], edits: [ExistingLibraryEdit]) -> [String] {
        var lines: [String] = []
        for edit in edits {
            for load in edit.removed {
                let line = "\(edit.owner) -> \(load)"
                if !lines.contains(line) { lines.append(line) }
            }
        }
        return Array(lines.prefix(24))
    }
}


struct ExistingLibrariesCard: View {
    let libraries: [ExistingProjectLibrary]
    var sourceIPA: URL? = nil
    @Binding var edits: [ExistingLibraryEdit]
    @State private var open = false
    private var groups: [ExistingLibraryPlan.TweakGroup] { ExistingLibraryPlan.tweakGroups(libraries) }
    private var removalLines: [String] { ExistingLibraryPlan.removalSummary(libraries: libraries, edits: edits) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.easeOut(duration: 0.2)) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    Text(tr5("Already embedded tweaks", "التويكات الموجودة مسبقاً", de: "Bereits eingebettete Tweaks", ckb: "تویکە هەبووەکان", kmr: "Tweakên jixwe heyî"))
                        .font(.subheadline.weight(.semibold))
                    Text("\(groups.count)").font(.caption.monospacedDigit()).foregroundStyle(MirsaPalette.textSecondary)
                    Spacer(minLength: 4)
                    Image(systemName: open ? "chevron.up" : "chevron.down").font(.caption)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if open {
                ForEach(groups) { group in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(group.name).font(.subheadline.bold()).lineLimit(2)
                            Text(group.targetNote).font(.caption2).foregroundStyle(MirsaPalette.textSecondary)
                            if let bundleNote = group.associatedBundleNote {
                                Text(bundleNote).font(.caption2).foregroundStyle(MirsaPalette.textSecondary)
                            }
                            if groups.filter({ $0.name == group.name }).count > 1 {
                                Text((group.representative.bundledPath ?? "") + " · " + String(group.id.suffix(8)))
                                    .font(.caption2.monospaced()).foregroundStyle(MirsaPalette.textSecondary).lineLimit(2)
                            }
                        }
                        Spacer(minLength: 4)
                        if group.canRemove {
                            Toggle(isOn: Binding(
                                get: { ExistingLibraryPlan.isRemovalSelected(group, in: edits) },
                                set: { edits = ExistingLibraryPlan.setRemoval($0, group: group, in: edits) }
                            )) {
                                Text(tr5("Remove", "إزالة", de: "Entfernen", ckb: "لابردن", kmr: "Rakirin"))
                                    .font(.caption.weight(.semibold))
                            }
                            .fixedSize().tint(.red)
                            .accessibilityLabel(tr5("Remove", "إزالة", de: "Entfernen", ckb: "لابردن", kmr: "Rakirin") + " " + group.name)
                        } else {
                            Text(tr5("Detected", "مكتشفة", de: "Erkannt", ckb: "دۆزرایەوە", kmr: "Hat dîtin"))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(MirsaPalette.textSecondary)
                        }
                    }
                    .padding(.vertical, 6)
                    if group.id != groups.last?.id { Divider().opacity(0.35) }
                }
                if groups.isEmpty {
                    Text(tr5("No verified tweak candidates found.", "ما لقينا تويكات بأدلة كافية.", de: "Keine belegten Tweak-Kandidaten gefunden.", ckb: "تویکی پشتڕاستکراو نەدۆزرایەوە.", kmr: "Tweakên bi delîl nehatin dîtin."))
                        .font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                }
                if !removalLines.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr5("Will be removed together:", "رح تنشال مع بعض:", de: "Werden gemeinsam entfernt:", ckb: "پێکەوە لابردەکرێن:", kmr: "Bi hev re tê rakirin:"))
                            .font(.caption.weight(.semibold))
                        ForEach(removalLines, id: \.self) { line in
                            Text(line).font(.caption2.monospaced()).foregroundStyle(MirsaPalette.textSecondary).lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(tr5("Removal applies only when re-signing, to every copy and target shown. Required dependencies block unsafe removal. App data is not edited.",
                         "الإزالة بتتطبق عند إعادة التوقيع فقط، على كل النسخ والأهداف الظاهرة. إذا في اعتماد ضروري بتنوقف الإزالة غير الآمنة. بيانات التطبيق ما بتتعدل.",
                         de: "Entfernung nur beim erneuten Signieren, für alle angezeigten Kopien und Ziele. Benötigte Abhängigkeiten blockieren unsichere Entfernung. App-Daten bleiben unberührt.",
                         ckb: "لابردن تەنها لە واژۆکردنەوەدا بۆ هەموو کۆپی و ئامانجەکانە. پشتبەستنی پێویست لابردنی ناسەلامەت ڕادەگرێت. داتای ئەپ ناگۆڕدرێت.",
                         kmr: "Rakirin tenê di îmzekirina nû de li hemû kopî û armancan tê kirin. Girêdanên pêwîst rakirina neewle radiwestînin. Daneyên sepanê nayên guherandin."))
                    .font(.caption2).foregroundStyle(MirsaPalette.textSecondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .appsGlass(cornerRadius: 14)
    }
}

struct SigningCollisionError: LocalizedError, Sendable, Equatable {
    let names: [String]
    let language: AppLanguage

    init(names: [String], language: AppLanguage = AppLanguageStore.snapshot) {
        self.names = InjectionCollisionPlan.normalizedNames(names)
        self.language = language
    }

    var errorDescription: String? {
        InjectionCollisionPlan.promptMessage(names: names, language: language)
    }
}

enum InjectionCollisionPlan {
    static func normalizedNames(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for item in raw {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let clean = URL(fileURLWithPath: trimmed).lastPathComponent
            guard !clean.isEmpty, seen.insert(clean.lowercased()).inserted else { continue }
            out.append(clean)
        }
        return out
    }

    static func collidingNames(from detail: String) -> [String]? {
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("MIRSA_COLLISION:") {
            let body = String(trimmed.dropFirst("MIRSA_COLLISION:".count))
            return normalizedNames(body.split(separator: ",").map(String.init))
        }
        if trimmed.hasPrefix("Frameworks filename collision:") {
            let body = String(trimmed.dropFirst("Frameworks filename collision:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return normalizedNames([URL(fileURLWithPath: body).lastPathComponent])
        }
        if trimmed == "Existing target Frameworks filename collision" {
            return []
        }
        return nil
    }

    static func existingFrameworksEntryName(for library: ExistingProjectLibrary) -> String? {
        let raw = library.bundledPath ?? (library.owner == "Frameworks" ? library.loadPath : nil)
        guard let raw, !raw.isEmpty else { return nil }
        let parts = raw.split(separator: "/").map(String.init)
        if let idx = parts.lastIndex(where: { $0.caseInsensitiveCompare("Frameworks") == .orderedSame }), idx + 1 < parts.count {
            return parts[idx + 1]
        }
        if library.owner == "Frameworks" {
            return parts.last
        }
        return nil
    }

    static func preflightCollisions(existingLibraries: [ExistingProjectLibrary],
                                    edits: [ExistingLibraryEdit],
                                    explicitAddonURLs: [URL],
                                    builtInNames: [String]) -> [String] {
        let removedByOwner: [String: Set<String>] = Dictionary(uniqueKeysWithValues: edits.map { ($0.owner, Set($0.removed)) })
        var existingByLower: Set<String> = []
        for lib in existingLibraries {
            if removedByOwner[lib.owner]?.contains(lib.loadPath) == true { continue }
            if let entry = existingFrameworksEntryName(for: lib) {
                existingByLower.insert(entry.lowercased())
            }
        }
        var seen = Set<String>()
        var hits: [String] = []
        let candidates = explicitAddonURLs.map(\.lastPathComponent) + builtInNames
        for candidate in candidates {
            let clean = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            let key = clean.lowercased()
            guard seen.insert(key).inserted else { continue }
            if existingByLower.contains(key) { hits.append(clean) }
        }
        return hits
    }

    static func promptTitle(language: AppLanguage = AppLanguageStore.snapshot) -> String {
        switch language {
        case .english: return "Addon already in app"
        case .arabic: return "الإضافة موجودة أصلاً بالتطبيق"
        case .german: return "Addon bereits in der App"
        case .sorani: return "پێوەکراوەکە پێشتر لە ئەپەکەدایە"
        case .kurmanji: return "Pêvek jixwe di sepanê de heye"
        }
    }

    static func promptMessage(names: [String], language: AppLanguage = AppLanguageStore.snapshot) -> String {
        let clean = normalizedNames(names)
        if clean.isEmpty {
            switch language {
            case .english: return "An addon with the same filename is already in the app. Replace it with the new one?"
            case .arabic: return "في إضافة بنفس الاسم موجودة أصلاً بالتطبيق. تستبدلها بالجديدة؟"
            case .german: return "Ein Addon mit demselben Dateinamen ist bereits in der App enthalten. Durch das neue ersetzen?"
            case .sorani: return "پێوەکراوێک بە هەمان ناو پێشتر لە ئەپەکەدا هەیە. بە نوێیەکە بیگۆڕیت؟"
            case .kurmanji: return "Pêvekek bi heman navî jixwe di sepanê de heye. Bi ya nû biguherînî?"
            }
        }
        let joined = clean.joined(separator: ", ")
        switch language {
        case .english: return "“\(joined)” is already in the app. Replace it with the new one?"
        case .arabic: return "«\(joined)» موجود أصلاً بالتطبيق. استبدله بالجديد؟"
        case .german: return "„\(joined)“ ist bereits in der App enthalten. Durch die neue Datei ersetzen?"
        case .sorani: return "«\(joined)» پێشتر لە ئەپەکەدا هەیە. بە نوێیەکە بیگۆڕیت؟"
        case .kurmanji: return "«\(joined)» jixwe di sepanê de heye. Bi ya nû biguherînî?"
        }
    }

    static func replaceButtonTitle(language: AppLanguage = AppLanguageStore.snapshot) -> String {
        switch language {
        case .english: return "Replace"
        case .arabic: return "استبدال"
        case .german: return "Ersetzen"
        case .sorani: return "گۆڕین"
        case .kurmanji: return "Biguherîne"
        }
    }

    static func cancelButtonTitle(language: AppLanguage = AppLanguageStore.snapshot) -> String {
        switch language {
        case .english: return "Cancel"
        case .arabic: return "إلغاء"
        case .german: return "Abbrechen"
        case .sorani: return "هەڵوەشاندنەوە"
        case .kurmanji: return "Betal bike"
        }
    }
}
