Pair02 offline investigation

The approved 06a652f9 pair02 attempt is consumed. No device command, retry or new grant was issued during this investigation.

Transport and finding

The pairing page is served by Python on a one-use capability URL at a random 127.0.0.1 port, loaded with a-Shell internalbrowser. JavaScript reports PiP state using same-origin authenticated HTTP POST /beat with X-Auth, not a WKWebView file bridge or custom URL callback. Python checks Host, Origin, capability-derived auth and body limits. A permanently broken transport would prevent wait_ready from succeeding; the reported MSG_NOT_ACTIVE is a later guard.

Independently reproduced on the baseline actual HTTP handler: an older false snapshot can arrive after a newer true snapshot, reset _last_pip, and cause MSG_NOT_ACTIVE after wait_ready succeeded. Startup, PiP events and intervals previously launched overlapping XHRs. Separately, actual baseline JS showed the active label for a server waiting reply when local PiP was true. The canvas also showed Running during initial waiting. This establishes two code defects consistent with the screenshot, not the exact physical cause of pair02. No per-heartbeat telemetry exists to prove that cause.

Fix

Use strictly increasing client snapshot sequence numbers, server rejection of malformed sequence values and suppression of stale/duplicate snapshots without freshness renewal. Serialize XHRs with one pending latest-state update, including exits. Check acknowledgement sequence and authoritative armed state plus current local PiP and no queued newer state before displaying active or Running. Keep the BariStore-style PiP event latch and clear it on exit/inline/cleanup. Preserve immediate current false revocation, expiry and authentication. Also include the earlier Arabic Wi-Fi refresh hint, which remains user-operated and is not a device action.

Validation

Independent source audit passed, including 20 keepalive tests and 25 bootstrap tests. Added actual Node heartbeat behavior regressions for queued exits, server waiting/local true, server armed/local false, stale acknowledgements, and normal armed acknowledgement. HTTP tests cover out-of-order false/true snapshots, duplicates without freshness renewal, invalid sequence types and explicit denied state. Isolated clean-package suites pass with both crypto versions. Physical a-Shell remains untested.

Diagnostic delivery

Confirmed real pending diagnostic ins_d1746d1318172873b71fc30fcd1c3afefc0a5e2d741bbd285d7fe160d03bffde, timestamp 2026-12-04T10:29:46.792Z, installer source 0f1e65774e9a457fe5f97ca3316654705c0fd6b9. The generic launcher/dependency-preflight/OSError metadata confirms receipt but cannot identify the failed heartbeat transition. It has not been acknowledged or resolved by this investigation.

Review pins

Runtime source 27c824757080481252dae23d4a94efd8423b183e
Package commit cd383a41311244652239f95e35811471fb1b27eb
Package SHA256 0d55d44cc5b4209498a187c623526419d9ff1785b1e7128ee325f71959b73f61
Package bytes 646733 with 226 manifest-listed runtime files
Bootstrap SHA256 675d5b0571e5a252074ae241f3e0dfbdef5dd98e461289773d5f4a4432043e88

The IPA identity and URL/SHA are unchanged. This is a review-only branch. Hark review and a separate explicit user approval are required before another physical attempt.
