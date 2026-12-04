Source-only native CMS and commit feasibility evidence

This is evidence for review, not runtime clearance. No real credentials, device, Keychain operation or CI was accessed. Existing compatibility behavior and native installation_allowed=false are unchanged.

CMS cryptography

rust-core/src/personal_cms.rs bounds CMS, requires one SignerInfo, chooses exactly one actual signer certificate by issuer/serial or SKI, verifies contentType and messageDigest signed attributes and the RSA PKCS1v1.5 signature over DER signed attributes. It passes actual signer DER separately from the certificate packet. personal_sign.rs invokes native ProfileTrustBridge only for this verified signer and checks decoded content equals the profile payload. This is a concrete native route, not the inadequate producer Python chain-name verifier. Non-iOS has no native trust success fallback. Compatibility flow may label unverified and continue, so it MUST NOT serve as strict native refresh authorization.

Apple provisioning role

Apple's current open source SecPolicy.c SecPolicyCreateiPhoneProvisioningProfileSigning describes production role requirements as Basic certificate checks, exactly three certificates, Apple anchor, leaf CN Apple iPhone OS Provisioning Profile Signing and issuer CN Apple iPhone Certification Authority. Its internal-release test-name exception is not accepted here. Source explicitly disables network revocation for that profile-signing policy. SecPolicyPriv.h documents the same production policy and no validity check. Existing native bridge uses public iOS SecTrust/SecPolicyCreateBasicX509, exact actual-signer DER binding, pinned Apple roots, exact chain length and leaf/intermediate names. It also uses current-date validity checks, potentially STRICTER and incompatible with genuine historical profile-signing chains. That compatibility discrepancy is NOT resolved by pretending equivalent policy or disabling time checks silently. No private SecPolicyCreateiPhoneProvisioningProfileSigning symbol is linked.

https://github.com/apple-oss-distributions/Security/blob/main/OSX/sec/Security/SecPolicy.c
https://github.com/apple-oss-distributions/Security/blob/main/trust/headers/SecPolicyPriv.h

The role function's lack of network revocation DOES NOT authorize skipping the separately required current developer certificate revocation check before refresh. The profile CMS signer and the developer signing certificate in DeveloperCertificates are different roles. A fresh verified profile, certificate presence, matching RSA key, unexpired certificate, failed OCSP request or generic SecTrust success without positive revocation evidence is not proven not-revoked. A proper reviewed positive-result revocation strategy remains missing; uncertainty must stop.

Actual installed and output verification

Existing strict candidate policy preserves a disabled installation gate. To clear it, enumerate and independently verify ALL main/extensions/frameworks/other signed executables, exact XML/DER entitlement consistency and groups, signed CodeDirectory pages/special slots, CMS actual signer and Apple chain role, nested/resource seals and unexpected code. Compare current immutable identity and authorized profiles to output before upload. Existing native ProfileTrustBridge verifies a provisioning profile CMS role, NOT this complete application code signature/resource inventory. Do not label it a full current/output verifier.

The upstream maintained apple-platform-rs crate's documentation explicitly excludes verification fully compliant with Apple operating systems. Its CLI warns verification is buggy/incomplete and accepts Mach-O rather than complete app-bundle resource verification. The reviewed local apple-codesign-quick fork exposes signing modules but no completed full-bundle verification gate. jveko/zsign-rs is only a small candidate (six stars at live check) whose source requires separate audit, not an automatic security dependency. No library was added or homemade X509 path validator written. A composed native verifier is feasible research but remains substantial unimplemented scope; missing code must not be replaced with a success Boolean.

https://docs.rs/apple-codesign/latest/apple_codesign
https://github.com/indygreg/apple-platform-rs/blob/main/apple-codesign/src/cli/mod.rs
https://github.com/jveko/zsign-rs/blob/main/crates/zsign/src/verify.rs

Commit linearization

Public SecItemUpdate takes a query/updated attributes and returns only a blocking OSStatus. Apple warns it blocks the calling thread. It documents no cancellation handle, foreground predicate, lifecycle generation compare-and-swap or transaction spanning UIApplication state and securityd. AfterFirstUnlockThisDeviceOnly remains accessible after later locking until restart. The protected-data-will-become-unavailable notification is a lifecycle notification, not an atomic write interlock. A main-thread write delays notification handling; moving the write off-thread still cannot cancel an already dispatched securityd update. Postcheck failure/poisoning can block using a result but cannot prove unchanged stored bytes. Rollback can itself fail and adds another race. Initial candidate must therefore remain disconnected under the user's unchanged absolute no-change invariant. A physical probe can reveal failures, never establish universal absence of the race. No alternate commit-before-cancellation semantics are adopted without explicit decision.

https://developer.apple.com/documentation/security/secitemupdate(_:_:)
https://developer.apple.com/documentation/security/ksecattraccessibleafterfirstunlockthisdeviceonly
https://developer.apple.com/documentation/uikit/uiapplication/protecteddatawillbecomeunavailablenotification
