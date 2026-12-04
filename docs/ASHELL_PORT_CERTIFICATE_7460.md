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

Source commit 730ef30162e26d8b3a7947e3375e8628fc093472.
Package commit 216657b169a8c60bca7c8d5a7771c0d75262611e.
Package SHA256 84204067877b7dd1d4b23138127aa1b7fb9d059e6d4a5075fc05f2edb3293d71.
Bootstrap SHA256 e18f92bd7b5272cb86c0332ccc14db11e2f16b9c6fb56ac4f680d64757f99277.
Review release SHA256 934fdebdf72f6eb668a69bbb01b83f212f42443a474272014eaabfaf66b89ab7.

The new offline suite covers synthetic certificate matching, existing local-key reuse, both cancellation paths, timeout and interruption, duplicate and malformed identities, metadata sanitation, team mismatch, fresh target changes, API and uncertain mutation failures, malformed post-revoke lists through the real portal parser, post-revoke absence confirmation, second-CSR failures and no-loop behavior. A real prompt-toolkit pipe-input test types the phrase into the actual text form, and a real event-loop timeout test verifies an empty cancellation result. These are simulated terminal tests, not physical a-Shell tests.

No real device connection, Apple login, CSR, certificate revocation, installer attempt, grant, run command or retry was performed. Physical Arabic rendering, portal behavior and iOS behavior remain unverified. Revoking a certificate can invalidate apps that use it; there is no undo or rollback. Network uncertainty after revocation can mean the certificate has already been revoked even though the installer stops. Hark review and a separate explicit user approval are still required before a physical attempt.
