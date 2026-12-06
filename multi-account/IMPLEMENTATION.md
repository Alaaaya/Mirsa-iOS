# Multi-account implementation checkpoint

Status: incomplete, unexposed, not injected. No signing setting or enabled UI
has been added. This directory is a tested policy foundation, NOT a working
multi-account feature, dylib, account protection mechanism or OS sandbox.

## Verified architecture blockers

The existing native hook engine explicitly supports current-image legacy
import rebinding only. `MirsaHookCapabilities` in
`hook-engine/src/MirsaHook.m` states no future-image callback, no chained
fixups, no inline hooks and no arm64e/PAC imports. `MSHookFunction` applies
`rebind_symbols_image` only to eligible currently loaded images. Merely
successfully replacing an Objective-C method would NOT establish coverage
of POSIX calls, SQLite VFS, Security.framework or future loaded frameworks.
Modern apps using chained imports must not silently receive an account
isolation claim. A signing preflight and supported hook coverage must exist
before exposing the toggle.

`loader/MirsaLoader.c` loads roots in its constructor. As documented in the
existing loader README, app dependency initializers can execute earlier.
Such an initializer may already open a database or query a token. Switching
paths after those operations leaves live handles attached to another account.
A launch picker or biometric prompt presented after launch cannot protect
those early reads. This requires a real pre-access launch gate with proven
initialization ordering, or an explicitly restricted compatibility mode
without account-protection claims. No protected-account promise is safe yet.

The existing class collector also reserves three-finger long-press according
to the queued inspector spec. Multi-account owns that gesture in its approved
spec. One gesture coordinator must route to a chooser when both are injected;
installing two independent recognizers is not an acceptable resolution.

## Completed foundation

`MirsaContainerPolicy.c` is original portable C, with no global mutable state,
network, secrets, filesystem mutations or app code execution. A context uses
a canonical lowercase UUID, never a user-supplied account label. It maps
canonical sandbox Documents, Library and tmp paths into a UUID namespace.
Library/Caches is covered as a child of Library. Relative, external, sibling,
metadata and traversal spellings fail closed. This is lexical planning only:
the future runtime must use trusted dirfds and no-follow traversal throughout.
Never pass arbitrary raw path strings to libc after obtaining this plan and
claim symlink safety. `/var` and `/private/var` aliases require trusted runtime
resolution, not string replacement. File reads outside app storage need a
separate explicit immutable resource allowlist.

`mc_key` provides collision-free hexadecimal namespacing of exact string
bytes. It does not implement SecItem hooks and must not be represented as
Keychain isolation. Security queries using access groups, synchronizable
items, persistent refs, identity/certificate/key classes and match-all need
explicit policies. In particular, a persistent ref cannot be fixed by
prefixing an account string. Missing account/service selectors on destructive
queries must never become a broad real-Keychain delete.

## Remaining work, in dependency order

Implement audited startup and symbol-coverage preflight with a real arm64
runtime fixture. Account selection must freeze before any app storage access;
switching persists next selection and requires termination/reopen, never
live data swaps. Prove handling of constructors, newly loaded images, paths,
open/openat/fopen/rename/unlink/stat, chdir, fd-based APIs and SQLite/WAL.

Build runtime wrappers for filesystem, app groups (deny unsupported access),
NSUserDefaults suites and CFPreferences, cookie storage, URLCache and every
NSURLSession configuration including background sessions. App extensions
and web data stores must either participate with a proven identity or be
reported unsupported. Do not assume the host process controls WebKit's
separate storage processes.

Implement constrained Keychain transformations and fail-closed unsupported
query policies. Establish biometric/passcode access before protected storage
can be read, not merely before the switch sheet is shown. No UI-only lock.

Build account manifest, durable atomic default/pending-selection records,
first-run picker, quick actions, three-finger chooser, rename and confirmed
delete. An account backup needs coordinated quiescence, no symlink traversal,
bounded authenticated archive format, encryption and password/key lifecycle;
restore must validate everything in staging before committing. Do not export
an unencrypted account folder through Files. Do not claim Keychain backup
without a tested supported export design.

Only then integrate into native IPAEditorService/signing verification on the
extracted copy and expose one five-language toggle inside the collapsible
Add-ons section. Sounds stay separate. Per-app Add-ons management must refer
to an actual installed configuration, not a standalone unused preferences UI.

Required disclosures include app-wide push, shared iCloud, no concurrent
accounts, unsupported shared access groups or extensions, and no OS sandbox
guarantee. These disclosures do not substitute for fail-closed protection.

## Validation

`./multi-account/test.sh` compiles the actual C code with strict C11 warnings,
AddressSanitizer and UndefinedBehaviorSanitizer, then runs assertions covering
all redirected root directories, account separation, invalidated context,
UUID validation, sibling namespace denial, traversal and control characters,
small buffers, NUL rejection and length overflow. No Apple SDK build, injected
dylib, iOS runtime, biometric, signing, IPA, archive or device test is claimed.
