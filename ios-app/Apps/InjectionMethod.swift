import Foundation

/// Per-component injection method. Raw values are the backend contract keys (inject_plan "method").
enum InjectionMethod: String, Codable, CaseIterable, Sendable {
    case direct, load_control, shared_library, separate_extension

    /// Short label for menus and popovers (one line, never a wrapped
    /// parenthesised sentence). Technical detail lives in `detail`.
    var title: String {
        switch self {
        case .direct: return tr("Direct", "مباشر", ckb: "ڕاستەوخۆ", kmr: "Rasterast")
        case .load_control: return "LoadControl"
        case .shared_library: return tr("Shared library", "مكتبة مشتركة", ckb: "کتێبخانەی هاوبەش", kmr: "Pirtûkxaneya parvekirî")
        case .separate_extension: return tr("Separate extension", "امتداد منفصل", ckb: "پێوەکراوی جیا", kmr: "Pêvekeya cuda")
        }
    }

    /// One short technical phrase shown after the title with an em dash, so no
    /// parentheses flip inside RTL text (e.g. «LoadControl — داخل التطبيق، arm64 فقط»).
    var detail: String {
        switch self {
        case .direct: return tr("Mach-O load command", "أمر تحميل Mach-O", ckb: "فەرمانی بارکردنی Mach-O", kmr: "Fermana barkirina Mach-O")
        case .load_control: return tr("in-app loader, arm64 only", "داخل التطبيق، arm64 فقط", ckb: "لەناو ئەپ، تەنها arm64", kmr: "di nav sepanê de, tenê arm64")
        case .shared_library: return tr("one shared dependency", "اعتمادية مشتركة وحدة", ckb: "یەک پشتبەستنی هاوبەش", kmr: "girêdaneke parvekirî")
        case .separate_extension: return tr("existing app extension", "امتداد موجود بالتطبيق", ckb: "پێوەکراوی ئەپی ئێستا", kmr: "pêveka sepanê ya heyî")
        }
    }

    /// Title plus its short detail for one-line descriptions.
    var titleWithDetail: String { title + " — " + detail }

    var explanation: String {
        switch self {
        case .direct: return tr("Adds a load command to the selected executable(s).", "بيضيف أمر تحميل للملف التنفيذي المحدد.", ckb: "فەرمانی بارکردن زیاد دەکات بۆ فایلی جێبەجێکراوی هەڵبژێردراو.", kmr: "Fermana barkirinê li pelê hilbijartî zêde dike.")
        case .load_control: return tr("Loads libraries in order through an app-owned loader in the main app or a selected extension. Thin arm64 only.", "بيحمّل المكتبات بالترتيب من التطبيق الرئيسي أو امتداد بتختاره. arm64 مفرد بس.", ckb: "کتێبخانەکان بە ڕیز لە ئەپی سەرەکی یان پێوەکراوی هەڵبژێردراو بار دەکات. تەنها arm64ی تاک.", kmr: "Pirtûkxaneyan bi rêz di sepana sereke an pêveka hilbijartî de bar dike. Tenê arm64.")
        case .shared_library: return tr("Adds a shared dependency to each selected process. Scopes are separate processes; load order across them is not guaranteed at runtime.", "بيضيف اعتمادية مشتركة لكل عملية محددة. كل عملية مستقلة وترتيب التحميل بينها مو مضمون وقت التشغيل.", ckb: "پشتبەستنێکی هاوبەش بۆ هەر پرۆسەیەکی هەڵبژێردراو زیاد دەکات. پرۆسەکان جیان و ڕیزبەندی بارکردن لە کاتی کارکردن زامن نییە.", kmr: "Girêdaneke parvekirî li her pêvajoya hilbijartî zêde dike. Pêvajo ji hev cuda ne û rêza barkirinê di dema xebatê de nayê garantîkirin.")
        case .separate_extension: return tr("Injects into existing app extension(s) you pick, optionally with the main app too. No new extension is created.", "بيحقن بامتدادات التطبيق الموجودة اللي بتختارها، وممكن مع التطبيق الرئيسي. ما بنعمل امتداد جديد.", ckb: "دەیخاتە ناو پێوەکراوە بوونەکانی ئەپ کە هەڵیدەبژێریت، دەکرێت لەگەڵ ئەپی سەرەکی. پێوەکراوی نوێ دروست ناکرێت.", kmr: "Di pêvekên heyî yên ku hilbijêrî de dixe, dikare bi sepana sereke re jî. Pêvekeke nû nayê çêkirin.")
        }
    }
}

