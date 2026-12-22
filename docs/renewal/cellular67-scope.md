# Private .67 self-renew transport recovery

Only installed Mirsa's selfRenew54/selfRenew60 Apple ID route changes. It still
uses the paired authenticated tunnel, existing snapshot/signing permissions,
profile authorization checks and existing self identity preflight. Setup,
updates, generic apps, certificate OTA and their Wi-Fi gates do not change.

A connection failure gets one bounded authenticated retry. The relay retained
while Apple signing runs is closed before a fresh tunnel and identity preflight.
Profile-only misagent submission has a 20-second budget. If that service errors
or times out, its future/client and tunnel are dropped. A new authenticated
tunnel and the same identity preflight are required before the existing native
AFC/installation_proxy full installer runs with the same signed bytes and
accepted/completion behavior. No uninstall, identity bypass or fabricated
success is added. Authorization, profile preparation and identity failures
continue to stop; a permanently unavailable device connection can still fail.

Source comparison matters: commit 92661591 (.65) already has the same
selfRenew54 misagent profile-only branch as b7693df5 (.66). The observed
full reinstall on .65 is not established by that branch, and the physical
cause of the reported :49152 timeout remains unverified. These changes address
stale relay lifetime and missing service fallback, not a claimed proven port bug.

The separately reported update extension Lookup metadata failure is unchanged.
Unknown installed identity must still stop an update to preserve data. This
private build must be installed with the established a-Shell installer.

scripts/test-self-renew67.py compiles exact production retry and profile/fallback
control flow with device boundary doubles. Its seven cases cover profile
success, service error, cancellation on timeout, invalid profiles, changed
identity, exhausted reconnect and initial retry. Existing self-renew65 and .66
Swift entry/network tests remain intact. Version-contract assertions only
advance current/next literals and retain their rejection cases.

Private device test only. Compilation and boundary tests do not establish
physical iPhone cellular renewal, automatic-suite clearance or public release.
