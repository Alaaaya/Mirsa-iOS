import Foundation

@main
struct AppIDSlotPlanChecks {
    static func main() {
        var checks = 0
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
            precondition(condition(), message)
            checks += 1
        }
        let epoch = Date(timeIntervalSince1970: 1_800_000_000)
        let rows: [[String: Any]] = [
            ["identifier": "com.test.main", "name": "Main", "expires": epoch.timeIntervalSince1970],
            ["identifier": "com.test.extension", "name": "Extension", "expires": NSNull()],
            ["identifier": "com.test.main", "name": "Duplicate"],
            ["identifier": "com.test.next", "name": "Next", "expires": epoch.addingTimeInterval(86_400).timeIntervalSince1970],
            ["identifier": "com.test.invalidExpiry", "name": "Invalid", "expires": -1]
        ]
        let plan = AppIDSlotPlan(response: ["app_ids_available": 7, "app_ids_max": 10, "app_ids": rows], fetchedAt: epoch)
        expect(plan.available == 7 && plan.maximum == 10 && plan.used == 3, "Use Apple's quota, not registry count")
        expect(plan.fetchedAt == epoch, "Record the real fetch time")
        expect(plan.registered.count == 4 && plan.inventoryKnown, "Deduplicate registry")
        expect(plan.registered.first { $0.identifier == "com.test.main" }?.expires == epoch, "Preserve API expiry")
        expect(plan.registered.first { $0.identifier == "com.test.extension" }?.expires == nil, "Do not invent expiry")
        expect(plan.registered.first { $0.identifier == "com.test.invalidExpiry" }?.expires == nil, "Reject invalid expiry")
        let projected = plan.project(["com.test.main", "com.test.extension", " com.test.new ", "com.test.new", "\n"])!
        expect(projected.reused == ["com.test.extension", "com.test.main"], "Reuse exact registered IDs")
        expect(projected.new == ["com.test.new"] && projected.remaining == 6, "Count unique new IDs only")
        expect(!projected.exceedsLimit, "Within quota")
        expect(plan.project([])?.remaining == 7, "Empty plan doesn't use slots")
        expect(plan.project(["COM.TEST.MAIN"])?.new == ["COM.TEST.MAIN"], "No unproven case-folded reuse")
        let expirations = plan.expiring(in: DateInterval(start: epoch, end: epoch.addingTimeInterval(86_400)))
        expect(expirations.map(\.identifier) == ["com.test.main"], "Half-open expiry windows avoid double-counting")
        expect(plan.available == 7, "Expiry must not credit weekly balance")
        let emptyRegistry = AppIDSlotPlan(response: ["app_ids_available": 7, "app_ids_max": 10, "app_ids": [[String: Any]]()])
        expect(emptyRegistry.used == 3, "Deleting entries never credits weekly usage")
        expect(emptyRegistry.inventoryKnown && emptyRegistry.project(["com.test.main"])?.new.count == 1, "Known empty registry is different from missing")
        let zero = AppIDSlotPlan(response: ["app_ids_available": 0, "app_ids_max": 10, "app_ids": rows])
        expect(zero.nearLimit && zero.project(["com.test.new"])!.exceedsLimit, "Warn before exceeding zero remaining")
        expect(zero.project(["com.test.main"])?.remaining == 0 && zero.project(["com.test.main"])?.exceedsLimit == false, "Full quota still allows reuse")
        for remaining in [1, 2] {
            expect(AppIDSlotPlan(response: ["app_ids_available": remaining, "app_ids_max": 10]).nearLimit, "Warn near limit")
        }
        expect(!plan.nearLimit, "No spurious low-quota warning")
        for response: [String: Any] in [
            [:], ["app_ids_max": 10], ["app_ids_available": 5],
            ["app_ids_available": -1, "app_ids_max": 10],
            ["app_ids_available": 11, "app_ids_max": 10],
            ["app_ids_available": 0, "app_ids_max": 0],
            ["app_ids_available": true, "app_ids_max": 10],
            ["app_ids_available": 1.5, "app_ids_max": 10],
            ["app_ids_available": "7", "app_ids_max": 10]
        ] {
            let unknown = AppIDSlotPlan(response: response)
            expect(unknown.available == nil && unknown.maximum == nil && unknown.used == nil && !unknown.nearLimit, "Unknown or invalid must stay unknown")
        }
        let nonstandard = AppIDSlotPlan(response: ["app_ids_available": 90, "app_ids_max": 100])
        expect(nonstandard.maximum == 100 && nonstandard.used == 10, "Never force a ten-slot limit on a different team")
        let unknownInventory = AppIDSlotPlan(response: ["app_ids_available": 7, "app_ids_max": 10])
        expect(!unknownInventory.inventoryKnown && unknownInventory.project(["com.test.main"]) == nil, "Missing registry cannot prove new or reusable IDs")
        let invalidInventory = AppIDSlotPlan(response: ["app_ids": [["name": "Missing identifier"]]])
        expect(!invalidInventory.inventoryKnown && invalidInventory.project(["com.test.main"]) == nil, "Incomplete registry cannot prove reuse")
        let unknownQuota = AppIDSlotPlan(response: ["app_ids": rows])
        expect(unknownQuota.project(["com.test.main"])?.reused == ["com.test.main"] && unknownQuota.project(["com.test.main"])?.remaining == nil, "Reuse can be known while quota remains unknown")
        let json = try! JSONSerialization.jsonObject(with: Data("{\"app_ids_available\":true,\"app_ids_max\":10}".utf8)) as! [String: Any]
        expect(AppIDSlotPlan(response: json).available == nil, "Reject JSON booleans as usage")
        print("PASS \(checks) production App ID slot planner checks")
    }
}
