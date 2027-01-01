import Foundation

// MARK: - Mirsa Real Apps: search, sort and signing-expiry buckets (pure model, Foundation only)
//
// Foundation-only so tests/AppsSearchSortTests.swift runs both hosted (MirsaTests)
// and portably (scripts/test-multitask.py). The SwiftUI side lives in
// ExpiryDashboardView.swift and AppsView.swift; the ManagedApp bridge
// (`AppsSearchable`) is there too.
//
// No date is parsed and no day count is invented here: callers pass the value of
// the existing `ManagedApp.daysLeft`, which itself calls `AppsSearchSort.daysLeft`
// below — one formula for the tile badge, the dashboard and Mirsa's own profile.

// MARK: Inputs

/// What search, sort and the expiry buckets need from an app.
protocol AppsSearchable {
    var searchName: String { get }
    var searchBundleIDs: [String] { get }
    /// Whole days left, from `AppsSearchSort.daysLeft(until:)` / `ManagedApp.daysLeft`.
    var searchDaysLeft: Int? { get }
    /// When the app was added to Mirsa (`ManagedApp.addedAt`).
    var searchAddedAt: Date { get }
}

// MARK: Sort order

/// Sort orders offered above the Real Apps grid.
enum AppsSortOrder: String, CaseIterable, Identifiable, Equatable {
    case nearestExpiry
    case name
    case recentlyAdded

    var id: String { rawValue }
}

// MARK: Signing-expiry buckets

/// Dashboard buckets, derived from `daysLeft` only.
enum SigningExpiryBucket: String, CaseIterable, Identifiable, Equatable {
    /// ≤ 3 days left (0 also covers an already-expired date: `daysLeft` clamps at 0).
    case critical
    /// 4–7 days left.
    case warning
    /// More than 7 days left.
    case ok
    /// No expiry date could be read (`daysLeft == nil`).
    case unknown

    var id: String { rawValue }
}

// MARK: Bucket labels (RTL-safe Arabic)

/// Labels for the signing-expiry bucket chips. The Arabic wording uses words,
/// never ≤ ≥ < >, because bidi rendering mirrors those symbols in RTL text
/// (≤ showed as ≥ and > as < on iPhone). English (and the German dictionary
/// keyed by the English text) keeps the compact symbols.
enum SigningExpiryBucketCopy {
    static let criticalEnglish = "≤3 days"
    static let criticalArabic = "حتى 3 أيام"
    static let warningEnglish = "≤7 days"
    static let warningArabic = "من 4 لـ 7 أيام"
    static let okEnglish = ">7 days"
    static let okArabic = "أكتر من 7 أيام"

    /// Arabic labels for the three dated buckets, in picker order.
    static let arabicLabels = [criticalArabic, warningArabic, okArabic]
}

/// How many apps, plus Mirsa itself, fall in each bucket.
struct SigningExpiryCounts: Equatable {
    var critical = 0
    var warning = 0
    var ok = 0
    var unknown = 0

    init() {}

    /// `apps` are the installed real apps; `ownDaysLeft` is Mirsa's own profile
    /// (`AppsSearchSort.daysLeft(until: store.ownExpiry)`), counted as one more entry.
    init<T: AppsSearchable>(apps: [T], ownDaysLeft: Int?) {
        for app in apps { add(AppsSearchSort.bucket(daysLeft: app.searchDaysLeft)) }
        add(AppsSearchSort.bucket(daysLeft: ownDaysLeft))
    }

    mutating func add(_ bucket: SigningExpiryBucket) {
        switch bucket {
        case .critical: critical += 1
        case .warning: warning += 1
        case .ok: ok += 1
        case .unknown: unknown += 1
        }
    }

    func count(_ bucket: SigningExpiryBucket) -> Int {
        switch bucket {
        case .critical: return critical
        case .warning: return warning
        case .ok: return ok
        case .unknown: return unknown
        }
    }

    var total: Int { critical + warning + ok + unknown }
}

// MARK: Search and sort

enum AppsSearchSort {
    // MARK: Day count (the one formula)

    /// Whole days until `expires`, rounded up and clamped at 0; nil when there is
    /// no date. The existing `ManagedApp.daysLeft` reads this, so the badge, the
    /// sort, the dashboard buckets and Mirsa's own profile always agree.
    static func daysLeft(until expires: Date?, now: Date = Date()) -> Int? {
        guard let expires else { return nil }
        return max(0, Int(ceil(expires.timeIntervalSince(now) / 86_400)))
    }

    // MARK: Buckets

    static func bucket(daysLeft: Int?) -> SigningExpiryBucket {
        guard let days = daysLeft else { return .unknown }
        if days <= 3 { return .critical }
        if days <= 7 { return .warning }
        return .ok
    }

    static func counts<T: AppsSearchable>(apps: [T], ownDaysLeft: Int?) -> SigningExpiryCounts {
        SigningExpiryCounts(apps: apps, ownDaysLeft: ownDaysLeft)
    }

    /// Mirsa's own bucket from the same `daysLeft` formula, so the "Mirsa
    /// itself" row uses the unified ≤3d / ≤7d / >7d / unknown thresholds
    /// instead of the 48-hour `renewalLabel`.
    static func ownBucket(ownExpiry: Date?, now: Date = Date()) -> SigningExpiryBucket {
        bucket(daysLeft: daysLeft(until: ownExpiry, now: now))
    }

    /// True when the selected bucket has no visible app in it and Mirsa itself
    /// is the one entry in that bucket. Callers pass the visible apps only
    /// (`hiddenStore.visible(...)`), so hidden apps never affect the result.
    static func onlyMirsaInGroup<T: AppsSearchable>(
        visibleApps: [T], ownDaysLeft: Int?, selectedBucket: SigningExpiryBucket?
    ) -> Bool {
        guard let selectedBucket else { return false }
        guard bucket(daysLeft: ownDaysLeft) == selectedBucket else { return false }
        return !visibleApps.contains { bucket(daysLeft: $0.searchDaysLeft) == selectedBucket }
    }