struct InjectionTarget: Sendable, Equatable { var id: String; var kind: String; var label: String }
struct SharedCandidate: Sendable, Equatable { var id: String; var label: String; var processes: [String]
    /// Candidate identity includes its verified process pair, not just the shared binary.
    var selectionID: String {
        let data = (try? JSONEncoder().encode([id] + processes)) ?? Data()
        return data.base64EncodedString()
    }
}

/// Per-component, backend-verified capability. Missing component or missing method = disabled (fail closed).
struct ComponentCapabilities: Sendable, Equatable {
    var id: String
    var enabled: Set<InjectionMethod> = []
    var reasons: [InjectionMethod: String] = [:]
    /// Exact process/executable ids the backend probed as valid per method. No entry = no valid target.
    var eligibleTargets: [InjectionMethod: [String]] = [:]
    var sharedCandidates: [SharedCandidate] = []
    func isEnabled(_ m: InjectionMethod) -> Bool { enabled.contains(m) }
    func eligible(_ m: InjectionMethod) -> [String] { eligibleTargets[m] ?? [] }
}

/// Backend-verified capabilities. Default is EMPTY: nothing is enabled until the backend reported it for that component.
/// Global fields are informational only; gating always uses the per-component entry and never inherits from another component or the global list.
struct InjectionCapabilities: Sendable, Equatable {
    var enabled: Set<InjectionMethod> = []
    var reasons: [InjectionMethod: String] = [:]
    var targets: [InjectionTarget] = []
    var sharedCandidates: [SharedCandidate] = []
    var sharedDisabledReason: String? = nil
    var components: [String: ComponentCapabilities] = [:]

    func component(_ id: String) -> ComponentCapabilities? { components[id] }
    func isEnabled(_ m: InjectionMethod, component id: String) -> Bool { components[id]?.isEnabled(m) ?? false }
    var extensionTargets: [InjectionTarget] { targets.filter { $0.kind == "extension" } }
    var mainTarget: InjectionTarget? { targets.first { $0.kind == "main" } }
    func label(_ id: String) -> String { targets.first { $0.id == id }?.label ?? id }

    private static func candidates(_ raw: Any?) -> [SharedCandidate] {
        var out: [SharedCandidate] = []
        for c in raw as? [[String: Any]] ?? [] {
            guard let id = c["id"] as? String else { continue }
            out.append(SharedCandidate(id: id, label: c["label"] as? String ?? id, processes: c["processes"] as? [String] ?? []))
        }
        return out
    }

