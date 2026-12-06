# Ad blocker module and inspector packaging contract

Owned here: `MirsaAdBlock.dylib` (source in this folder) and the packaging contract for the existing `MirsaInspector.dylib`.
The coordinator owns signing UI, workflows and manager semantics. Nothing here edits them.

## Ad blocker
- Build: `SDK=<iPhoneOS sdk> ad-block/build.sh` writes `ios-app/AdBlockAssets/MirsaAdBlock.dylib` (arm64, ios15, install name `@rpath/MirsaAdBlock.dylib`).
- Host test: `clang -Iad-block ad-block/test_match.c ad-block/MirsaAdMatch.c && ./a.out` (matcher: normalization, exact vs subdomain, no substring, no IPs).
- Default list: `domains.txt`, reviewed, ad-serving only, embedded at build via `gen_inc.py`. No remote feed (no approved source yet, so none implemented).
- Configure: exported C function `MirsaAdBlockConfigure(json)` with `{"enabled":bool,"allow":[hosts]}`. A loader or coordinator may call it after load. With no call the module is enabled with the default list on load (existing native injection compatible). Disabling means not injecting it, or configuring enabled=false. There is no hot disable: the choice is made at signing only (inject or not, and the embedded config below). Changing it requires re-signing. No crash counter or safe mode.
- Mechanism: an NSURLProtocol that fails matched requests with CannotConnectToHost, prepended to NSURLSession configurations created by the public factories and registered for the shared session.
- Not covered, state honestly: direct CFNetwork/CFStream/sockets, WKWebView content, QUIC outside NSURLSession, ad SDK init/show no-ops (omitted, no safe verified signatures), ads served by the app's own servers. Not tested on device or simulator (no Apple runtime on this host). Only the matcher ran as an executable test.
- Privacy: only the host is read, nothing logged, a counter is kept in memory.
- TLS is untouched.

## Inspector packaging (as is)
- Binary `ios-app/InspectorAssets/MirsaInspector.dylib` is a byte-for-byte copy, SHA256 in `MirsaInspector.sha256`. It must not be rewritten or re-signed before injection beyond the normal signing pipeline.
- Its in-binary UI text is unchanged and Arabic only. Only the toggle label is five-language (`strings.json`, key `inspector.title`).
- Not a manager module: no configure interface, it cannot be hot-disabled, remove it by not injecting it.

## Integration contract for the coordinator (signing time only)
- Asset: copy `ios-app/AdBlockAssets/MirsaAdBlock.dylib` into the app bundle and inject it with the existing native injection, same as other add-ons. Signed with the same identity as the app, no extra entitlements needed (no keychain, groups or network entitlements).
- Optional config: write `MirsaAdBlock.json` at the app bundle root before signing, e.g. `{"allow":["example.com"]}`. Max 16 KB, read only from the main bundle at launch. Absent means default list, enabled, which is fine only when the module is injected. `"enabled":false` is optional and pointless, simply do not inject.
- UI wording: the toggle is a signing option. Say that changing it needs re-signing. Do not describe it as instantly switchable. Strings in `strings.json` (note text in all five languages says changes apply only after re-signing).
- Inspector: same pattern, inject `ios-app/InspectorAssets/MirsaInspector.dylib` unchanged, no config.