    // MARK: Search

    /// Trimmed, lower-cased text with tatweel and harakat removed and the Arabic
    /// letter variants folded: أ إ آ ٱ → ا, ة → ه, ى → ي. Bundle IDs are ASCII, so
    /// the same normalisation simply lower-cases them.
    static func normalize(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var out = ""
        out.reserveCapacity(trimmed.count)
        for scalar in trimmed.unicodeScalars {
            switch scalar.value {
            case 0x0640, 0x064B...0x065F, 0x0670:                  // ـ tatweel, harakat, dagger alef
                continue
            case 0x0622, 0x0623, 0x0625, 0x0671:                  // آ أ إ ٱ
                out.append("ا")
            case 0x0629:                                          // ة
                out.append("ه")
            case 0x0649:                                          // ى
                out.append("ي")
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// True when the app's name or any of its bundle IDs contains the normalised query.
    static func matches<T: AppsSearchable>(_ app: T, normalizedQuery: String) -> Bool {
        guard !normalizedQuery.isEmpty else { return true }
        if normalize(app.searchName).contains(normalizedQuery) { return true }
        return app.searchBundleIDs.contains { normalize($0).contains(normalizedQuery) }
    }

    /// Live search filter. An empty or whitespace-only query returns the list untouched.
    static func filter<T: AppsSearchable>(_ apps: [T], query: String) -> [T] {
        let normalizedQuery = normalize(query)
        guard !normalizedQuery.isEmpty else { return apps }
        return apps.filter { matches($0, normalizedQuery: normalizedQuery) }
    }

    // MARK: Sort

    static func sorted<T: AppsSearchable>(_ apps: [T], by order: AppsSortOrder) -> [T] {
        switch order {
        case .nearestExpiry:
            return apps.sorted { a, b in
                switch (a.searchDaysLeft, b.searchDaysLeft) {
                case let (x?, y?) where x != y:
                    return x < y
                case (.some, nil):
                    return true
                case (nil, .some):
                    return false
                default:
                    return nameOrder(a, b)
                }
            }
        case .name:
            return apps.sorted(by: nameOrder)
        case .recentlyAdded:
            return apps.sorted { a, b in
                if a.searchAddedAt != b.searchAddedAt { return a.searchAddedAt > b.searchAddedAt }
                return nameOrder(a, b)
            }
        }
    }

    /// Case-insensitive name, then bundle ID, so equal names keep a stable order.
    private static func nameOrder<T: AppsSearchable>(_ a: T, _ b: T) -> Bool {
        let byName = a.searchName.localizedCaseInsensitiveCompare(b.searchName)
        if byName != .orderedSame { return byName == .orderedAscending }
        let idA = a.searchBundleIDs.first ?? ""
        let idB = b.searchBundleIDs.first ?? ""
        return idA.localizedCaseInsensitiveCompare(idB) == .orderedAscending
    }
}

// MARK: Day-count copy (count-aware plurals)

/// Pluralized "days left" text. English/German singular and plural are chosen
/// by `latin`; Arabic uses the standard zero/one/two/few/many/other forms
/// (1 → يوم واحد, 2 → يومين, 3–10 → أيام, 11+ → يوم) so the dashboard never
/// shows "باقي 2 يوم" or "باقي 5 يوم".
enum SigningExpiryDaysText {
    enum ArabicCategory: Equatable { case zero, one, two, few, many, other }

    /// Arabic plural category for a day count: 0, 1, 2, 3–10 (few),
    /// 11–99 (many), otherwise other (matches `MirsaTr.category`).
    static func arabicCategory(_ days: Int) -> ArabicCategory {
        let n = abs(days)
        if n == 0 { return .zero }
        if n == 1 { return .one }
        if n == 2 { return .two }
        let mod = n % 100
        if (3...10).contains(mod) { return .few }
        if (11...99).contains(mod) { return .many }
        return .other
    }

    /// Arabic "days left": 1 → باقي يوم واحد، 2 → باقي يومين، 3–10 → باقي N أيام، 11+ → باقي N يوم.
    static func arabic(_ days: Int) -> String {
        let n = abs(days)
        switch arabicCategory(n) {
        case .zero: return "باقي 0 يوم"
        case .one: return "باقي يوم واحد"
        case .two: return "باقي يومين"
        case .few: return "باقي \(n) أيام"
        case .many, .other: return "باقي \(n) يوم"
        }
    }

    /// English/German: one-day key ("1 day left" / "1 Tag übrig") or the
    /// `%d days left` format ("2 days left" / "noch 2 Tage").
    static func latin(_ days: Int, singular: String, pluralFormat: String) -> String {
        let n = abs(days)
        if n == 1 { return singular }
        return String(format: pluralFormat, locale: Locale(identifier: "en_US_POSIX"), arguments: [n])
    }
}

// MARK: Shared renewal state

/// The renewal state code for one expiry date, shared by the Mirsa AI
/// `listContainers` payload (`renewal`). The dashboard's "Mirsa itself" row
/// uses `AppsSearchSort.ownBucket` for its tone and only reads this for "expired".
enum SigningExpiryStatus {
    /// "unknown" (no date) · "expired" · "expiring_soon" (≤ 48 h) · "ok".
    static func renewalLabel(expires: Date?, now: Date = Date()) -> String {
        guard let expires else { return "unknown" }
        let seconds = expires.timeIntervalSince(now)
        if seconds <= 0 { return "expired" }
        if seconds <= 48 * 3600 { return "expiring_soon" }
        return "ok"
    }
}