    /// Parses the backend injection_capabilities JSON. Unknown method ids are ignored, never enabled.
    static func parse(_ data: Data) -> InjectionCapabilities? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var caps = InjectionCapabilities()
        for t in root["targets"] as? [[String: Any]] ?? [] {
            guard let id = t["id"] as? String, let kind = t["kind"] as? String else { continue }
            caps.targets.append(InjectionTarget(id: id, kind: kind, label: t["label"] as? String ?? id))
        }
        for m in root["methods"] as? [[String: Any]] ?? [] {
            guard let raw = m["id"] as? String, let method = InjectionMethod(rawValue: raw) else { continue }
            if m["enabled"] as? Bool == true { caps.enabled.insert(method) }
            if let r = m["reason"] as? String { caps.reasons[method] = r }
        }
        caps.sharedCandidates = candidates(root["sharedCandidates"])
        caps.sharedDisabledReason = root["sharedDisabledReason"] as? String
        for c in root["components"] as? [[String: Any]] ?? [] {
            guard let id = c["id"] as? String, caps.components[id] == nil else { continue }
            var comp = ComponentCapabilities(id: id)
            for m in c["methods"] as? [[String: Any]] ?? [] {
                guard let raw = m["id"] as? String, let method = InjectionMethod(rawValue: raw) else { continue }
                if m["enabled"] as? Bool == true { comp.enabled.insert(method) }
                if let r = m["reason"] as? String { comp.reasons[method] = r }
            }
            if let el = c["eligibleTargets"] as? [String: Any] {
                for (k, v) in el { if let method = InjectionMethod(rawValue: k), let ids = v as? [String] { comp.eligibleTargets[method] = ids } }
            }
            comp.sharedCandidates = candidates(c["sharedCandidates"])
            // A method is only usable with something to select.
            if comp.sharedCandidates.isEmpty {
                comp.enabled.remove(.shared_library)
                if comp.reasons[.shared_library] == nil { comp.reasons[.shared_library] = "shared_no_common_dependency" }
            }
            if comp.eligible(.separate_extension).isEmpty {
                comp.enabled.remove(.separate_extension)
                if comp.reasons[.separate_extension] == nil { comp.reasons[.separate_extension] = "no_extensions" }
            }
            if comp.eligible(.direct).isEmpty {
                comp.enabled.remove(.direct)
                if comp.reasons[.direct] == nil { comp.reasons[.direct] = "no_eligible_targets" }
            }
            if comp.eligible(.load_control).isEmpty {
                comp.enabled.remove(.load_control)
                if comp.reasons[.load_control] == nil { comp.reasons[.load_control] = "no_eligible_targets" }
            }
            caps.components[id] = comp
        }
        return caps
    }

    /// Localized reason for a method being disabled for one component.
    func disabledReason(_ m: InjectionMethod, component id: String) -> String? {
        disabledReason(m, component: id, loading: false)
    }

    /// Localized reason for a method being disabled, accounting for in-flight target inspection.
    func disabledReason(_ m: InjectionMethod, component id: String, loading: Bool) -> String? {
        guard let comp = components[id] else {
            return loading
                ? tr("Checking app targets for this add-on…", "عم نفحص أهداف التطبيق لهالإضافة…", ckb: "ئامانجەکانی ئەپ بۆ ئەم زیادکراوە دەپشکێنرێن…", kmr: "Armancên sepanê ji bo vê pêvekê tên kontrolkirin…")
                : tr("Reload targets to check this tweak.", "أعد تحميل الأهداف لنتأكد من هالإضافة.", ckb: "ئامانجەکان دووبارە بار بکە بۆ پشکنینی ئەم زیادکراوە.", kmr: "Armancan ji nû ve bar bike da ku ev pêvek were kontrolkirin.")
        }
        if comp.isEnabled(m) { return nil }
        guard let code = comp.reasons[m] else {
            return tr("The backend did not confirm this method for this tweak.", "الباكند ما أكد هالطريقة لهالإضافة.", ckb: "باکێند ئەم ڕێگایەی بۆ ئەم زیادکراوە پشتڕاست نەکردەوە.", kmr: "Paşxanê ev rêbaz ji bo vê pêvekê piştrast nekir.")
        }
        return Self.reasonText(code)
    }

    func methodState(_ m: InjectionMethod, component id: String, loading: Bool = false) -> (enabled: Bool, disabledReason: String?) {
        if isEnabled(m, component: id) { return (true, nil) }
        return (false, disabledReason(m, component: id, loading: loading))
    }

    static func reasonText(_ code: String) -> String {
        switch code {
        case "arm64e_injection_unsupported": return tr("This app is arm64e. You can inspect it, but this injection style supports arm64 only.", "هذا التطبيق arm64e؛ فيك تفحصه، بس نمط الحقن هاد بيدعم arm64 فقط.", ckb: "ئەم ئەپە arm64eـە؛ دەتوانیت بپشکنیت، بەڵام ئەم شێوازی تێخستنە تەنها arm64 پشتگیری دەکات.", kmr: "Ev sepan arm64e ye. Tu dikarî wê kontrol bikî, lê ev şêwaza derzîkirinê tenê arm64 piştgirî dike.")
        case "no_extensions": return tr("This app has no extensions to inject into.", "هالتطبيق ما فيه امتدادات للحقن.", ckb: "ئەم ئەپە پێوەکراوی نییە بۆ تێخستن.", kmr: "Di vê sepanê de pêvek tune ne ku tê de were derzîkirin.")
        case "no_eligible_targets": return tr("No eligible target binaries were found for this add-on.", "ما لقينا أهداف صالحة لحقن هالإضافة.", ckb: "هیچ ئامانجێکی گونجاو بۆ ئەم زیادکراوە نەدۆزرایەوە.", kmr: "Ji bo vê pêvekê tu armanca guncaw nehat dîtin.")
        case "shared_unavailable", "shared_requires_main_and_extension", "shared_requires_process_targets": return tr("Needs the main app and at least one extension.", "بدها التطبيق الرئيسي وامتداد واحد على الأقل.", ckb: "ئەپی سەرەکی و لانیکەم یەک پێوەکراوی پێویستە.", kmr: "Sepana sereke û herî kêm pêvekek divê.")
        case "shared_no_common_dependency": return tr("The processes share no common bundled library.", "العمليات ما بتشترك بأي مكتبة مضمّنة.", ckb: "پرۆسەکان هیچ کتێبخانەیەکی هاوبەشیان نییە.", kmr: "Di navbera pêvajoyan de pirtûkxaneyeke hevpar tune ye.")
        case "shared_unsupported_fat_or_abi": return tr("A required binary is not a thin arm64 file.", "في ملف مطلوب مو arm64 مفرد.", ckb: "فایلێکی پێویست arm64ی تاک نییە.", kmr: "Pelekî pêwîst ne arm64ya tenê ye.")
        case "shared_dependency_cycle", "shared_graph_limit", "shared_unresolved_or_ambiguous_dependency": return tr("The dependency graph could not be verified safely.", "ما قدرنا نتحقق من رسم الاعتماديات بأمان.", ckb: "نەتوانرا گرافی پشتبەستن بە سەلامەتی بسەلمێنرێت.", kmr: "Grafika girêdanan bi ewlehî nehat verastkirin.")
        default:
            let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, trimmed.contains(" ") {
                return trimmed
            }
            return tr("The backend reports this method is unavailable for this app.", "الباكند بيقول هالطريقة مو متاحة لهالتطبيق.", ckb: "باکێند دەڵێت ئەم ڕێگایە بۆ ئەم ئەپە بەردەست نییە.", kmr: "Paşxanê dibêje ev rêbaz ji bo vê sepanê ne berdest e.")
        }
    }
}

