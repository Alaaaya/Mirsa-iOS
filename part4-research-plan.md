# Part 4 — Research Plan: Pure-Python IPA signer (cryptography 3.4.8, no ipasign)

Source: subagent research 2026-12-02 ~15:30. Read from Mirsa Rust reference: rust-core/vendor/apple-codesign-quick/src/{signature,macho,bundle,rustcrypto_cms,provisioning}.rs, rust-core/src/personal_{sign,nested,cms,p12}.rs, rust-core/src/ipa_editor.rs. (idevice 0.1.63 has no code-signing material — pairing/tunnel/AFC/installation_proxy only.) No code copied.

## Verdict: feasible
Everything Apple code signing needs can be done in pure Python on device (Python 3.13.1, cryptography 3.4.8, no ipasign, no asn1crypto) — with exactly one hand-built component: a minimal DER/CMS encoder (~250 lines). RSA primitive, hashes, X.509 parsing, PKCS#12 parsing all present in cryptography 3.4.8. Hard limits are real but narrow (§10).

## 1. Full pipeline (one IPA in, one signed IPA out)
Inputs (Parts 2–3, in memory — never written to disk unencrypted): key_der (RSA private key, PKCS#8 DER, unencrypted — HANDOFF.md format kv.<sha256(email)>/key = base64(PKCS8_DER)); cert_der (signer cert DER); profiles dict[bundle_id, profile_bytes] (one embedded.mobileprovision CMS SignedData per non-framework bundle, incl. LiveActivity appex com.alaa.mirsa.liveactivity); team_id, udid (Part 1 device layer, for profile validation); downloaded IPA already verified by source.download() + archive.inspect_ipa().
Steps, in order:
1. Extract IPA to private dir (extend archive.py; reuse path/mode validation, preserve Unix modes from external_attr>>16; reject symlinks — same rules as inspect_ipa).
2. Refuse encrypted binaries: scan every Mach-O for LC_ENCRYPTION_INFO (0x21) / LC_ENCRYPTION_INFO_64 (0x2c) with cryptid != 0 → hard error "decrypt first". (Mirsa ipa_editor.rs:637 encryption_status(); FairPlay decryption is separate path, not Part 4.)
3. Inventory nested bundles: walk whole extracted tree (depth ≤64, ≤256 nodes, same bounds as personal_nested.rs:inventory()), collecting every .app/.appex/.framework dir with Info.plist. Record CFBundleIdentifier + CFBundleExecutable per node. archive.inspect_ipa() currently rejects nested .appex unless download_only=True — signer must use its own inventory on extracted tree, not that gate.
4. Assign profiles + constrain entitlements per node (§7): read each binary's existing entitlements (slot 5 of current superblob if any; else empty), intersect with profile Entitlements, force application-identifier = <TeamID>.<bundle-id> and com.apple.developer.team-identifier = <TeamID>. Fail closed if any non-framework node has no covering profile (no silent fallback to another app's profile — personal_sign.rs compat mode out of scope for Mirsa-only installer).
5. Rewrite each node's Info.plist to binary plist (bundle-id mapping, WKCompanionAppBundleIdentifier / WKAppBundleIdentifier / NSExtensionContainingAppBundleIdentifier remapped via id map), write embedded.mobileprovision into each non-framework node, delete any embedded.mobileprovision from frameworks, delete SC_Info/ (FairPlay dir) everywhere.
6. Sign deepest-first: sort nodes by path-component count, descending. Innermost first, main app last, so every parent envelope hashes final child bytes (personal_sign.rs: "Explicit deepest-first pass…"). Per bundle: sign loose .dylib files first → hash resources → write _CodeSignature/CodeResources → sign bundle executable last.
7. Re-pack IPA (streaming, Deflated, sorted entries, Unix modes preserved — mirrors ipa_editor.rs:235 pack()), to path caller designates inside transient_workspace yielded dir (work / "Mirsa-private.ipa"; handoff.py requires signed IPA to live under yielded workspace).
8. Self-verify (§9) before returning. Only then hand path to Part 1 install.py (InstallationProxy.install(package_path) after AFC upload).

