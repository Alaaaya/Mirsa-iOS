#!/usr/bin/env python3
"""Compile and exercise the production planner, then verify its native integration."""
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
swiftc = os.environ.get("SWIFTC", "swiftc")
with tempfile.TemporaryDirectory(prefix="mirsa-slots-") as tmp:
    binary = str(Path(tmp) / "checks")
    subprocess.run([swiftc, "-swift-version", "5", str(root / "ios-app/Apps/AppIDSlotPlan.swift"),
                    str(root / "scripts/test-app-id-slot-plan.swift"), "-o", binary], check=True)
    subprocess.run([binary], check=True)
    subprocess.run([swiftc, "-frontend", "-parse", *[str(root / p) for p in [
        "ios-app/Apps/AppIDSlotPlannerView.swift", "ios-app/Apps/AppsView.swift", "ios-app/Apps/AppsStore.swift"]]], check=True)

store = (root / "ios-app/Apps/AppsStore.swift").read_text()
refresh = store.split("func refreshAppIDPlan()", 1)[1].split("func signOut()", 1)[0]
# Execute the exact production refresh method against a controllable native boundary.
account_type = store.split("struct AccountState:", 1)[1].split("@MainActor", 1)[0]
method = "func refreshAppIDPlan()" + refresh
harness = r'''
import Foundation
ACCOUNT_TYPE
enum SideloadService {
    static var response: [String: Any] = [:]
    static var started: DispatchSemaphore?
    static var release: DispatchSemaphore?
    static func accountInfo() throws -> [String: Any] {
        let value = response
        started?.signal()
        release?.wait()
        return value
    }
}
@MainActor final class Store {
    var accountGeneration = UUID()
    var account: AccountState?
    var savedEmail = "a@example.invalid"
    static func canonicalDeveloperEmail(_ email: String) -> String { email.lowercased() }
    func ensureSession() async -> Bool { true }
    func ownsAccountRequest(_ generation: UUID, email: String) -> Bool {
        generation == accountGeneration && email.lowercased() == savedEmail.lowercased()
    }
    METHOD
}
@main struct Runner {
    @MainActor static func main() async {
        func response(_ email: String = "a@example.invalid", _ team: String = "TEAM_A") -> [String: Any] {
            ["email": email, "team_id": team, "app_ids_available": 7, "app_ids_max": 10, "app_ids": [[String: Any]]()]
        }
        func seed(_ store: Store) { store.account = AccountState(email: "a@example.invalid", teamID: "TEAM_A") }
        let store = Store()
        seed(store)
        SideloadService.response = response()
        let success = await store.refreshAppIDPlan()
        precondition(success && store.account?.appIDSlotPlan?.available == 7)
        for bad in [response("other@example.invalid"), response("a@example.invalid", "TEAM_B")] {
            SideloadService.response = bad
            let previous = store.account
            let accepted = await store.refreshAppIDPlan()
            precondition(!accepted && store.account == previous)
        }
        for action in 0..<3 {
            seed(store)
            SideloadService.response = response()
            let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
            SideloadService.started = started; SideloadService.release = release
            let job = Task { await store.refreshAppIDPlan() }
            await Task.detached { started.wait() }.value
            switch action {
            case 0: store.accountGeneration = UUID(); store.account = nil
            case 1: store.accountGeneration = UUID(); store.savedEmail = "b@example.invalid"; store.account = AccountState(email: "b@example.invalid", teamID: "TEAM_B")
            default: store.account = AccountState(email: "a@example.invalid", teamID: "TEAM_B")
            }
            let current = store.account
            release.signal()
            let accepted = await job.value
            precondition(!accepted && store.account == current)
            SideloadService.started = nil; SideloadService.release = nil
            store.savedEmail = "a@example.invalid"
        }
        store.account = nil
        let signedOut = await store.refreshAppIDPlan()
        precondition(!signedOut)
        print("PASS production async quota refresh success, wrong email/team, sign-out, account switch and team switch races")
    }
}
'''.replace("ACCOUNT_TYPE", "struct AccountState:" + account_type).replace("METHOD", method)
with tempfile.TemporaryDirectory(prefix="mirsa-slot-races-") as tmp:
    source = Path(tmp) / "runner.swift"
    source.write_text(harness)
    binary = str(Path(tmp) / "races")
    subprocess.run([swiftc, "-swift-version", "5", str(root / "ios-app/Apps/AppIDSlotPlan.swift"), str(source), "-o", binary], check=True)
    subprocess.run([binary], check=True, timeout=30)
assert "ownsAccountRequest(generation, email: email)" in refresh
assert 'response["team_id"] as? String == team' in refresh
assert "Self.canonicalDeveloperEmail(remoteEmail)" in refresh
assert "current.appIDSlotPlan = plan" in refresh
assert "resignContainer" not in refresh and "register" not in refresh and "add_app_id" not in refresh
assert "a.appIDSlotPlan = plan" in store
account = store.split("struct AccountState:", 1)[1].split("@MainActor", 1)[0]
assert "var appIDSlotPlan: AppIDSlotPlan?" in account
signout = store.split("func signOut()", 1)[1].split("lazy var ownTeamID", 1)[0]
assert "account = nil" in signout and "accountGeneration = UUID()" in signout
view = (root / "ios-app/Apps/AppIDSlotPlannerView.swift").read_text()
assert "await store.refreshAppIDPlan()" in view and "await store.refreshAccount()" not in view
assert ".rightToLeft" in view and "appsGlass" in view and "Last checked" in view
assert "not guaranteed quota-reset dates" in view and "not a live balance" in view
assert "Expiration not provided" in view and "Weekly App IDs" in view
assert "ForEach(0..<7" in view and "Registered IDs are unknown" in view
routes = (root / "ios-app/Apps/AppsView.swift").read_text()
assert routes.count("AppIDSlotPlannerView(store: store)") == 2
assert routes.index("plan.nearLimit", routes.index("struct InstallChoiceSheet")) < routes.index("optionCard(selected: true", routes.index("struct InstallChoiceSheet"))
# Verify the actual signer remains reuse-first and rechecks all extensions against the live API.
signer = (root / "rust-core/vendor/isideload/src/sideload/application.rs").read_text().split("pub async fn register_app_ids", 1)[1].split("pub async fn apply_special_app_behavior", 1)[0]
assert signer.index(".list_app_ids(team, None)") < signer.index("let app_ids_to_register") < signer.index("dev_session.add_app_id")
assert "app_id.identifier == bundle_id" in signer and "bundles_with_app_id.extend(extension_refs)" in signer
assert "app_ids_to_register.len() > available.try_into()?" in signer
assert "delete_app_id" not in signer
print("PASS native routes, RTL/glass, freshness, account isolation and live reuse-first signer integration")