/// A staged exact dependency identity, revalidated by Rust on the signing copy.
struct OriginalPluginReplacement: Codable, Sendable, Equatable, Identifiable {
    var owner: String
    var loadPath: String
    var bundledPath: String
    var originalSha256: String
    var sourceSha256: String
    var id: String { owner + "|" + loadPath }
}

/// One inject_plan entry. targets/sharedTarget are optional and only emitted when set.
struct InjectionPlanEntry: Codable, Sendable, Equatable {
    var id: String
    var library: String
    var target: String
    var method: InjectionMethod
    var targets: [String]? = nil
    var sharedTarget: String? = nil
    var replacement: OriginalPluginReplacement? = nil

    var json: [String: Any] {
        var d: [String: Any] = ["id": id, "library": library, "target": target, "method": method.rawValue]
        if let targets { d["targets"] = targets }
        if let sharedTarget { d["sharedTarget"] = sharedTarget }
        if let replacement {
            d["replacement"] = ["owner": replacement.owner, "loadPath": replacement.loadPath,
                                "bundledPath": replacement.bundledPath, "originalSha256": replacement.originalSha256,
                                "sourceSha256": replacement.sourceSha256]
        }
        return d
    }
}

/// App-wide preference. No stored key preserves legacy project behavior until
/// the user chooses a global style; explicit per-component choices always win.
enum InjectionDefaults {
    static let methodKey = "mirsa.signing.defaultInjectionMethod"
    static func method(defaults: UserDefaults = .standard) -> InjectionMethod? {
        guard let raw = defaults.string(forKey: methodKey) else { return nil }
        return InjectionMethod(rawValue: raw)
    }
}

