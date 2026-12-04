Arabic certificate quota recovery, offline review only

The user's later decision supersedes the earlier encrypted key migration proposal. No export or import helper, new exchange file or revocation automation was added. The iSH source and working installer are untouched. This change stays on mirsa/ashell-port and is not a default-branch merge or app publication.

Existing valid certificate and local private-key reuse still precedes any CSR. After the first CSR returns exactly Apple developer code 7460, the installer refreshes the portal certificate list and retries local-key matching without another CSR. Other developer errors never open the certificate choice.

When no usable key matches, an Arabic choice screen shows the name, creation date, machine, complete serial and expiry. Portal creationDate is displayed when provided. Otherwise the certificate's X.509 validity start is explicitly identified as the fallback, not claimed as an independently known creation timestamp. All untrusted metadata is bounded and sanitized to printable ASCII before terminal rendering, including name, machine, portal dates and serial. Parsed X.509 expiry and validity dates are used. Unsupported text is replaced with question marks.

The default first action cancels without revocation. Only one candidate may be selected. Serial collisions, malformed serials, a serial not matching the certificate DER, missing DER, missing team OU and malformed team identity cannot authorize mutation. Contradictory certificate OUs stop the operation. No certificate is chosen automatically by date, apparent age or name.

The second screen is an actual editable text field, initially empty, rather than another yes button. The user must type REVOKE followed by a space and the exact full selected serial. A warning identifies the same certificate again and explains that apps signed with it, including Mirsa or SideStore, may stop working. The typed text is neither prefilled nor persisted. An empty field, wrong text, cancel, terminal interruption or 180-second timeout stops before revocation. Both screens use the existing timed prompt adapter. Field and undo buffers are reset by the existing UI cleanup.

After written confirmation, a fresh portal listing must contain exactly the same serial, DER, certificate ID and displayed metadata with a matching team. An absent or changed target stops without choosing a fallback. Only then is exactly one revokeDevelopmentCert request issued for that selected serial and team. Any API failure, timeout or uncertain outcome stops without another revoke or CSR.

A successful validated revoke response is followed by a structurally valid fresh certificate listing. Missing, null, wrong-type or malformed certificate lists cannot prove removal. Every remaining certificate must have an eligible DER, serial and matching team. If the selected serial, DER or nonempty certificate ID is still present, the process stops. Only verified absence permits exactly one additional CSR. A second quota error, another error or a missing new certificate stops without a second selection, revocation or loop.

The original 7460 exception remains in the exception context through failed recovery and is retained in the existing safe terminal diagnostics. Upstream text, keys and credentials are not printed. Existing diagnostic forwarding remains unchanged and sends only its established allowlisted fields, not certificate names or the typed phrase.

Independent read-only review found a malformed-list verification blocker in the first source commit. That was fixed by requiring the portal list schema and checking all remaining certificate identities before accepting absence. The reviewer confirmed that the fix closes the issue at code level and reported no additional blockers.

Source commit 727a910601151e2032fafe9530f766156774141a.
Package commit 04c8d161a9d56ae83ca136b64cd2a7bd31c2f821.
Package SHA256 b60ad5f256ec758a30daec27b7fcfb689952b3aec4d173c31a162a1ad7b1f7f0.
Bootstrap SHA256 e18f92bd7b5272cb86c0332ccc14db11e2f16b9c6fb56ac4f680d64757f99277.
Review release SHA256 126222fb7e689d0749fa46c02ba9bbb97eeffa5a8e5d0404c0dc1af5359c443f.

The new offline suite covers synthetic certificate matching, existing local-key reuse, both cancellation paths, timeout and interruption, duplicate and malformed identities, metadata sanitation, team mismatch, fresh target changes, API and uncertain mutation failures, malformed post-revoke lists through the real portal parser, post-revoke absence confirmation, second-CSR failures and no-loop behavior. A real prompt-toolkit pipe-input test types the phrase into the actual text form, and a real event-loop timeout test verifies an empty cancellation result. These are simulated terminal tests, not physical a-Shell tests.

Final source and freshly extracted final payload each passed nine suites with cryptography 41.0.7 and 3.4.8, 232 tests per combination. The added quota suite contributes 29 tests. The final extracted package also passed four isolated -I -S clean-environment suites per crypto version, including the quota and actual typed-input UI tests with no ambient site-packages fallback. Python 3.9 syntax checks and compilation passed. The final ZIP used in that matrix has the package hash above.

No real device connection, Apple login, CSR, certificate revocation, installer attempt, grant, run command or retry was performed. Physical Arabic rendering, portal behavior and iOS behavior remain unverified. Revoking a certificate can invalidate apps that use it; there is no undo or rollback. Network uncertainty after revocation can mean the certificate has already been revoked even though the installer stops. Hark review and a separate explicit user approval are still required before a physical attempt.