## 2. Per-binary Mach-O signing (core)
Port of vendor/apple-codesign-quick/src/macho.rs + signature.rs. All integers little-endian in header/load commands, big-endian inside signature blobs.

### 2.1 Parse
- Thin: magic 0xfeedface (32-bit) / 0xfeedfacf (64-bit). Read cputype, cpusubtype, filetype, ncmds, sizeofcmds. Walk load commands: record __TEXT segment (fileoff, fileoff+filesize → exec-segment base/limit), __LINKEDIT segment command offset, LC_CODE_SIGNATURE (0x1d) command offset + dataoff/datasize, first section file offset (header-pad limit).
- Fat: magic 0xcafebabe (32-bit fat only — 64-bit fat 0xcafebabf rejected by Rust signer too). Parse arch table, sign each slice independently with thin path, rebuild: new offsets aligned to 2^align, cputype/cpusubtype/align preserved, header rewritten big-endian.
- is_executable = filetype == 0x2 (MH_EXECUTE). Dylibs (0x6) and other filetypes are "non-executable" for slot purposes.

### 2.2 Reserve / grow signature region
- code_limit = existing LC_CODE_SIGNATURE.dataoff if present, else current file length.
- If no LC_CODE_SIGNATURE command: install one in header padding — needs 16 zero bytes at header_size + sizeofcmds, with command_end <= first_section_offset. If padding absent or non-zero → distinct error NeedsCodeSignatureAllocation (do NOT attempt to shift file contents; Rust signer doesn't either. In practice App Store IPAs already carry command, so rare — but must fail loudly, not corrupt).
- If datasize == 0: allocate at align16(__LINKEDIT file end), grow __LINKEDIT filesize and vmsize (vmsize = max(vmsize, page_ceil(filesize)), 16 KiB pages), append region.
- If signature exists and new one fits: zero old region, reuse it. If doesn't fit and old signature at EOF: grow __LINKEDIT by difference, truncate to dataoff, resize to dataoff + new_len. If old signature NOT at EOF → hard error (cannot grow).
- Two-phase sizing loop (up to 8 iterations, must replicate): compute planned superblob length with CMS reservation (default 16 KiB), reserve that space (fixes code_limit), encode CodeDirectories + CMS; if CMS exceeds reservation, double reservation (aligned to 4096) and repeat — growing reservation moves code_limit, which changes CodeDirectory, which changes CMS. datasize in load command is planned (reserved) length; superblob's own length field is actual encoded length; tail of reserved region zero-filled.

### 2.3 CodeDirectory (dual: SHA-1 primary + SHA-256 alternate)
Constants: magic 0xfade0c02, version 0x20400, header 88 bytes, page size 4096 (pageSizeLog2=12).
- Page hashes: split bytes [0..code_limit) into 4096-byte pages (last partial, hashed as-is). Compute BOTH SHA-1 and SHA-256 of every page (both CodeDirectories share page walk; each uses own digest). Stream — read 4 KiB at a time from disk, never load whole Mach-O (§10 memory note).
- Special slots (hashes stored in file in REVERSE slot order — highest slot first):
  | slots | file order of hashes |
  |---|---|
  | executable (7 slots) | slot 7 DER-entitlements, slot 6 zero, slot 5 entitlements-XML, slot 4 zero, slot 3 CodeResources, slot 2 requirements, slot 1 Info.plist |
  | non-executable with entitlements (5 slots) | slot 5 entitlements-XML, slot 4 zero, slot 3 CodeResources, slot 2 requirements, slot 1 Info.plist |
  | non-executable, no entitlements (2 slots) | slot 2 requirements, slot 1 Info.plist |
  Slot whose blob absent hashes as all-zero bytes. Info.plist = binary plist bytes actually written to disk; CodeResources = XML bytes actually written; entitlements-XML = XML plist bytes; requirements = empty-requirements blob (§2.4); DER-entitlements = §7.3 envelope (executables REQUIRE it — error if missing).
- Header fields (all big-endian): magic, length, version 0x20400, flags 0, hashOffset, identOffset (=88), nSpecialSlots, nCodeSlots, codeLimit, hashSize (20/32), hashType (1=SHA-1, 2=SHA-256), platform 0, pageSize 12, spare2 0, scatterOffset 0, teamOffset, spare3 0, codeLimit64 (only if codeLimit>0xFFFFFFFF else 0), execSegBase, execSegLimit, execSegFlags. Then identifier bytes + NUL, team-id bytes + NUL, then slot hashes, then page hashes.
- Exec-segment flags from entitlements: main binary 0x1; get-task-allow or run-unsigned-code → 0x10; com.apple.private.cs.debugger → 0x20; dynamic-codesigning → 0x40; com.apple.private.skip-library-validation → 0x80; com.apple.private.amfi.can-load-cdhash → 0x100; com.apple.private.amfi.can-execute-cdhash → 0x200.

### 2.4 Superblob (LC_CODE_SIGNATURE payload)
Magic 0xfade0cc0, then length, count, then index entries (slot, offset) sorted slot 0 first, then blobs:
- slot 0: primary CodeDirectory (SHA-1)
- slot 2: requirements blob — empty form 12 bytes: magic 0xfade0c01, length 12, count 0
- slot 5: entitlements blob, if XML non-empty OR binary is executable: magic 0xfade7171, length, XML plist bytes
- slot 7: DER-entitlements blob (executables only): magic 0xfade7172, length, DER envelope
- slot 0x1000: alternate CodeDirectory (SHA-256)
- slot 0x10000: CMS blob wrapper: magic 0xfade0b01, length, CMS bytes (only when real CMS signer present; ad-hoc signing omits it — Part 4 always signs for real, so always present)

## 3. CMS / PKCS#7 — what cryptography 3.4.8 gives, and hand-built part
### 3.1 What 3.4.8 provides (verified vs changelog/docs)
- private_key.sign(data, padding.PKCS1v15(), hashes.SHA256()) — RSA PKCS#1 v1.5, exact primitive CMS needs. Sign DER-encoded signedAttrs; no Prehashed dance.
- x509.load_der_x509_certificate(), cert.public_bytes(Encoding.DER), cert.issuer, cert.serial_number, cert.tbs_certificate_bytes (since 1.2), cert.public_key().verify(...) for self-check.
- serialization.load_der_private_key() (PKCS#8 incl. encrypted-with-password, traditional formats).
- serialization.pkcs12.load_key_and_certificates() (since 2.5) — .p12 import works if ever needed.
- serialization.pkcs7.PKCS7SignatureBuilder (since 3.2) and load_der_pkcs7_certificates (since 3.1) — BOTH exist in 3.4.8.

### 3.2 Why PKCS7SignatureBuilder is still unusable
It can only add standard attributes (contentType, signingTime, messageDigest, S/MIME capabilities). Apple code signing needs two custom signed attributes it cannot express, so CMS must be assembled by hand from DER primitives:
- 1.2.840.113635.100.9.2 (Apple CodeDirectory digest): SET OF SEQUENCE { algorithm OID, OCTET STRING digest } — one entry per CodeDirectory. Discrepancy to resolve in implementation: vendored Rust code filters to SHA-256 CD only ("zsign / LiveContainer list only SHA-256 CodeDirectory here"), but its own test apple_code_directory_digest_includes_every_code_directory expects BOTH CDs. Apple's own codesign includes both; zsign includes only SHA-256; both forms accepted in wild. Implement attribute as SET OF over caller-chosen CD list, default BOTH (Apple-canonical), with flag for SHA-256-only — settle by device install test, not argument.
- 1.2.840.113635.100.9.1 (Apple cdhashes): single OCTET STRING whose content is XML plist {"cdhashes": [<20 bytes each>]}, plistlib-written, trailing \n ensured. cdhash = first 20 bytes of CodeDirectory digest (SHA-256 digest truncated to 20; SHA-1 digest already 20). One entry per CodeDirectory, same order as superblob (primary first).
- Standard signed attributes (all in one DER-sorted SET OF): 1.2.840.113549.1.9.3 contentType = OID 1.2.840.113549.1.7.1 (id-data); 1.2.840.113549.1.9.5 signingTime = UTCTime now (GeneralizedTime only if year outside 1950–2049); 1.2.840.113549.1.9.4 messageDigest = SHA-256 of primary (SHA-1) CodeDirectory bytes; plus two Apple attributes above.
- Structure: ContentInfo { contentType = 1.2.840.113549.1.7.2 (signedData), content = SignedData { version 1, digestAlgorithms = SET { SHA-256 AlgorithmIdentifier (params NULL) }, encapContentInfo = { eContentType = id-data, eContent ABSENT (detached) }, certificates = [0] IMPLICIT SET OF signer cert + chain certs (DER, deduped), signerInfos = SET { SignerInfo { version 1, sid = IssuerAndSerialNumber { issuer Name DER, serial INTEGER }, digestAlgorithm = SHA-256, signedAttrs = [0] IMPLICIT SET OF attributes, signatureAlgorithm = rsaEncryption 1.2.840.113549.1.1.1 with NULL params, signature = OCTET STRING } } } }.
- Two details easy to get wrong: (a) RSA signature input is DER encoding of signedAttrs as plain SET OF (tag 0x31 with length) — NOT the [0] context tag it carries inside SignerInfo; (b) signatureAlgorithm must be plain rsaEncryption (OID 1.2.840.113549.1.1.1), NOT sha256WithRSAEncryption (1.2.840.113549.1.1.11) — Rust code post-processes built CMS to rewrite this ("Like zsign / Apple codesign"). Digest algorithm named by digestAlgorithm, not signature algorithm.
- DER SET OF sorting: every SET OF (digestAlgorithms, certificates, signerInfos, signedAttrs, attribute values) must be sorted bytewise by DER encoding. Hand-rolled encoder must sort; single most common source of "signature invalid" bugs.
- Certificate chain: build by walking issuer→subject links from signer cert through candidate pool (profile DeveloperCertificates + bundled Apple WWDR G3 + Apple Root CA certs, shipped as data files — same two public certs Rust vendor bundles as assets/AppleWWDRCAG3.cer / assets/AppleIncRootCertificate.cer; verify SHA-256 vs Apple's published certs when adding them). Stop at self-signed root; error on cycle or missing issuer. Include signer cert itself in certificates set.
- Issuer Name DER for SignerIdentifier: preferred cert.issuer.public_bytes(Encoding.DER) (verify on device); fallback DER walk over cert.tbs_certificate_bytes to slice out issuer Name TLV — confirmed present since 1.2, so fallback always works.
- Profile CMS parsing (extract plist + DeveloperCertificates): load_der_pkcs7_certificates() gives certs, but embedded plist (eContent) NOT exposed by any 3.4.8 API — extract with same hand-rolled DER walker (ContentInfo → SignedData → encapContentInfo.eContent → OCTET STRING → XML plist bytes → plistlib.loads). Bound input (≤256 KiB, mirroring Rust side).

### 3.3 Hand-rolled DER module (new mirsa_ashell/der.py)
Minimal, audited, fuzz-tested: read_tlv(data, offset) -> (tag, header_len, length, value_offset, total_len) with strict length checks (short/long form, no indefinite lengths, no trailing garbage); encoders der_tlv(tag, body), der_len(n), der_oid(dotted_str) (first-two-arcs packing + base-128), der_integer_bytes, der_octet_string, der_utf8string, der_utctime, der_null, der_sequence(*parts), der_set_of_sorted(*encoded_values), der_context(n, body, constructed=True). No general ASN.1 schema engine — only exact shapes CMS needs.

## 4. Nested bundles, signing order, CodeResources
Port of vendor/apple-codesign-quick/src/bundle.rs + personal_nested.rs:
- Order: deepest-first across whole tree (sort nodes by path depth descending). Within one bundle: sub-bundles → loose .dylibs → resource hash → CodeResources → main executable. Parent's CodeDirectory must seal child's final bytes.
- Loose dylibs (any *.dylib directly in bundle, not inside sub-bundle): sign as Mach-O with identifier = filename, empty entitlements, no profile, no entitlements blob, no Info.plist/CodeResources slots (those slot hashes zero). Also hashed as ordinary resources AFTER signing, so parent's CodeResources covers signed bytes.
- Frameworks: signed like bundles (own CodeResources + executable), but with NO entitlements and NO embedded.mobileprovision; any stale profile inside framework deleted.
- CodeResources (_CodeSignature/CodeResources, XML plist, keys files, files2, rules, rules2):
  - Hash every file in bundle EXCEPT: bundle executable itself, SC_Info/, files inside nested sub-bundle dirs (covered by merge below). Hash = SHA-1 AND SHA-256 of whole file bytes (hashlib, streamed for large files).
  - files[path] = SHA-1 bytes, or {"hash": sha1, "optional": true} if path contains .lproj. files2[path] = {"hash": sha1, "hash2": sha256} (+ "optional": true for .lproj).
  - Omissions: files omits *.lproj/locversion.plist; files2 additionally omits Info.plist, PkgInfo, .DS_Store (any depth). BUT when child's maps merged into parent, child's Info.plist/PkgInfo ARE included under rerooted path (e.g. PlugIns/Widget.appex/Info.plist) — omission applies only to bundle's OWN root entries.
  - Parent merge: child's files/files2 re-rooted under child's relative path (PlugIns/Widget.appex/...), plus parent hashes child's executable and child's _CodeSignature/CodeResources as its own files.
  - rules / rules2: copy verbatim from bundle.rs rules() / rules2() — ^.* → true; ^.*\.lproj/ → {optional:true, weight:1000}; ^.*\.lproj/locversion.plist$ → {omit:true, weight:1100}; ^Base\.lproj/ → {weight:1010}; ^version.plist$ → true; rules2 adds .*\.dSYM($|/) → {weight:11}, ^(.*/)?\.DS_Store$ → {omit:true, weight:2000}, ^Info\.plist$ → {omit:true, weight:20}, ^PkgInfo$ → {omit:true, weight:20}, ^embedded\.provisionprofile$ → {weight:20}, ^version\.plist$ → {weight:20}.
- Info.plist rewrite: re-encode to binary plist (plistlib.dumps(..., fmt=FMT_BINARY)) — bytes written are bytes hashed in slot 1.

## 5. Entitlements, profiles, identity
- Profile parse (per bundle): DER-walk CMS → eContent XML plist → plistlib.loads. Fields: TeamIdentifier[0] (fallback ApplicationIdentifierPrefix[0]), Entitlements dict, DeveloperCertificates (DER list — signer cert must be byte-identical to one of them), ProvisionedDevices / ProvisionsAllDevices, ExpirationDate / CreationDate, UUID, Name. Validate: not expired, not not-yet-valid, UDID listed unless ProvisionsAllDevices==true, signer cert present in DeveloperCertificates, Entitlements["com.apple.developer.team-identifier"] (if present) equals profile team id. (Mirrors personal_sign.rs:validate_profile_device.)
- Requested entitlements per binary: parse existing superblob (if binary already signed) — walk slot index, take slot 5, check magic 0xfade7171, plistlib.loads XML. If unsigned or no slot 5 → empty dict. (Mirrors personal_nested.rs:read_entitlements, incl. fat-binary handling and refusal of DER-only entitlements, slot 7 without slot 5.)
- Constrain (port of personal_nested.rs:constrain_with_groups): result = intersection of requested ∩ profile-allowed, key by key (arrays: keep only allowed values; dicts: recurse; scalars: keep only if allowed — with matches_id wildcard semantics for strings). Then force application-identifier and com.apple.developer.team-identifier. Keychain-access-groups rebased to profile prefix (<TeamID>.<mapped-id>). App groups: never invent group id — requested group survives only if authorized by EVERY profile whose bundle requests it (shared-group plan computed once over whole tree); otherwise dropped and reported. Dropped keys collected as warnings, never silently kept. Strictness: for Mirsa-only installer, default to non-strict (compat) behavior of dropping unauthorized keys with warning — but FAIL if application-identifier itself cannot be formed.
- DER entitlements (slot 7, executables only — port of signature.rs:der_entitlements): envelope 0x70 { 0x02 0x01 0x01, 0xB0 <dict> }, dict is SET of entries sorted by key, each entry SEQUENCE { UTF8String key, value }; values: bool → 0x01, unsigned int → 0x02, string → 0x0C UTF8String, array → 0x30 SEQUENCE, dict → 0x31 SET. Negative integers, floats, data, dates → hard error (same as Rust UnsupportedEntitlement). Empty dict encodes as 70 05 02 01 01 b0 00.
- Key/certificate binding check (before any signing): load_der_private_key(key_der) → derive public key → compare vs cert.public_key() (RSA modulus + exponent). Reject on mismatch — Rust side does exactly this (validate_key_certificate); mismatched pair would produce install failing at launch with no useful error.

## 6. IPA unpack / re-pack
- Unpack: extend archive.py with extract_ipa(path, dest_dir) reusing inspect_ipa validation (unsafe paths, duplicates, symlinks, encrypted entries, entry/size caps), extracting with zipfile and restoring Unix modes (os.chmod(path, external_attr >> 16 & 0o777)); main executable must end up 0o755. Stream extraction (no whole-file reads).
- Re-pack: mirror ipa_editor.rs:235 pack(): walk tree sorted, ZIP_DEFLATED, entries in sorted path order, directory entries with trailing /, ZipInfo.external_attr = mode << 16, create_system = 3 (Unix). Write to temp file in same workspace dir, then atomic rename to final path; never overwrite existing output (create-new semantics).
- zipfile/zlib on device: zipfile needs zlib module — VERIFY on device (mirsa doctor should probe zlib and mmap alongside cryptography); a-Shell's CPython normally bundles both, but assumption, not fact.

## 7. Module map + function signatures
New modules under mirsa_ashell/ (pure Python, stdlib + cryptography 3.4.8 only):
| module | contents |
|---|---|
| der.py (new) | read_tlv, der_tlv, der_len, der_oid, der_integer, der_octet_string, der_utf8string, der_utctime, der_null, der_sequence, der_set_of_sorted, der_context |
| cms.py (new) | parse_profile_cms(data) -> Profile (plist dict + cert DERs), build_apple_cms(code_directories, key, cert, chain, signing_time) -> bytes, build_cert_chain(signer_der, candidates) -> list[bytes], verify_cms(cms, code_directories) -> None (self-check, §9) |
| codesign.py (new) | parse_macho(data_or_file) -> MachO, sign_macho(path, config) -> None, sign_fat_macho(...), encode_code_directory(params, hash_alg) -> bytes, encode_superblob(blobs) -> bytes, der_entitlements(entitlements) -> bytes, entitlements_blob(xml) -> bytes, empty_requirements_blob() -> bytes, hash_code_pages(f, code_limit) -> list[(sha1, sha256)] (streaming), exec_seg_flags(entitlements, is_main) -> int |
| coderesources.py (new) | CodeResourcesMaps (insert_hash, merge_rerooted), hash_bundle_file(path) -> FileHash, collect_bundle_files(bundle_path, executable, sub_bundles) -> (resources, libraries), encode_code_resources(maps) -> bytes, RULES, RULES2 |
| sign.py (new, orchestration) | sign_ipa(ipa_path, identity, profiles, team_id, udid, work_dir, progress=None) -> Path; inventory(app_path) -> list[Node]; assign_profiles(nodes, profiles) -> dict; constrain_entitlements(requested, allowed, prefix, bundle_id, team_id, id_map) -> (dict, dropped); sign_bundle(node, settings) -> CodeResourcesMaps |
| assets/ (new data) | AppleWWDRCAG3.cer, AppleIncRootCertificate.cer (public certs; pin SHA-256) |
Signatures (draft):
```python
@dataclass(frozen=True)
class SigningIdentity: key_der: bytes; cert_der: bytes; chain_der: tuple[bytes, ...]
@dataclass(frozen=True)
class MachOSigningConfig: identifier: str; team_id: str; entitlements: dict
    info_plist: bytes | None = None; code_resources: bytes | None = None
    cms_signer: CmsSigner | None = None; cms_blob_reservation: int = 16 * 1024
    requirements: bytes | None = None; omit_entitlements: bool = False
class CmsSigner(Protocol):
    def sign(self, code_directories: list[EncodedCodeDirectory]) -> bytes: ...
def sign_ipa(ipa_path: Path, identity: SigningIdentity,
             profiles: dict[str, bytes], team_id: str, udid: str,
             work_dir: Path, *, progress=None) -> Path: ...
def verify_signed_ipa(ipa_path: Path, expected_bundle: str,
                      identity: SigningIdentity, profiles: dict[str, bytes]) -> VerificationReport: ...
```
Extend (don't rewrite): archive.py (+ extract_ipa, repack_ipa, post-sign signing_validated hook); runtime.py (doctor: probe zlib, mmap, cryptography version, signer import; remove signer blocker line only when Part 4 lands + passes device test); api.py (flip sign: False→True and wire POST /api/sign only after implementation + device verification — 501-before-body rule and frontend "don't render enabled auth fields while capability false" rule stay until then). No changes to handoff.py (Part 4 runs INSIDE transient_workspace; signed IPA path it returns must be yielded work / "Mirsa-private.ipa"), install.py, or any Part 1 module.
Tests (new tests/test_sign.py, offline, no device): minimal arm64 Mach-O fixtures built in-test (same shape as Rust bundle.rs/macho.rs fixtures); DER encoder vectors incl. SET OF sorting + long-form lengths; CodeDirectory golden bytes vs Rust signer on same fixture (signing time fixed/normalized for comparison); CMS round-trip (build → verify_cms → RSA verify via cryptography); CodeResources golden plist; fat rebuild round-trip (offsets/align preserved); refusal cases (encrypted binary, missing header pad + no LC_CODE_SIGNATURE, key/cert mismatch, profile without device, expired profile, DER entitlements with float value). Test venv already exists at ~/workspace/research/ashell-test-venv (cryptography 51.0.0 — usable for LOGIC tests, NOT as proof for 3.4.8; 3.4.8-only APIs used must be allowlisted and re-checked on device).

## 8. What cryptography 3.4.8 can and cannot do — precise list
| need | 3.4.8 status |
|---|---|
| SHA-1 / SHA-256 (hashlib stdlib anyway) | ✅ |
| RSA PKCS#1 v1.5 sign/verify, SHA-256 | ✅ private_key.sign(..., PKCS1v15(), SHA256()) |
| Load DER cert / key (PKCS#8, traditional) | ✅ |
| cert.tbs_certificate_bytes, cert.public_bytes(DER) | ✅ (since 1.2 / 1.0) |
| PKCS#12 load (load_key_and_certificates) | ✅ (since 2.5) |
| PKCS7SignatureBuilder, load_der_pkcs7_certificates | ✅ present (since 3.2 / 3.1) — but UNUSABLE for Apple CMS (no custom signed attributes, §3.2) |
| CMS/PKCS#7 building with Apple attributes | ❌ missing — hand-rolled DER required |
| Profile plist extraction from CMS eContent | ❌ missing — hand DER walk required |
| load_pkcs12 (friendly names), serialize_certificates | ❌ (added 36.0 / 38.0) — not needed |
| EC / Ed25519 signing | n/a — Apple free-team certs RSA 2048; Rust side also requires RSA |
| Chain trust validation (Apple root trust) | ❌ no verification API in 3.4.8 (x509.verification came in 42.0) — chain built by issuer-linkage only; Apple trust proven by device install, not locally |

## 9. Self-verification before installation_proxy (local, no Apple trust)
Run verify_signed_ipa() on finished IPA; ANY failure blocks install and workspace cleaned up by transient_workspace finally:
1. Re-parse every signed Mach-O (thin + each fat slice): LC_CODE_SIGNATURE present; superblob magic 0xfade0cc0, length/count sane, index offsets in-bounds; both CodeDirectory magics 0xfade0c02, versions 0x20400, hashOffset/identOffset/teamOffset in-bounds.
2. Recompute all hashes from final file bytes and compare to CodeDirectory contents: every 4 KiB page hash, plus slot 1 (Info.plist bytes on disk), slot 2 (requirements blob), slot 3 (CodeResources bytes on disk), slot 5 (entitlements XML), slot 7 (DER entitlements). Single strongest local proof — catches every offset/ordering/encoding bug.
3. CMS verify: parse CMS with DER walker; assert contentType signedData, eContent absent, messageDigest == SHA-256(primary CD), 9.2 attribute digests match actual CDs, 9.1 cdhashes plist matches CD digests' first 20 bytes; RSA-verify signature over DER SET OF signedAttrs with signer cert public key via cryptography (public_key().verify(sig, attrs_der, PKCS1v15(), SHA256())); assert signer cert byte-identical to one in profile's DeveloperCertificates.
4. CodeResources re-hash: recompute SHA-1/SHA-256 for every entry in files/files2 from disk and compare; assert each nested bundle's executable and _CodeSignature/CodeResources appear in parent's maps under rerooted path.
5. Profile/identity checks: cert expiry vs now, profile expiry vs now, UDID in ProvisionedDevices (unless ProvisionsAllDevices), signed entitlements ⊆ profile entitlements, application-identifier/team-identifier as forced.
6. IPA integrity: re-run archive.inspect_ipa() on signed file (expect same bundle id/executable, signing_validated=True after new hook), zipfile.testzip() clean, fresh extract + Mach-O re-parse pass.
7. Golden cross-check during development (Linux host, not device): sign same fixture app with Mirsa Rust signer and Python signer (signing time fixed) and byte-compare CodeDirectories and superblob structure; CMS bytes differ only in signingTime/signature. Fastest way to catch DER layout error before device test.
8. What self-check cannot prove: whether AMFI/iOS will accept signature — no codesign --verify or Security-framework equivalent inside a-Shell Python. Device install (installation_proxy → launch) is only real oracle. Successful install + launch of Mirsa (and LiveActivity extension path) is acceptance test.

## 10. Hard limits + honest fallback
1. No CMS builder in 3.4.8 → hand-rolled DER. Largest risk: DER encoding slip (length form, SET sorting, OID packing) produces signature iOS rejects with no diagnostic. Mitigation: §9 checks + golden comparison vs Rust signer + fixture tests with deliberately malformed inputs.
2. No Apple trust evaluation on device. Structurally perfect signature with wrong chain (e.g. missing WWDR intermediate) still install-fails. Mitigation: chain built by issuer linkage + bundled Apple intermediates; install is oracle.
3. Binaries without LC_CODE_SIGNATURE and without header padding cannot be signed (same limit as Rust signer). Real App Store IPAs carry command, so should not block Mirsa — but must surface as named error, never corrupt binary.
4. Encrypted (FairPlay) binaries cannot be signed. Part 4 refuses them; decryption stays separate step.
5. Memory on iPhone. Pure Python far heavier per byte than Rust signer that already jetsams on TikTok-scale IPAs. Implementation must stream page hashes (4 KiB reads), process fat slices sequentially into temp file, never hold two copies of large binary, free buffers explicitly. Peak-memory target: <50 MB for ~30 MB app. 140 MB IPA (TikTok scale) out of scope for first version — sign Mirsa first, measure, then decide.
6. 64-bit fat headers unsupported (same as Rust). Thin arm64 is what ships; if fat binary with 64-bit header ever appears, fail closed.
7. DER entitlements support only bool/int/str/array/dict. Anything else in entitlements → hard error, not silent drop.
8. zipfile/zlib/mmap availability on a-Shell assumed, not verified. mirsa doctor must probe them on real device before Part 4 declared ready.
9. Signing time comes from device clock. Wrong clock still yields technically valid CMS (no TSA involved), so benign.
10. Fallback if hand-rolled CMS proves unworkable on device: do NOT vendor newer cryptography (a-Shell controls bundled version; requirements-pure.txt already notes "Native cryptography MUST come from a-Shell itself"). Honest fallback is keep CMS builder but verify against Rust signer's output byte-for-byte on fixtures, and if specific DER shape still fails on device, compare Python CMS against codesign-produced CMS for same CodeDirectory on Mac and diff TLVs. No shortcut around DER work — PKCS7SignatureBuilder cannot be stretched to cover Apple attributes.

## 11. Open items for implementing agent (not blockers for this plan)
- Settle 9.2 attribute discrepancy (SHA-256-only per Rust code vs both-CDs per its test and Apple) by device install test.
- Confirm cert.issuer.public_bytes(Encoding.DER) exists on device's 3.4.8 (else use TBS-walk fallback).
- Confirm zlib and mmap import on real a-Shell Python; add to doctor().
- Confirm plistlib.dumps XML output ends with trailing newline (needed for 9.1 cdhashes plist; append one if absent, as Rust code does).
- LiveActivity appex needs its own profile from Part 3 — Part 4 fails closed without it; no auto-removal of extensions in Mirsa-only installer.
