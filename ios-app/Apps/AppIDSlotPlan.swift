import Foundation
import CoreFoundation

/// A read-only snapshot from the developer API, scoped to AccountState's team.
/// Registered IDs are not a count of weekly creations. Deleting one is not a quota credit.
struct AppIDSlotPlan: Equatable {
    struct RegisteredID: Equatable, Identifiable {
        var identifier: String
        var name: String
        var expires: Date?
        var id: String { identifier }
    }

    var registered: [RegisteredID]
    var inventoryKnown: Bool
    var available: Int?
    var maximum: Int?
    var fetchedAt: Date

    init(response: [String: Any], fetchedAt: Date = Date()) {
        self.fetchedAt = fetchedAt
        let rows = response["app_ids"] as? [[String: Any]]
        inventoryKnown = rows?.allSatisfy { ($0["identifier"] as? String)?.isEmpty == false } == true
        // Reject invalid/partial quota data rather than substituting the usual ten.
        if let remaining = Self.quotaInteger(response["app_ids_available"]),
           let limit = Self.quotaInteger(response["app_ids_max"]),
           remaining >= 0, limit > 0, remaining <= limit {
            available = remaining
            maximum = limit
        }
        var seen = Set<String>()
        registered = (rows ?? []).compactMap { row in
            guard let identifier = row["identifier"] as? String, !identifier.isEmpty,
                  seen.insert(identifier).inserted else { return nil }
            let expiration = (row["expires"] as? Double).flatMap { seconds -> Date? in
                seconds.isFinite && seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
            }
            return RegisteredID(identifier: identifier, name: row["name"] as? String ?? "", expires: expiration)
        }.sorted { $0.identifier < $1.identifier }
    }

    private static func quotaInteger(_ raw: Any?) -> Int? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number as? Int
    }

    var used: Int? {
        guard let maximum, let available else { return nil }
        return maximum - available
    }
    var nearLimit: Bool { available.map { $0 <= 2 } ?? false }

    struct Projection: Equatable {
        var reused: [String]
        var new: [String]
        var remaining: Int?
        var exceedsLimit: Bool { remaining.map { $0 < 0 } ?? false }
    }

    /// Exact bundle identifiers only, matching the signer's reuse-first policy.
    /// This is a projection, not a reservation or authorization to sign.
    func project(_ identifiers: [String]) -> Projection? {
        guard inventoryKnown else { return nil }
        let requested = Set(identifiers.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        let existing = Set(registered.map(\.identifier))
        let new = requested.subtracting(existing).sorted()
        return Projection(reused: requested.intersection(existing).sorted(), new: new,
                          remaining: available.map { $0 - new.count })
    }

    /// Apple supplies per-ID expiration, not a guaranteed weekly reset timestamp.
    func expiring(in interval: DateInterval) -> [RegisteredID] {
        registered.filter { entry in
            entry.expires.map { $0 >= interval.start && $0 < interval.end } ?? false
        }.sorted { $0.expires! < $1.expires! }
    }
}
