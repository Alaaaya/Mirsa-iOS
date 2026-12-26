#!/usr/bin/env python3
"""Linux source gate for the Mirsa AI owner-admin feature.

Checks what a Linux box can verify without an Xcode toolchain:
* the new owner-admin code is wired in and syntax-balanced;
* the regular-user Mirsa AI screen has no admin / audit / disconnect controls;
* owner UI is gated on server-verified role AND Face ID (in that order);
* the client never trusts client-supplied role hints;
* every tr5() string in the touched UI files carries all five languages;
* the backend relay keeps constant-time auth and fail-closed owner derivation.

Run:  python3 scripts/tests/test_mirsa_ai_owner_admin_source.py
"""

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
APPS = ROOT / "ios-app/Apps"
AI = APPS / "MirsaAI"
FORGE = APPS / "ForgeChat.swift"
CONTROLLER = AI / "MirsaAIController.swift"
OWNER = AI / "MirsaAIOwnerAdmin.swift"
SHEET = AI / "MirsaAIChatSupportViews.swift"
MEMBER = AI / "MirsaAIMemberStore.swift"
BACKEND = ROOT / "backend/mirsa-ai-relay"
TESTS = ROOT / "tests/MirsaAIOwnerAdminTests.swift"

fail = []


def check(condition, message):
    if not condition:
        fail.append(message)


def read(path):
    check(path.is_file(), "missing file: %s" % path.relative_to(ROOT))
    return path.read_text() if path.is_file() else ""


def balanced(name, text):
    check(not re.search(r"^(<<<<<<<|=======|>>>>>>>)", text, re.M), "conflict marker in %s" % name)
    for a, b in (("{}", "()"), ("(", ")"), ("[", "]")):
        pass
    for a, b in (("{", "}"), ("(", ")"), ("[", "]")):
        check(text.count(a) == text.count(b), "unbalanced %s%s in %s (%d/%d)" % (a, b, name, text.count(a), text.count(b)))


