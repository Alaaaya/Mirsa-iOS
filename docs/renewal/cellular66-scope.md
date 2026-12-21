# Mirsa-only cellular profile renewal

The cellular change applies only to installed Mirsa renewing itself with no
supplied source, outside setup and own-certificate mode. Full Apple ID installs,
supplied updates and setup still resolve the active Wi-Fi path and fail closed
on cellular or an unknown path. Certificate OTA keeps its separate route.

The Swift prerequisite still requires a tunnel route and pairing file. These
are not authentication evidence. The existing Rust selfRenew54/selfRenew60
pipeline authenticates the paired device, runs its existing identity preflight
and submits profiles through misagent. No Rust authorization or trust gate was
relaxed, and no general profile eligibility was added.

General installed-app renewal is unresolved. renewCurrent still calls
installAsReal. Its current paired Lookup identity model projects application ID,
team, keychain groups and application groups. That match is not a complete
entitlement, installed signing certificate or recursive installed-code baseline.
A local original IPA does not establish what is installed. Mirsa's executing
bundle recovery cannot be used to read another app's sandbox. A safe general
profile-only route requires trusted complete installed bundle/nested inventory,
ALL installed signed entitlements and the existing signing certificate, checked
against each newly authorized profile for the exact paired device/team.
Those observations are not available in this implementation.

In particular, LiquidGlass is not fixed by this change. A Wi-Fi gate failure
does not establish that its entitlements changed or that reinstall is needed.
Expiry alone is not a reinstall reason. Unknown evidence must remain unknown,
not become an eligibility decision or a fabricated full-install-needed reason.
The Mirsa-only self_renew_profiles restriction remains intact.
native_exact_refresh remains a non-installable candidate with
installation_allowed false.

Validation compiles production Swift, not a reimplementation of its policy.
test-cellular-self-renew66.py extracts the complete realAppNetworkReady method
and the exact installSelf scope predicate, executing 483 cases across five
languages. test-self-renew66-entry.py compiles the COMPLETE installSelf method
alongside that network gate, using boundary doubles for platform APIs/bridge.
Its 23 cases exercise foreground and accepted-return self renewal on cellular,
unknown and Wi-Fi paths, real temporary file copy/metadata handling, selected
bridge intents and profile result, missing route/pairing/session, operation and
signing failures, the actual retained retry callback, full update/setup Wi-Fi
gates, and independent OTA routing. No physical-device or Apple trust claim.

test-self-renew65.py also compiles production profile receipt/result handling;
test-renewal50-runtime.py compiles the production renewal coordinator. Rust
portable production setup/identity/profile planner tests and update profile
routing tests remain separate. Full iOS app compilation and simulator tests
must pass in the exact-source CI before artifact verification.


## Initial simulator tap correction

Run 50722991634 failed at RuntimeTranslate25UITests line 134 on the first
state-change assertion, before any persistence/relaunch question. Its exported
runtime-translate-hint-initial screenshot (3F5A7821-B653-49AC-A84F-2D5E5218817A)
shows the native switch track ending near x341 points on a 402-point display.
The synthesized event (01091C07-1CCA-4EAE-8A20-2A10555CA065) records the old
normalized 0.93 row tap at x346.52667739868167, y477. The accessibility row
includes trailing padding and spans x34.67 to x370. Thus the old tap misses
the visible control. The fixture test now targets row offset 0.85, x319.70,
inside the actual switch track, and uses this identical point in its viewport
guard and both taps. Production code is unchanged. All previous state-change,
restoration and hint assertions remain, with explicit 0 and 1 assertions and
an exported tap-target attachment added. Only successful fresh exact-source
CI can establish this correction works; screenshot diagnosis alone is not
release clearance or evidence about physical-device renewal.
