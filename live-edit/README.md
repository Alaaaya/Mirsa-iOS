# Mirsa Live Edit

Original in-process UIKit tool, delivered as an opt-in signing add-on. This is a test candidate, not a published or device-cleared release. No server, automatic upload, additional entitlement, arbitrary selector invocation or executable edit-set payload.

## Use

Turn on Live edit inside the signing screen's single Add-ons disclosure and sign normally. The retained original IPA is unchanged. In the resulting app, double tap with three fingers to show the bottom toolbar. The gesture is distinct from the account long-press gesture. Select a view, then hide/show, replace a UILabel's text, set its background color/font size, or reset. The advanced sheet also exposes opacity and corner radius through the same allowlist.

Saved edits is the per-app live-management page, with enable/disable, delete, export and import. Imports are validated and initially disabled individually. They replace the previous set only after the complete incoming document validates. All UI strings have English, Arabic, German, Kurmanji and Sorani variants. The language is recorded at signing.

Edits live in the target's protected Application Support/MirsaLiveEdit/edits.json, scoped to its bundle ID and exact short/build version. Re-signing/installing over with unchanged ID/version preserves them; changing the app version makes old paths inactive and reports Not found. Paths use class ancestry, same-class sibling index and accessibility identifiers. No original label text is written to disk. Identical sibling layouts can still become ambiguous; this is not semantic UI identity. Reapply runs once per foreground second, bounded at 5,000 visited views and 300 edits, with class indexing. It does not claim frame-synchronous layout interception.

Reset holds weak references to original views and restores recorded properties. Secure/input view descendants are excluded. Values are only changed through native allowlisted UIKit setters. SwiftUI, WKWebView HTML, canvas, custom drawing, game engines and arbitrary button title APIs are not claimed. UIKit-backed portions of other frameworks may be editable but are not guaranteed.

## Advanced tools and boundaries

Hierarchy navigation retains target views weakly and selects native view properties only. No reflection-driven setters or execution of imported code.

Network capture starts off, is bounded at 40 completions and handles only completion-handler NSURLSession data-task construction on the concrete class observed by the runtime. It chains the prior implementation. At most 12 completion snapshots can be pending on the main queue; additional captures are dropped without delaying the callback. Request, response and error objects are not queued. Raw request fields are best effort when the request is still alive at completion. Generation and monotonic expiry checks prevent late delivery after capture is stopped or replaced. Delegate-only tasks, web views, stream sockets, custom stacks, tasks made before capture is enabled, subclass overrides and other factories are not covered. It does not change TLS, pinning, requests or responses. All URL paths, query values, headers and bodies are redacted by default. An explicit local OS authentication enables raw capture of future completions for 30 seconds, capped at 8 KB each body and bounded headers. Query values/userinfo remain redacted even then. Raw entries, including entries held by navigation snapshots, are purged on expiry and inactivity. Capture stops when the app resigns active or backgrounds. No network export or plaintext secret logs.

The file browser stays inside the process's canonical Documents/Library/tmp tree and excludes obvious credential/account stores, preferences, web stores and tool-private paths. It does not enumerate app groups or other app containers. Every read/share/delete repeats scope checks and traverses parent directories using openat/O_NOFOLLOW; reads are regular files up to 1 MB, deletion uses unlinkat after confirmation, not recursive deletion. Viewing/sharing also requires local authentication. Share operates on a protected bounded snapshot, removed after five minutes. Filenames are not proof that otherwise permitted files contain no secrets; explicit inspection/sharing is a user action, not an automatic redaction service.

UserDefaults shows only the target's persistent domain and excludes credential/account/tool-looking keys. Local authenticated editing supports existing strings, numbers and booleans; complex values are explicitly unsupported. Secret detection by key name is conservative, not a semantic classifier.

Keychain lists generic/internet-password metadata only, with values hidden. Queries cannot reach outside process entitlements. Results must match the target's signed default bundle-suffix group with a ten-character team prefix; shared groups are filtered out. Individual value reads require local authentication and normal Security access-control checks. Values are hidden after 30 seconds or inactivity, have no copy/export/edit action, and are never logged. Restricted/nonstandard groups may consequently show nothing. No spoofed authentication or access-control bypass.

When a known account/container runtime or protection flag is present, file/defaults/keychain/network tools fail closed. No authenticated active-account scope bridge is implemented here. The integration owner must keep this boundary when combining with future account isolation; do not advertise advanced data tools in protected multi-account apps. In particular, set MirsaLiveEditAccountProtection in the signed Info.plist if the account integration uses a differently named runtime.

## Signing and build

LiveEditSigning.swift invokes the existing native IPAEditorService inject command against the disposable extracted app, then the ordinary signing path. It checks the actual load command, library and bounded config in both staged and final exported archives. The option is off by default. Existing same-named library/config collisions fail closed, rather than replacing an untrusted preexisting runtime. To remove from a clean retained source, disable and re-sign. Removing it from an already modified imported IPA is not implemented automatically.

Both existing test-build workflows rebuild the dylib from this source before Xcodegen. Resource folder LiveEditAssets is not a separate loader and creates no parallel signing pipeline. Future per-app central loader management remains the loader owner's integration responsibility; the implemented live-management UI is inside the target app.

On macOS run bash live-edit/build.sh. On Linux with a legitimately available SDK, set SDK to its iPhoneOS path and use clang-21/ld64.lld. Local compile gates use arm64-apple-ios15.0, ARC, blocks, Wall/Wextra/Werror and the actual iPhoneOS SDK. The checked-in dylib is rebuilt from source in CI and is re-signed by the normal target signing stage, not distributed as a stand-alone installer.

## Verification

python3 live-edit/test_source.py validates six package/source/localization/wiring gates, including real Mach-O architecture/load commands and signature presence. python3 live-edit/generate-strings.py --check prevents language drift. These are structural tests, not device-runtime proof.

Tests.m is a real UIKit executable fixture exercising validation, input-descendant exclusion, stable paths, native setters/reset, version gating, persistence, no-follow file read/delete, default redaction, stale edit rows after deletion/import, direct label geometry with secure-input blocking, and the real network wrapper with a fake transport and main-queue backlog. bash live-edit/simulator-tests.sh builds/installs/runs it on an already booted macOS simulator and asserts its emitted JSON. It uses a disposable fixture bundle; it does not inspect a third-party app.

Verified on Linux for this candidate: actual arm64 Mach-O dylib compiled and linked against iPhoneOS16.5 SDK with strict warnings; the UIKit fixture executable also compiled and linked; six structural gates passed; seven existing installed-lineage regression scripts passed with their existing five Swift-only skips. Not verified here: Swift/Xcode full app compile, simulator execution, Face ID/Keychain behavior, target injection/install, touch interaction or arbitrary target-app compatibility. No IPA, push, CI dispatch, merge, publication or device-ready claim by this worker.
