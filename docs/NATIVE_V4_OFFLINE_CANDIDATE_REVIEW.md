This candidate freezes the previously uncommitted DISABLED offline Rust boundary and parser/codec work for independent review. Its base is fc2d90ffcc444d4490a8d99d49f4a08f5c17ceb0. It is not a two-line diff and is not an operational handoff.

After restart authorization, the only functional source corrections were explicit &[u8] types for the two existing ambiguous DocType comparisons. No transport, target-authority, credential export, Keychain or runtime activation capability was added. Existing channel/store/credential authority interfaces remain abstract, with no runtime factory or registered caller. The app UI and shortcut stay disabled with NOT_CONFIGURED. No legacy fallback was added. The strict XML HouseArrest gate is a bounded parser and an abstract mockable wire boundary, not a concrete device transport. Existing crypto and credential structural inspection are not Apple or target authorization.

Included are native_automatic_handoff.rs and its five child source/test files, direct dependency/module wiring, and the actual resolved Cargo.lock. The lockfile is the graph used by the successful locked build; its full diff is intentionally included for inspection, including platform dependency resolution changes. It is not presented as dependency-only insertion without resolver churn. Vendored source and build script hashes were compared between the source and build hosts and matched with no mismatches.

Source review found no new filesystem, network, process launch, credential loading, logging, secret export or activation implementation in this module. Its only XML URL strings are the fixed public plist DOCTYPE literal; no external entities are fetched. Tests refer only to the existing PUBLIC synthetic input/output fixtures. No real pairing record, Apple ID, token, certificate/private key or device secret was added. Imported material could only become live through abstract authority/store implementations that do not exist in this candidate. There is no operational factory. No security clearance is inferred from this absence.

Actual full Cargo graph on Linux, cargo test --locked --lib personal_sign --offline, passed96tests with0failures and166filtered. This includes the26offline automatic-handoff tests and prior scoped signing tests. It is not full-suite or iOS execution. The isolated exact-source harness separately passed26tests with0failures. These counts overlap and must not be summed as122unique tests.

Locked full-graph log is web-build /tmp/mirsa-v4-freeze-locked96.log. Initial successful full-graph log is /tmp/mirsa-v4-parser-only-cargo.log with SHA256388ecf503f9b96636e4c59db370923643ae56804197538801ce273e6f70338cb. Isolated harness log is /tmp/mirsa-v4-parser-only-harness.log with SHA256f5097e960a62c9bd903823a388fe9bf5a3182c40369554f2d235ca8e77cc9664. Resolved Cargo.lock SHA25658aefd86be4b23fda647186de9f9b874ebea494a0fc964b58fa9cfb5ddedaf38.

Independent raw XML/Ed25519/DER/RSA/X25519/HKDF/AES-GCM structure checks do not prove Apple signer authorization. Boundary tests include injected state/session rotation and persistence failure, not a real durable Keychain implementation, OS filesystem guarantees, or a real peer/device test. Real cross-process serialization, device-only unlocked pending key storage and atomic activation are UNAVAILABLE. No device plan is ready or authorized. Runtime handoff and refresh remain NOT_CONFIGURED.

Existing macOS synthetic CI47374338801 at fc2d90ff failed while running the original frozen Swift fixture with Trace/BPT trap5 and exit133. Input/Swift/Python frozen hash checks passed. The comparison, subsequent Rust build and Xcode compile were never reached. No new CI was dispatched. Original Swift remains unchanged. Artifact15859908306 ZIP digest3a4d7e09eecd68c0e1306ec19aebf48f58db2720e423275fda94fa4dfc27f8b4 was independently downloaded and matched. Its raw Swift JSON file is0bytes, SHA256e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855. There is no successful typed Swift output and no15-field equality result.

New independent review is required on this exact frozen candidate and producer58efc753c0e94b10e668ba546eca6a7548042770. Prior review of committed fc2d90ff excluded this previously dirty native code. An earlier review refusal supplied no findings and established no clearance. This candidate must not be activated, enabled, merged, published, or used with real credentials based on compilation or synthetic tests.

Independent review limitations

Cancellation is UNIMPLEMENTED and NOT_CONFIGURED. Error::Cancelled is currently
unused by receive; no cancellation hook or token is wired. No cancellation
clearance is claimed. Clock.boot is injected, not a concrete per-process restart
invalidation mechanism. Production restart invalidation is UNIMPLEMENTED and
NOT_CONFIGURED. Existing boot-mismatch mock coverage does not implement or
prove actual restart invalidation. No live adapter exists.

The RSA structural policy is restricted to EXACTLY 2048 bits, matching the
frozen contract and producer; 3072 and 4096 bits are not accepted.

Exact-RSA2048 policy correction evidence

Full locked Cargo scoped run now passes98tests,0failures,166filtered;
isolated harness passes28tests. Counts overlap. Logs on web-build are
/tmp/mirsa-v4-exact2048-full.log SHA256
b6435e0fa9bf36c3e9d54ad75bbfabe6e8eb75b82937ecdfba30fa35a05bb6ec
and /tmp/mirsa-v4-exact2048-harness.log SHA256
5d3570432708997f6ec5469c2e520ea82e2453f65be6b138270842966bded114.
The new2048accept test inspects the original typed credential fixture.
The3072/4096reject test independently decodes and validates each PUBLIC
synthetic private key, proves its modulus width, certificate/public-key match
and validity at the test instant before checking mandatory rejection.
The extra self-signed fixture is public test material, not Apple authority.
No adapter or runtime integration was added.