enum InjectionMethodStore {
    /// Persisted method for a component. Explicit unknown values return nil (invalid, fail closed, no fallback).
    /// An absent entry dynamically inherits Settings; legacy flags apply only before a global choice.
    static func method(for id: String, methods: [String: String]?, legacyDirect: Bool?) -> InjectionMethod? {
        if let raw = methods?[id] { return InjectionMethod(rawValue: raw) }
        return defaultMethod(direct: legacyDirect)
    }

    static func defaultMethod(direct: Bool?, defaults: UserDefaults = .standard) -> InjectionMethod? {
        // An unknown saved choice is invalid, never silently downgraded.
        if defaults.object(forKey: InjectionDefaults.methodKey) != nil {
            return InjectionDefaults.method(defaults: defaults)
        }
        return direct == false ? .load_control : .direct
    }

    /// Whether a method was explicitly configured by the user for this component (vs default/legacy).
    static func isConfigured(_ id: String, methods: [String: String]?) -> Bool { methods?[id] != nil }

    /// Explicit reset only. Legacy records are never rewritten during decode/load.
    static func inherit(_ id: String, methods: inout [String: String]?,
                        targets: inout [String: String]?, processes: inout [String: [String]]?,
                        shared: inout [String: String]?) {
        methods?.removeValue(forKey: id)
        targets?.removeValue(forKey: id)
        processes?.removeValue(forKey: id)
        shared?.removeValue(forKey: id)
    }

    /// nil when the backend does not currently report the method as enabled.
    static func effective(_ m: InjectionMethod, componentID: String, caps: InjectionCapabilities) -> InjectionMethod? {
        caps.isEnabled(m, component: componentID) ? m : nil
    }

    enum PlanError: Error, Equatable { case unknownMethod(String), unsupported(InjectionMethod), missingSelection(InjectionMethod), staleTarget(String), duplicateProcess(String) }

    /// Builds one entry from stored choices, validated against THIS component's backend capabilities.
    /// Explicit choices fail closed on missing component caps, disabled method, stale target or duplicates.
    /// Unconfigured legacy defaults (direct/LoadControl on the main executable) are preserved; the backend stays authoritative at inject time.
    static func entry(id: String, library: String, tweakTarget: String?, methods: [String: String]?, legacyDirect: Bool?,
                      processTargets: [String: [String]]?, sharedTargets: [String: String]?, caps: InjectionCapabilities) throws -> InjectionPlanEntry {
        guard let m = method(for: id, methods: methods, legacyDirect: legacyDirect) else { throw PlanError.unknownMethod(methods?[id] ?? UserDefaults.standard.string(forKey: InjectionDefaults.methodKey) ?? "") }
        guard let main = caps.mainTarget?.id else { throw PlanError.unsupported(m) }
        if UserDefaults.standard.object(forKey: InjectionDefaults.methodKey) == nil && !isConfigured(id, methods: methods) && (m == .direct || m == .load_control) {
            return InjectionPlanEntry(id: id, library: library, target: tweakTarget ?? main, method: m)
        }
        guard let comp = caps.component(id), comp.isEnabled(m) else { throw PlanError.unsupported(m) }
        let eligible = Set(comp.eligible(m))
        switch m {
        case .direct:
            let t = tweakTarget ?? main
            guard eligible.contains(t) else { throw PlanError.staleTarget(t) }
            return InjectionPlanEntry(id: id, library: library, target: t, method: m)
        case .load_control:
            let t = tweakTarget ?? main
            guard eligible.contains(t) else { throw PlanError.staleTarget(t) }
            return InjectionPlanEntry(id: id, library: library, target: t, method: m)
        case .separate_extension:
            let picked = processTargets?[id] ?? []
            guard !picked.isEmpty else { throw PlanError.missingSelection(m) }
            var seen = Set<String>()
            for p in picked {
                guard seen.insert(p).inserted else { throw PlanError.duplicateProcess(p) }
                let mainAllowed = p == main && comp.eligible(.direct).contains(main)
                guard eligible.contains(p) || mainAllowed else { throw PlanError.staleTarget(p) }
            }
            guard picked.contains(where: { p in caps.targets.contains { $0.id == p && $0.kind == "extension" } }) else { throw PlanError.missingSelection(m) }
            return InjectionPlanEntry(id: id, library: library, target: picked.contains(main) ? main : picked[0], method: m, targets: picked)
        case .shared_library:
            guard let s = sharedTargets?[id] else { throw PlanError.missingSelection(m) }
            let exact = comp.sharedCandidates.filter { $0.selectionID == s }
            let legacy = comp.sharedCandidates.filter { $0.id == s }
            guard let c = exact.first ?? (legacy.count == 1 ? legacy.first : nil) else { throw PlanError.staleTarget(s) }
            var seen = Set<String>()
            for p in c.processes { guard seen.insert(p).inserted else { throw PlanError.duplicateProcess(p) } }
            guard c.processes.contains(main), c.processes.count >= 2,
                  c.processes.allSatisfy({ id in caps.targets.contains { $0.id == id && ($0.kind == "main" || $0.kind == "extension") } })
            else { throw PlanError.missingSelection(m) }
            return InjectionPlanEntry(id: id, library: library, target: main, method: m, targets: c.processes, sharedTarget: c.id)
        }
    }
}

