Offline team diagnostics and Setup comparison.

Source inspected at immutable commit ff10ee27b91442342a3a4a8654399af02879b3ae. isideload 0.5.2 source was verified against the rust-core/Cargo.lock SHA256 checksum.

Setup account team selection. rust-core/src/sideload.rs lines 279 through 286. list_teams().into_iter().next(); s.team retained; JSON team_id from same developer team.

Setup builder selection. rust-core/src/sideload.rs lines 213 through 219. TeamSelection::First; existing ReuseMain extension behavior is not adopted.

Setup explicit team passed to signing. rust-core/src/sideload.rs lines 491 through 514. s.team.clone(), ensure_device_registered and sign_app Some(team.clone()).

Setup strips self-update bundle to base before signing. ios-app/Apps/AppsStore.swift lines 1066 through 1075. CFBundleIdentifier reset com.alaa.mirsa before library appends selected team.

Library suffixes selected team. isideload-0.5.2/src/sideload/sideloader.rs lines 109 through 112. main bundle rewritten main_bundle_id.team.team_id.

Library group follows rewritten main id. isideload-0.5.2/src/sideload/sideloader.rs lines 135 through 142. normal Mirsa group group.<rewritten main id>.

Library extension bundle prefix rewriting. isideload-0.5.2/src/sideload/application.rs lines 162 through 185. extension main prefix replaced with rewritten main id.

Actual entitlement team source. isideload-0.5.2/src/sideload/sign.rs lines 30 through 44. main entitlements cloned from decoded provisioning profile; no reconstruction from suffix.

CodeDirectory team and nested entitlements source. isideload-0.5.2/src/sideload/sign.rs lines 79 through 89. BundleSigningSettings team.team_id and profile entitlements_by_bundle_id.

Raw Lookup response mapping. ish-installer/src/install_protocol.rs lines 84 through 92. ApplicationType Any, BundleIDs; no ReturnAttributes; LookupResult dictionary cloned without aliases or conversion.

Preflight snapshot raw apps. ish-installer/src/mirsa_update.rs lines 32 through 37. lookup result written unchanged to private apps snapshot; unreadable/absent fields not synthesized.

Strict native final verification. ish-installer/src/mirsa_update.rs lines 3 through 17. mandatory Entitlements.com.apple.developer.team-identifier exactly U4Q689E4A3; optional TeamIdentifier, if present, must string equal same.

No proven wrong field selection or supported alternate Lookup representation established by static source. No normalization or fallback introduced. Both comparisons retain exact order and semantics.

U4Q689E4A3 remains the unchanged required team based on prior crashlog context, not a freshly established installed team. Whether it describes the current Setup install remains unknown.

User confirms same Apple ID and Mirsa installed via Setup. Seven days and free-account slots UI do not independently establish exact team identifiers.

Diagnostics report the failing fixed source label, required team, and both entitlement and optional metadata field descriptors. Missing and null are distinct. Collection and numeric types have fixed names without contents. Only exactly ten ASCII alphanumeric characters are printed as a team-like string, not as authenticated proof. Every other string is fully redacted with bounded character length. Controls, bidi marks, HTML, paths, tokens and arbitrary exception contents are never echoed. A missing or unreadable Entitlements dictionary retains its separate missing-entitlements reason. No alternate team, suffix inference, account access, device operation or retry was introduced.
