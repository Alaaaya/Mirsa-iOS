Independent typed v4 fixture

Frozen wire/schema docs at85db8a5a. PUBLIC input SHA256
73a4e94d4878a27228c80776f10449082a01b2db3b98750a6c5cbfd933e03ea6.

Independent Swift source SHA256 c649439da6803c0b66a50c422c6f4e6dd843fa8166834e31e4bd3f05daefbd07
was sent to parent BEFORE producer outputs were received. Source remains unchanged.
Local Swift/CryptoKit environment unavailable. A compile-only parent-dispatched
macOS run is required for execution evidence; source freeze is not execution.

Producer separately froze source and outputs at89b56a28c5035221a8f81348c9d2a82a4a8f57b9
on mirsa/ashell-automatic-handoff-dec4 without reading Swift implementation.
python-frozen.json SHA256 b47adc2192e3f5e6d104329858e9d353a3b22ccad301e0cf02b86e3d17891439.
python-source-freeze.sha256 SHA25618177b5713c96e651ead9bcb1d9c59f57c9538b5812c1d5aef30408fd18b9fbe.

Workflow checks frozen input/source/output hashes first. It executes independent
Swift, preserves raw stdout with readonly mode and prints its SHA256 BEFORE
running comparison, then uploads raw output even if comparison fails.
Fifteen exact binary/digest projections are compared. Scope wording and mutation
counts deliberately differ between independently authored programs. Swift tests8
AEAD mutations and producer tests3; neither source was altered to equalize them.
Comparison checks each frozen implementation's own exact scope/count expectations.
A source correction MUST be a separate explicit commit, keep original frozen
source and record why. Never silently regenerate Python expectations.

All keys/certificates/policies are PUBLIC SYNTHETIC fixtures. Typed valid means
structural payload compatibility, NOT Apple developer or target identity authority.
Real structural validation still needs raw-plist duplicate/type/point checks,
RSA/cert matching, trusted authority, protected storage and channel gates.
No fixture allowlist or source can be selected in production runtime.