/// Ephemeral discovery only. Invalidating this gate never mutates saved staging.
struct OriginalReplacementDiscovery: Sendable {
    struct Context: Equatable, Sendable {
        var projectID: UUID
        var revision: String
        var projectURL: URL
        var componentID: String
        var sourceURL: URL
    }
    struct Ticket: Equatable, Sendable {
        var id = UUID()
        var context: Context
    }
    struct Snapshot: Equatable, Sendable {
        var ticket: Ticket
        var projectFingerprint: String
        var sourceFingerprint: String
        var records: [OriginalPluginReplacement]
    }
    enum Invalid: Error { case changed }
    private(set) var pending: Ticket?
    private(set) var completed: Snapshot?
    mutating func invalidate() { pending = nil; completed = nil }
    mutating func begin(_ context: Context) -> Ticket {
        invalidate()
        let ticket = Ticket(context: context)
        pending = ticket
        return ticket
    }
    func accepts(_ ticket: Ticket, current: Context?) -> Bool {
        pending == ticket && current == ticket.context
    }
    @discardableResult mutating func finish(_ snapshot: Snapshot, current: Context?) -> Bool {
        guard accepts(snapshot.ticket, current: current) else { return false }
        pending = nil; completed = snapshot
        return true
    }
    func selectable(_ record: OriginalPluginReplacement, snapshot: Snapshot, current: Context?) -> Bool {
        completed == snapshot && current == snapshot.ticket.context && snapshot.records.contains(record)
    }
    /// Runs on a worker. Fingerprints bracket discovery, including same-path edits.
    static func discover(_ ticket: Ticket, hash: (URL) throws -> String,
                         scan: () throws -> [OriginalPluginReplacement]) throws -> Snapshot {
        try Task.checkCancellation()
        let project = try hash(ticket.context.projectURL)
        let source = try hash(ticket.context.sourceURL)
        try Task.checkCancellation()
        let records = try scan()
        try Task.checkCancellation()
        guard try hash(ticket.context.projectURL) == project,
              try hash(ticket.context.sourceURL) == source,
              records.allSatisfy({ $0.sourceSha256 == source }) else { throw Invalid.changed }
        return Snapshot(ticket: ticket, projectFingerprint: project, sourceFingerprint: source, records: records)
    }
    /// Selection rechecks bytes too, not just URLs or modification dates.
    static func checkSelection(_ snapshot: Snapshot, hash: (URL) throws -> String) throws {
        try Task.checkCancellation()
        guard try hash(snapshot.ticket.context.projectURL) == snapshot.projectFingerprint,
              try hash(snapshot.ticket.context.sourceURL) == snapshot.sourceFingerprint else { throw Invalid.changed }
        try Task.checkCancellation()
    }
}

