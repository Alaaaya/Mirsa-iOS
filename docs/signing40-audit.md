# Signing archive follow-up

Build 8.544.39 was already delivered. Its artifact and verification remain immutable. This follow-up uses build 8.544.40 and the same production signer, resource sealing, entitlement validation, signature checks, and installation routes.

The user reported a physical-device baseline of preparation 2.0 seconds, signing 0.5 seconds, and archive compression 11.3 seconds. These are before measurements, not a measured outcome of this change.

## Implemented changes

The existing fast setting now explicitly requests ZIP STORE for all entries. Standard and maximum keep their selected deflate levels. An explicit store_entries flag preserves compatibility for old Rust requests whose absent or zero compression_level historically meant level 6. STORE eliminates deflate work but produces larger exports; the existing settings subtitle states this tradeoff. It does not skip file bytes, CRC computation, central-directory generation, or archive/path validation. Raw compressed-entry copying was not adopted: signing and edits modify executable and sealed resources, and STORE achieves the targeted CPU reduction without new unchanged-entry trust or compressed-byte reuse logic.

Extraction uses a bounded 1 MiB output buffer rather than a filesystem write for every inflater chunk. The existing size-limited reader is still consumed through EOF, including the CRC check. Flush errors propagate before success and the existing failed-extraction cleanup remains. Paths, duplicates, case collisions, symlinks, entry counts, total sizes, and expansion ratios remain validated before extraction.

Preparation shares the already-computed initial component hashes with its caller, eliminating one immediately repeated hash pass. It still recomputes and compares component hashes after edits and retains the original IPA pin, resource sealing, all injected-component snapshots, packed verification, final output hashes, and retained-proof checks. No required resource/signature hash is removed.

## Host measurements

Actual production archive and extraction bodies before and after were compiled in a standalone optimized Rust harness against the pinned ZIP library. Only iOS memory telemetry was replaced in the harness. The input was the real delivered 8.544.39 IPA, SHA256 df2253b15151aaaf55fff1b641fae30386c356a043ccdbe8571c4207ccb0f2a6. It contains 117,270,637 uncompressed bytes. Six alternating before/after pairs checked every output resource SHA256 and ZIP CRC against the source; all matched. All candidate output entries were STORE.

Linux median archive time changed from 0.655592 seconds to 0.144736 seconds. Median extraction changed from 0.604144 seconds to 0.412475 seconds. Output grew from 42,032,731 bytes with fast deflate to 117,300,525 bytes with STORE. These are host archive/extraction measurements, not Apple signing, full preparation, installation, or physical-device timings. Exact raw trial evidence is kept with the private artifact at performance/host-before-after.json.

Physical-device after measurements remain pending. No two-second claim or guaranteed physical-device improvement is established. The same input and settings on the same device are required to compare with the reported baseline.

## Verification

Production Swift settings execute in an isolated fixture, including STORE default and explicit standard/maximum preservation. Source contracts require the bridge opt-in, bounded/CRC extraction, before/after component validation, and retained signing proofs. New Rust tests exercise explicit STORE versus legacy zero default, CRC corruption rejection with failed-tree cleanup, and invalid-level rejection without output creation. The real native CI must compile the app and pass the entire Rust and existing security suites before IPA delivery. Host fixtures alone do not clear the app for delivery.
