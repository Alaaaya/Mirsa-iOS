# Certificate import and signing audit

The imported archive now enters the existing operation and log view before certificate resolution. An explicit usable default wins, a single usable identity is automatic, and an absent or unusable default with multiple identities opens the existing chooser. The chooser hands its selection back to the same operation. No usable identity keeps the existing certificate setup handling. The import remains busy until completion, failure, or cancellation, so dismissal cannot delete its active input. Background work uses the existing bounded grant and cooperative cancellation, with no new polling.

Generic-password persistence updates in place. Missing or empty callback values do not erase credentials, and a failed update does not delete or replace the old bytes. Explicit sign-out remains the sole wipe path. This addresses a concrete loss window, not a proven cause of the reported intermittent termination. No crash report, jetsam report, physical-device peak-memory trace, or deterministic reproduction was available. The observed successful import does not establish a crash fix.

## Performance evidence

The reference screenshot reports signer total 1.993 seconds, signing 0.262 seconds, archiving 1.716 seconds, and 96.92 MB. Its overall interface timer reads eight seconds. These are different boundaries. A visible channel label alone does not establish a particular installation mechanism.

A Linux release-mode measurement extracted the existing Rust pack implementation and retained its pinned zip dependency, tree walk, compression options, file ordering, permissions, and validation boundaries. The real existing IPA contained 159 entries and 117,217,548 uncompressed bytes (34,805,772 compressed bytes). This is an approximately 100 MB uncompressed workload, not a 97 MB compressed archive or a same-iPhone benchmark.

Six paired trials alternated execution order. At the existing default fast level 1, median baseline packing was 0.556857 seconds and the 1 MiB output-buffer candidate was 0.548081 seconds. At standard level 6, medians were 3.770622 and 3.723145 seconds. Differences of approximately 1.58% and 1.26% were small and inconsistent across individual trials. The candidate was not adopted. Compression defaults and user settings are unchanged. Each configuration produced twelve byte-identical archives, and full CRC verification passed. Fast output was 42,003,083 bytes and standard output was 34,841,174 bytes.

These results do not measure Apple code signing, the full import/install pipeline, iPhone storage, or device performance. No two-second device claim is made. Production instrumentation now uses monotonic stage durations with millisecond precision, separates final verification from packing, and reports input/output byte counts without archive paths or URLs. Existing resource seals, signatures, entitlements, packed proofs, extraction limits, and cancellation checks remain intact. No raw-copy path, alternative signer, new installation channel, or weaker validation was introduced.

## Verification boundaries

Portable Swift executables exercise the actual selection and credential-write bodies, with a fake storage backend for failure semantics. Source contracts check input lifetime and routing. These are not Apple Keychain or UIKit runtime tests. The actual iOS build and the existing native, Rust, sound, inspector, and keyboard gates remain mandatory. Keyboard geometry, emoji, and inspector sources remain frozen to the authorized baseline. Physical-device testing is still required.
