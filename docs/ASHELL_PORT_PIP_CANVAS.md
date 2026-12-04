Arabic PiP instruction canvas, offline review only

The 640x352 video canvas rotates instructional cards every 6.5 seconds until the real PIN arrives. Cards instruct Wi-Fi off/on, reconnection and LocalDevVPN, then Settings, Privacy and Security, Developer Mode and Pair with Mirsa. They do not observe Wi-Fi or claim step completion. The PIN is large and appears only while the existing authenticated ordered heartbeat reports armed and PiP is locally active without a queued newer snapshot. Waiting, failed, finished and saved displays suppress the PIN.

Only after pair() returns with its authenticated record saved does bootstrap call pairing_saved(). That clears the PIN, creates a random per-completion acknowledgement token, and waits at most six seconds for the existing authenticated heartbeat to acknowledge the rendered success canvas. JavaScript draws تم الاقتران ✓ immediately upon receiving the saved token and only acknowledges it after it has remained drawn for at least 1.5 seconds. No forced readiness or heartbeats are added. The acknowledgement must have a fresh increasing sequence and active PiP; stale, unauthenticated and false PiP cannot acknowledge it. Normal finish and cleanup follow this bounded wait. iOS background throttling may still prevent an acknowledgement or visible display, so no physical display guarantee is made. A display timeout does not undo a saved pairing and never retries.

Source 1e2bd1673bdbecd9fb83e150324821531b297252
Package commit 86bde59d53754597495ba5d79e0fb52439455af9
Package SHA256 b2480719dae06f12441e8d8c23b7cf5fa72ba88131149c460d40a0281f3340ec

Tests passed on source and freshly extracted payload with default cryptography and 3.4.8, eight suites per combination, 203 tests each. Bootstrap is independently shipped and copied as the exact reviewed file into the extracted matrix. Keepalive suite includes real JavaScript canvas draw capture, instruction rotation, large PIN, success and stopped suppression, plus HTTP authenticated ordered saved acknowledgement, stale rejection and bounded timeout. Bootstrap suite asserts success only after pair returns and never on pair failure. Isolated -I -S clean-package suites passed, three tests for each crypto dependency set. Existing transport authentication, idle reader, teardown and retained signer suites passed unchanged. No native device, run command, pairing attempt, grant, sign-in or retry was performed.

Arabic only in the new cards by request. No default branch or release publication. Hark review and separate user approval remain required before any physical attempt.