// MARK: Bounded target discovery
/// One native scan process-wide. A synchronous FFI call cannot be forcibly killed:
/// Cancellation crosses the FFI boundary through a request-owned file token.
/// Timeout ends UI loading; the lease stays held only until cooperative native exit.
/// Retrying or reopening therefore cannot accumulate abandoned native workers.
@MainActor final class InjectionTargetDiscovery {
    enum Failure: Error { case timeout, draining }
    private static var lease: UUID?
    private static var onLeaseFree: [ObjectIdentifier: @MainActor () -> Void] = [:]
    private var ticket: UUID?
    private var worker: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var cancellation: InjectionScanCancellation?

    var hasActiveLease: Bool { Self.lease != nil }

    func whenLeaseAvailable(_ body: @escaping @MainActor () -> Void) {
        if Self.lease == nil { body() }
        else { Self.onLeaseFree[ObjectIdentifier(self)] = body }
    }

    func cancel() {
        ticket = nil
        Self.onLeaseFree.removeValue(forKey: ObjectIdentifier(self))
        cancellation?.cancel(); cancellation = nil
        deadline?.cancel(); deadline = nil
        worker?.cancel(); worker = nil
    }

    func start<Value: Sendable>(
        timeoutNanoseconds: UInt64 = 180_000_000_000,
        scan: @escaping @Sendable () throws -> Value,
        complete: @escaping @MainActor (Result<Value, Error>) -> Void
    ) {
        startCancellable(timeoutNanoseconds: timeoutNanoseconds, scan: { _ in try scan() }, complete: complete)
    }

    func startCancellable<Value: Sendable>(
        timeoutNanoseconds: UInt64 = 180_000_000_000,
        scan: @escaping @Sendable (URL) throws -> Value,
        complete: @escaping @MainActor (Result<Value, Error>) -> Void
    ) {
        cancel()
        guard Self.lease == nil else { complete(.failure(Failure.draining)); return }
        let id = UUID()
        ticket = id; Self.lease = id
        let token = InjectionScanCancellation()
        cancellation = token
        let native = Task.detached(priority: .userInitiated) {
            defer { token.finish() }
            try Task.checkCancellation()
            let value = try scan(token.url)
            try Task.checkCancellation()
            return value
        }
        worker = Task {
            let result = await withTaskCancellationHandler {
                await native.result
            } onCancel: { native.cancel() }
            if Self.lease == id {
                Self.lease = nil
                let waiters = Array(Self.onLeaseFree.values)
                Self.onLeaseFree.removeAll()
                waiters.forEach { $0() }
            }
            guard ticket == id, !Task.isCancelled else { return }
            ticket = nil
            cancellation = nil
            deadline?.cancel(); deadline = nil; worker = nil
            complete(result)
        }
        deadline = Task {
            do { try await Task.sleep(nanoseconds: timeoutNanoseconds) } catch { return }
            guard ticket == id else { return }
            ticket = nil
            cancellation?.cancel(); cancellation = nil
            worker?.cancel()
            deadline = nil
            complete(.failure(Failure.timeout))
        }
    }
}

/// The worker owns cleanup. Never remove a cancellation marker on timeout while
/// native code can still be reading it, and never reuse a path for a later scan.
private final class InjectionScanCancellation: @unchecked Sendable {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("mirsa-target-cancel-\(UUID().uuidString)")
    private let lock = NSLock()
    private var finished = false
    func cancel() {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        _ = FileManager.default.createFile(atPath: url.path, contents: Data())
    }
    func finish() {
        lock.lock(); defer { lock.unlock() }
        finished = true
        try? FileManager.default.removeItem(at: url)
    }
}