def main():
    forge = read(FORGE)
    controller = read(CONTROLLER)
    owner = read(OWNER)
    sheet = read(SHEET)
    member = read(MEMBER)
    backend = read(BACKEND / "relay.py")
    backend_tests = read(BACKEND / "test_relay.py")
    tests = read(TESTS)

    for name, text in (("ForgeChat.swift", forge), ("MirsaAIController.swift", controller),
                       ("MirsaAIOwnerAdmin.swift", owner), ("MirsaAIChatSupportViews.swift", sheet),
                       ("MirsaAIMemberStore.swift", member),
                       ("tests/MirsaAIOwnerAdminTests.swift", tests)):
        check(len(text) > 0, "empty file %s" % name)
        balanced(name, text)

    # --- Regular user surface: strictly chat input + replies -------------
    for forbidden_text in ("Disconnect this device", "فصل هذا الجهاز", "disconnectThisDevice("):
        check(forbidden_text not in forge, "regular-user screen must not expose %r" % forbidden_text)
        check(forbidden_text not in sheet, "sheet must not expose %r" % forbidden_text)
    audit_button_at = forge.find("private var mirsaAuditLogButton")
    check(audit_button_at >= 0, "mirsaAuditLogButton vanished")
    if audit_button_at >= 0:
        button_block = forge[audit_button_at:audit_button_at + 700]
        check("if mirsaAI.canShowAdminUI {" in button_block,
              "audit/owner button must be wrapped in `if mirsaAI.canShowAdminUI`")
    check("showMirsaAIAudit = true" in forge and "verifyOwnerAccessWithBiometrics()" in forge,
          "owner sheet must open only through verifyOwnerAccessWithBiometrics()")
    open_at = forge.find("private func openOwnerControls")
    check(open_at >= 0 and "verifyOwnerAccessWithBiometrics()" in forge[open_at:open_at + 300],
          "openOwnerControls must call verifyOwnerAccessWithBiometrics()")
    check("refreshServerSession()" in forge, "ForgeChat must refresh the server session on open")
    check("onChange(of: mirsaAI.adminSheetUnlocked)" in forge, "sheet must dismiss on admin lock")
    check("onChange(of: mirsaAI.canShowAdminUI)" in forge, "sheet must dismiss on admin demotion")

    # --- Server-verified role, fail-closed default ------------------------
    check("@Published private(set) var serverRole: MirsaAIServerRole = .unknown" in controller,
          "serverRole must default to .unknown")
    check("var canShowAdminUI: Bool { serverRole == .owner && serverCanAccessAdmin }" in controller,
          "canShowAdminUI must depend only on server-verified owner + canAccessAdmin")
    check("var canRunTools: Bool { serverRole == .owner && serverCanRunTools }" in controller,
          "canRunTools must depend only on server-verified owner + canRunTools")
    check("serverCanAccessAdmin = session.role == .owner && session.canAccessAdmin" in controller,
          "applyServerSession must clamp canAccessAdmin to role == .owner")
    check("serverCanRunTools = session.role == .owner && session.canRunTools" in controller,
          "applyServerSession must clamp canRunTools to role == .owner")
    gate_at = controller.find("func verifyOwnerAccessWithBiometrics() async -> Bool")
    check(gate_at >= 0, "verifyOwnerAccessWithBiometrics missing")
    if gate_at >= 0:
        gate_body = controller[gate_at:gate_at + 2200]
        refresh_at = gate_body.find("await refreshServerSession()")
        biometric_at = gate_body.find("await biometric.authenticate(reason: reason)")
        check(refresh_at >= 0 and biometric_at >= 0 and refresh_at < biometric_at,
              "owner gate must verify the server BEFORE Face ID")
        check("guard canShowAdminUI else" in gate_body, "owner gate must fail closed when not owner")
    check("func handleAdminFailure(" in controller and "serverCanAccessAdmin = false" in controller,
          "401/403 handler must clear admin access")
    check("adminSheetUnlocked = false" in controller, "401/403 handler must close the owner sheet")
    check("adminNotice = error.localizedDescription" in controller, "401/403 handler must record a local notice")
    for spoof in ("X-Role", "isOwner"):
        check(spoof not in owner and spoof not in controller,
              "client must not read spoofable role hint %r" % spoof)
    check("case 401: throw MirsaAIServerError.unauthorized" in owner and
          "case 403: throw MirsaAIServerError.forbidden" in owner,
          "HTTP client must map 401/403 to authorization errors")
    check("let serverConfirmsOwner = role == .owner" in owner and
          "canAccessAdmin: serverConfirmsOwner && ((json[\"canAccessAdmin\"] as? Bool) ?? false)" in owner,
          "session parsing must clamp canAccessAdmin to server role owner")
    check("com.alaa.mirsa.ai.device" in owner and "kSecAttrAccessibleWhenUnlockedThisDeviceOnly" in owner,
          "device credential must live in this-device-only Keychain")
    check("UserDefaults" not in owner, "device credential file must not use UserDefaults")

    # --- Owner sheet: admin + audit tabs and required controls ------------
    for needle in ("Picker(\"\", selection: $tab)", "Validate & Save", "Kill Switch", "Create token",
                   "Run Ping", "Execute tool", "Server audit", "On this device",
                   "controller.canShowAdminUI", "mirsa-owner-locked",
                   "controller.refreshAdminData()", "controller.setRelayURL(",
                   "controller.revokeServerToken(", "runOwnerServerPing()", "runRelayPingTest()"):
        check(needle in sheet, "owner sheet missing %r" % needle)
    check("adminSheetUnlocked" in sheet and "dismiss()" in sheet, "owner sheet must dismiss when locked")

    # --- Localization: every tr5() call has all five languages -----------
    for name, text in (("MirsaAIChatSupportViews.swift", sheet), ("MirsaAIOwnerAdmin.swift", owner),
                       ("MirsaAIController.swift", controller)):
        n = len(re.findall(r"\btr5\(", text))
        for label in ("de:", "ckb:", "kmr:"):
            m = len(re.findall(r"\b" + re.escape(label), text))
            check(n > 0 and m == n, "%s: %d tr5() vs %d %s" % (name, n, m, label))

    # --- Backend relay invariants ------------------------------------------
    for needle in ("hmac.compare_digest", "def role_for", "if not self.owner_configured():\n            return \"user\"",
                   "/v1/mirsa-ai/session", "/v1/mirsa-ai/chat", "/v1/mirsa-ai/device/disconnect",
                   'rest == "/config"', 'rest == "/tokens"', 'rest == "/audit"', 'rest == "/ping"',
                   '/tools/execute', '/tokens/',
                   "-32003", "WS_PATH", "owner only", "401", "403"):
        check(needle in backend, "relay.py missing %r" % needle)
    check("if principal.role != \"owner\":" in backend, "admin routes must check owner role server-side")
    for scenario in ("test_unauthenticated_requests_receive_401", "test_regular_user_session_and_chat",
                     "test_regular_user_disconnect_only_own_device_and_global_config_unchanged",
                     "test_regular_user_cannot_call_any_admin_route_even_spoofed",
                     "test_unset_owner_env_fails_closed_for_everyone",
                     "test_owner_admin_flow_ping_tools_and_token_revocation",
                     "test_websocket_rpc_role_checked_on_every_frame"):
        check(scenario in backend_tests, "backend tests missing %s" % scenario)

    # --- XCTest coverage of required client scenarios ----------------------
    for scenario in ("testFailClosedDefaultUnknownRoleHidesAdminUI",
                     "testNonOwnerResponseKeepsAdminUIHiddenEvenIfFlagsAreSpoofed",
                     "testForbiddenAdminCallDemotesRoleClosesSheetAndRecordsNotice",
                     "testOwnerGateRequiresServerVerificationThenFaceID",
                     "testFaceIDFailureKeepsOwnerSheetLocked",
                     "testDisconnectThisDeviceDoesNotTouchGlobalConfigOrKillSwitch",
                     "testDeviceCredentialIsNotPersistedInUserDefaults",
                     "testRefreshServerSessionPromotesOnlyWhenServerSaysOwner"):
        check("func %s(" % scenario in tests, "XCTest missing %s" % scenario)

    if fail:
        print("FAIL")
        for item in fail:
            print(" -", item)
        return 1
    print("PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
