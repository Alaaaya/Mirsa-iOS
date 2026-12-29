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

// MARK: Shared renewal state

/// The renewal state code for one expiry date, shared by the Mirsa AI
/// `listContainers` payload (`renewal`) and the signing-expiry dashboard.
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
