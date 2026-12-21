//! Historical install evidence, NEVER authority for a future profile-only install.
//! Hashes below describe our signed upload, not OS-attested installed bytes.
use super::{nested, signed_identity_for_node};
use plist::{Dictionary, Value};
use sha2::{Digest, Sha256};
use std::{collections::{BTreeMap, BTreeSet, HashMap}, fs, io::Read, path::Path};
use base64::Engine;
type Result<T> = std::result::Result<T, &'static str>;
const BAD: &str = "receiptEvidenceUnavailable";
pub(crate) const BLOCKER: &str = "currentInstalledSignatureUnverifiable";
const MAX_RECORD: usize = 1024 * 1024;

fn need(ok: bool) -> Result<()> { if ok { Ok(()) } else { Err(BAD) } }
fn digest(b: &[u8]) -> String { hex::encode(Sha256::digest(b)) }
fn plist64(v: &Value) -> Result<String> {
    let mut b = Vec::new(); v.to_writer_binary(&mut b).map_err(|_| BAD)?;
    need(b.len() <= MAX_RECORD)?;
    Ok(base64::engine::general_purpose::STANDARD.encode(b))
}
fn relative(root: &Path, path: &Path) -> Result<String> {
    path.strip_prefix(root).map_err(|_| BAD)?.to_str().map(str::to_owned).ok_or(BAD)
}
fn text(d: &Dictionary, k: &str) -> Result<String> {
    let v = d.get(k).and_then(Value::as_string).ok_or(BAD)?;
    need(!v.is_empty() && v.len() <= 256)?; Ok(v.to_owned())
}
fn word(b: &[u8], at: usize) -> Result<u32> {
    let end = at.checked_add(4).ok_or(BAD)?;
    Ok(u32::from_be_bytes(b.get(at..end).ok_or(BAD)?.try_into().map_err(|_| BAD)?))
}
// This is signature metadata extraction, NOT signature/chain validation.
fn leaf_fingerprint(cms: &[u8]) -> Result<String> {
    use cms::{content_info::ContentInfo, signed_data::{SignedData, SignerIdentifier}, cert::CertificateChoices};
    use x509_cert::der::{Decode, Encode};
    need(!cms.is_empty() && cms.len() <= 256 * 1024)?;
    let ci = ContentInfo::from_der(cms).map_err(|_| BAD)?;
    need(ci.content_type.to_string() == "1.2.840.113549.1.7.2")?;
    let sd = ci.content.decode_as::<SignedData>().map_err(|_| BAD)?;
    need(sd.signer_infos.0.len() == 1)?;
    let signer = sd.signer_infos.0.iter().next().ok_or(BAD)?;
    // Unsupported identifiers deny capture; no guessed first certificate.
    let SignerIdentifier::IssuerAndSerialNumber(sid) = &signer.sid else { return Err(BAD) };
    let certs = sd.certificates.as_ref().ok_or(BAD)?;
    need(!certs.0.is_empty() && certs.0.len() <= 16)?;
    let mut found = None;
    for c in certs.0.iter() {
        let CertificateChoices::Certificate(c) = c else { return Err(BAD) };
        if c.tbs_certificate.issuer == sid.issuer && c.tbs_certificate.serial_number == sid.serial_number {
            need(found.is_none())?;
            found = Some(digest(&c.to_der().map_err(|_| BAD)?));
        }
    }
    found.ok_or(BAD)
}
fn signature_evidence(b: &[u8]) -> Result<serde_json::Value> {
    need(word(b, 0)? == 0xfade0cc0)?;
    let len = word(b, 4)? as usize; let count = word(b, 8)? as usize;
    need(len <= b.len() && count > 0 && count <= 1024 && 12 + count * 8 <= len)?;
    let b = &b[..len]; let mut ranges = Vec::new(); let mut slots = BTreeSet::new();
    let mut cds = Vec::new(); let mut leaf = None;
    for i in 0..count {
        let slot = word(b, 12 + 8*i)?; let off = word(b, 16 + 8*i)? as usize;
        need(slots.insert(slot) && off >= 12 + count * 8)?;
        let size = word(b, off.checked_add(4).ok_or(BAD)?)? as usize;
        let end = off.checked_add(size).ok_or(BAD)?;
        need(size >= 8 && end <= len && !ranges.iter().any(|&(a,z)| off < z && end > a))?;
        ranges.push((off, end)); let blob = &b[off..end];
        if slot == 0 || (0x1000..0x1006).contains(&slot) {
            need(word(blob, 0)? == 0xfade0c02 && blob.len() >= 44)?;
            let full = match blob[37] {
                1 => { need(blob[36] == 20)?; sha1::Sha1::digest(blob).to_vec() },
                2 => { need(blob[36] == 32)?; Sha256::digest(blob).to_vec() },
                3 => { need(blob[36] == 20)?; Sha256::digest(blob).to_vec() },
                4 => { need(blob[36] == 48)?; sha2::Sha384::digest(blob).to_vec() },
                _ => return Err(BAD),
            };
            cds.push(serde_json::json!({"slot":slot, "hash_type":blob[37],
                "codedirectory_sha256":digest(blob), "cdhash":hex::encode(&full[..20])}));
        }
        if slot == 0x10000 {
            need(word(blob, 0)? == 0xfade0b01)?;
            leaf = Some(leaf_fingerprint(&blob[8..])?);
        }
    }
    need(slots.contains(&0) && !cds.is_empty())?;
    Ok(serde_json::json!({"signature_blob_sha256":digest(b), "code_directories":cds,
        "leaf_certificate_sha256":leaf.ok_or(BAD)?, "cryptographically_validated":false}))
}

fn files(root: &Path) -> Result<BTreeMap<String, (u64, String)>> {
    fn walk(root: &Path, p: &Path, depth: usize, total: &mut u64,
            out: &mut BTreeMap<String, (u64, String)>) -> Result<()> {
        need(depth <= 32 && out.len() < 100_000)?;
        let meta = fs::symlink_metadata(p).map_err(|_| BAD)?;
        need(!meta.file_type().is_symlink())?;
        if meta.is_dir() {
            for e in fs::read_dir(p).map_err(|_| BAD)? {
                walk(root, &e.map_err(|_| BAD)?.path(), depth+1, total, out)?;
            }
        } else {
            need(meta.is_file() && meta.len() <= crate::ipa_editor::IPA_FILE_LIMIT)?;
            *total = total.checked_add(meta.len()).ok_or(BAD)?;
            need(*total <= crate::ipa_editor::IPA_TOTAL_LIMIT)?;
            let mut f = fs::File::open(p).map_err(|_| BAD)?;
            let mut h = Sha256::new(); let mut n = 0u64; let mut buf = [0u8; 65536];
            loop {
                let size = f.read(&mut buf).map_err(|_| BAD)?; if size == 0 { break; }
                n = n.checked_add(size as u64).ok_or(BAD)?; need(n <= meta.len())?;
                h.update(&buf[..size]);
            }
            need(n == meta.len())?;
            need(out.insert(relative(root, p)?, (n, hex::encode(h.finalize()))).is_none())?;
        }
        Ok(())
    }
    let mut out = BTreeMap::new(); walk(root, root, 0, &mut 0, &mut out)?; need(!out.is_empty())?; Ok(out)
}
#[derive(Clone)]
struct Target {
    id: String, version: String, short_version: Option<Value>, entitlements: Dictionary,
}
pub(crate) struct Candidate {
    record: serde_json::Value,
    targets: Vec<Target>,
    inventory: BTreeMap<String, (u64, String)>,
}
impl Candidate {
    pub(crate) fn ids(&self) -> Vec<String> { self.targets.iter().map(|t| t.id.clone()).collect() }
}
// Run before installation on the owned signed snapshot. Failure affects only
// evidence capture, never changes ordinary install authorization or success.
pub(crate) fn prepare(root: &Path, device: &str, team: &str) -> Result<Candidate> {
    need(!device.is_empty() && device.len() <= 256 && !team.is_empty())?;
    let inventory = files(root)?;
    let nodes = nested::inventory_bundles(root, &super::super::Options::default()).map_err(|_| BAD)?;
    let mut targets = Vec::new(); let mut components = Vec::new();
    for node in nodes.iter().filter(|n| !n.framework) {
        let (_, profile, entitlements) = signed_identity_for_node(root, node)?;
        need(profile.team_id() == team)?;
        let d = node.info.as_dictionary().ok_or(BAD)?;
        let p = profile.plist();
        need(p.get("ProvisionedDevices").and_then(Value::as_array).is_some_and(|a|
            a.iter().any(|v| v.as_string() == Some(device))))?;
        let expiry = p.get("ExpirationDate").and_then(Value::as_date)
            .map(std::time::SystemTime::from).ok_or(BAD)?;
        need(expiry > std::time::SystemTime::now())?;
        let certs = p.get("DeveloperCertificates").and_then(Value::as_array).ok_or(BAD)?;
        need(!certs.is_empty() && certs.len() <= 16)?;
        let certs: Vec<String> = certs.iter().map(|c| c.as_data().map(digest).ok_or(BAD)).collect::<Result<_>>()?;
        let executable = relative(root, &node.executable().map_err(|_| BAD)?)?;
        components.push(serde_json::json!({"bundle_id":node.id, "relative_path":relative(root, &node.path)?,
            "executable":executable, "version":text(d, "CFBundleVersion")?,
            "short_version":d.get("CFBundleShortVersionString"), "entitlements_plist":plist64(&Value::Dictionary(entitlements.clone()))?,
            "profile_uuid":text(p, "UUID")?, "profile_sha256":inventory.get(
                &relative(root, &node.path.join("embedded.mobileprovision"))?).ok_or(BAD)?.1,
            "profile_plist":plist64(&Value::Dictionary(p.clone()))?, "authorized_certificate_sha256":certs}));
        targets.push(Target { id:node.id.clone(), version:text(d, "CFBundleVersion")?,
            short_version:d.get("CFBundleShortVersionString").cloned(), entitlements });
    }
    need(!targets.is_empty() && nodes.first().is_some_and(|n| n.path == root))?;
    // Unknown profile-bearing target types cannot be silently omitted.
    let expected_profiles: BTreeSet<_> = nodes.iter().filter(|n| !n.framework)
        .map(|n| relative(root, &n.path.join("embedded.mobileprovision")))
        .collect::<Result<_>>()?;
    let observed_profiles: BTreeSet<_> = inventory.keys().filter(|p|
        Path::new(p).file_name().is_some_and(|s| s == "embedded.mobileprovision"))
        .cloned().collect();
    need(expected_profiles == observed_profiles)?;
    // Every Mach-O, including frameworks, dylibs and executable .bundle code.
    let mut code = BTreeMap::new();
    for name in inventory.keys() {
        let path = root.join(name);
        let mut f = fs::File::open(&path).map_err(|_| BAD)?; let mut magic = [0u8;4];
        if f.read_exact(&mut magic).is_err() { continue; }
        if !matches!(magic, [0xfe,0xed,0xfa,0xce] | [0xce,0xfa,0xed,0xfe] |
            [0xfe,0xed,0xfa,0xcf] | [0xcf,0xfa,0xed,0xfe] |
            [0xca,0xfe,0xba,0xbe] | [0xbe,0xba,0xfe,0xca] |
            [0xca,0xfe,0xba,0xbf] | [0xbf,0xba,0xfe,0xca]) { continue; }
        let slices = crate::ipa_editor::read_signature_slices_ro(&path).map_err(|_| BAD)?;
        need(!slices.is_empty())?;
        let evidence: Vec<_> = slices.iter().map(|s| signature_evidence(s)).collect::<Result<_>>()?;
        let entitlements = nested::read_entitlements_from_path(&path).map_err(|_| BAD)?;
        code.insert(name.clone(), serde_json::json!({"slices":evidence,
            "entitlements_plist":plist64(&Value::Dictionary(entitlements))?,
            "signed_file_sha256":inventory.get(name).ok_or(BAD)?.1}));
    }
    for component in &components {
        let executable = component["executable"].as_str().ok_or(BAD)?;
        let c = code.get(executable).ok_or(BAD)?;
        for slice in c["slices"].as_array().ok_or(BAD)? {
            need(component["authorized_certificate_sha256"].as_array().ok_or(BAD)?
                .contains(&slice["leaf_certificate_sha256"]))?;
        }
    }
    need(!code.is_empty())?;
    let record = serde_json::json!({"schema":1, "kind":"historicalFullInstallOnly",
        "device_binding":digest(device.as_bytes()), "team":team, "components":components,
        "signed_output_code":code, "file_count":inventory.len(),
        "signed_output_inventory_sha256":digest(&serde_json::to_vec(&inventory).map_err(|_| BAD)?),
        "current_installed_signature_verified":false, "profile_only_eligible":false,
        "blocker":BLOCKER});
    need(serde_json::to_vec(&record).map_err(|_| BAD)?.len() <= MAX_RECORD)?;
    Ok(Candidate { record, targets, inventory })
}
fn observe(targets: &[Target], apps: &HashMap<String, Value>) -> Result<()> {
    let expected: BTreeSet<_> = targets.iter().map(|t| t.id.as_str()).collect();
    need(!expected.is_empty() && expected.len() == targets.len())?;
    // Reject malformed, duplicate, extra, or contradictory nested observations.
    fn visit(id: &str, v: &Value, expected: &BTreeSet<&str>,
             seen: &mut BTreeSet<String>, all: &mut HashMap<String, Value>, depth: usize) -> Result<()> {
        need(depth <= 32 && expected.contains(id) && seen.insert(id.to_owned()))?;
        let d = v.as_dictionary().ok_or(BAD)?;
        need(d.get("CFBundleIdentifier").and_then(Value::as_string) == Some(id))?;
        if let Some(old) = all.insert(id.to_owned(), v.clone()) { need(old == *v)?; }
        if let Some(plugins) = d.get("PlugIns") {
            match plugins {
                Value::Dictionary(p) => for (id,v) in p { visit(id, v, expected, seen, all, depth+1)?; },
                Value::Array(p) => for v in p {
                    let id = v.as_dictionary().and_then(|d| d.get("CFBundleIdentifier")).and_then(Value::as_string).ok_or(BAD)?;
                    visit(id, v, expected, seen, all, depth+1)?;
                },
                _ => return Err(BAD),
            }
        }
        Ok(())
    }
    let mut all = HashMap::new();
    for (id, v) in apps { visit(id, v, &expected, &mut BTreeSet::new(), &mut all, 0)?; }
    need(all.len() == expected.len())?;
    for t in targets {
        let d = all.get(&t.id).and_then(Value::as_dictionary).ok_or(BAD)?;
        need(d.get("Entitlements").and_then(Value::as_dictionary) == Some(&t.entitlements))?;
        need(d.get("CFBundleVersion").and_then(Value::as_string) == Some(t.version.as_str()))?;
        need(d.get("CFBundleShortVersionString") == t.short_version.as_ref())?;
    }
    Ok(())
}
// A historical record is minted only after daemon Complete + fresh exact Lookup.
// No recovery from the candidate bundle if Lookup omits nested entries.
pub(crate) fn finish(mut c: Candidate, root: &Path, apps: &HashMap<String, Value>,
                     completed: bool) -> Result<String> {
    need(completed)?; observe(&c.targets, apps)?; need(files(root)? == c.inventory)?;
    c.record["installation_proxy_complete"] = true.into();
    c.record["post_install_lookup_exact"] = true.into();
    c.record["completed_at"] = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_err(|_| BAD)?.as_secs().into();
    let record = serde_json::to_string(&c.record).map_err(|_| BAD)?;
    need(record.len() <= MAX_RECORD)?; Ok(record)
}
pub(crate) fn storage_key(device: &str, bundle: &str, team: &str) -> String {
    format!("mirsa.installReceipt66.{}", digest(&serde_json::to_vec(&(device,bundle,team)).expect("string tuple")))
}
// Deliberately no caller-supplied 'verified' flag, no receipt-only success path.
// Existing Mirsa self-renewal is a separate, unchanged policy.
pub(crate) fn eligibility(receipt: Option<&str>) -> serde_json::Value {
    serde_json::json!({"eligible":false, "requires_full_wifi_install":true,
        "reason":if receipt.is_some() { BLOCKER } else { "installReceiptUnavailable" }})
}

#[cfg(test)]
mod tests {
    use super::*;
    fn fixture() -> (Vec<Target>, HashMap<String,Value>) {
        let mut ent = Dictionary::new();
        ent.insert("application-identifier".into(), "TEAM.example.app".into());
        ent.insert("com.apple.developer.team-identifier".into(), "TEAM".into());
        ent.insert("unexpected-but-preserved".into(), Value::Array(vec!["exact".into()]));
        let targets = ["example.app", "example.app.extension"].iter().map(|id|
            Target { id:(*id).into(), version:"17".into(), short_version:Some("1.2".into()), entitlements:ent.clone() })
            .collect::<Vec<_>>();
        let apps = targets.iter().map(|t| {
            let mut d = Dictionary::new();
            d.insert("CFBundleIdentifier".into(), t.id.clone().into());
            d.insert("CFBundleVersion".into(), t.version.clone().into());
            d.insert("CFBundleShortVersionString".into(), "1.2".into());
            d.insert("Entitlements".into(), Value::Dictionary(t.entitlements.clone()));
            (t.id.clone(), Value::Dictionary(d))
        }).collect();
        (targets, apps)
    }
    #[test] fn no_receipt_or_any_historical_record_can_authorize_generic_renewal() {
        for value in [None, Some(""), Some("null"), Some("{}"), Some("not-json"),
            Some(r#"{"profile_only_eligible":true,"current_installed_signature_verified":true}"#)] {
            let result = eligibility(value);
            assert_eq!(result["eligible"], false);
            assert_eq!(result["requires_full_wifi_install"], true);
            if value.is_some() { assert_eq!(result["reason"], BLOCKER); }
            else { assert_eq!(result["reason"], "installReceiptUnavailable"); }
        }
    }
    #[test] fn storage_binding_separates_device_bundle_team_without_ambiguity() {
        let key = storage_key("D", "B", "T");
        assert_eq!(key, storage_key("D", "B", "T"));
        for other in [storage_key("X","B","T"),storage_key("D","X","T"),storage_key("D","B","X"),
            storage_key("DB","","T"),storage_key("D","BT","")] { assert_ne!(key,other); }
        assert!(!key.contains("example"));
    }
    #[test] fn lookup_exact_full_entitlements_and_every_target_are_required() {
        let (targets, apps) = fixture(); assert!(observe(&targets,&apps).is_ok());
        for id in apps.keys() {
            let mut missing = apps.clone(); missing.remove(id);
            assert!(observe(&targets, &missing).is_err());
            for key in ["CFBundleIdentifier","CFBundleVersion","CFBundleShortVersionString","Entitlements"] {
                let mut changed = apps.clone();
                changed.get_mut(id).unwrap().as_dictionary_mut().unwrap().remove(key);
                assert!(observe(&targets, &changed).is_err(), "{id} {key}");
                let mut changed = apps.clone();
                changed.get_mut(id).unwrap().as_dictionary_mut().unwrap().insert(key.into(), "wrong".into());
                assert!(observe(&targets, &changed).is_err(), "{id} {key}");
            }
            // Even non-identity entitlements must match, not a familiar-key subset.
            for change in [0,1,2] {
                let mut changed = apps.clone();
                let e = changed.get_mut(id).unwrap().as_dictionary_mut().unwrap()
                    .get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap();
                match change {
                    0 => { e.remove("unexpected-but-preserved"); },
                    1 => { e.insert("unexpected-but-preserved".into(), true.into()); },
                    _ => { e.insert("new-grant".into(), true.into()); },
                }
                assert!(observe(&targets,&changed).is_err());
            }
        }
        let mut extra = apps.clone(); extra.insert("unrelated".into(), true.into());
        assert!(observe(&targets,&extra).is_err());
        let mut duplicate = targets.clone(); duplicate.push(targets[0].clone());
        assert!(observe(&duplicate,&apps).is_err());
        assert!(observe(&[],&HashMap::new()).is_err());
    }
    #[test] fn nested_lookup_is_exact_without_candidate_reconstruction() {
        let (targets, mut apps) = fixture();
        let child = apps.remove("example.app.extension").unwrap();
        let mut plugins = Dictionary::new(); plugins.insert("example.app.extension".into(),child.clone());
        apps.get_mut("example.app").unwrap().as_dictionary_mut().unwrap().insert("PlugIns".into(), plugins.into());
        assert!(observe(&targets,&apps).is_ok());
        apps.insert("example.app.extension".into(),child.clone());
        assert!(observe(&targets,&apps).is_ok()); // identical independent reports only
        let d = apps.get_mut("example.app.extension").unwrap().as_dictionary_mut().unwrap();
        d.insert("CFBundleVersion".into(),"changed".into());
        assert!(observe(&targets,&apps).is_err());
        let (_,mut apps) = fixture();
        apps.get_mut("example.app").unwrap().as_dictionary_mut().unwrap().insert("PlugIns".into(),
            Value::Array(vec![child.clone(),child]));
        assert!(observe(&targets,&apps).is_err()); // duplicate ambiguous nested entries
        let (_,mut apps) = fixture();
        let mut extra=Dictionary::new();extra.insert("unexpected".into(),true.into());
        apps.get_mut("example.app").unwrap().as_dictionary_mut().unwrap().insert("PlugIns".into(),extra.into());
        assert!(observe(&targets,&apps).is_err());
    }
    #[test] fn accepted_install_missing_lookup_or_changed_snapshot_never_mints() {
        let dir=tempfile::tempdir().unwrap(); let root=dir.path();
        fs::write(root.join("Resource"),b"original").unwrap();
        let (targets,apps)=fixture();
        let candidate=|| Candidate { record:serde_json::json!({"kind":"historicalFullInstallOnly",
            "profile_only_eligible":false,"current_installed_signature_verified":false}),
            targets:targets.clone(),inventory:files(root).unwrap() };
        assert!(finish(candidate(),root,&apps,false).is_err());
        assert!(finish(candidate(),root,&HashMap::new(),true).is_err());
        let before=candidate();fs::write(root.join("Resource"),b"modified").unwrap();
        assert!(finish(before,root,&apps,true).is_err());
        let record=finish(candidate(),root,&apps,true).unwrap();
        let parsed:serde_json::Value=serde_json::from_str(&record).unwrap();
        assert_eq!(parsed["installation_proxy_complete"],true);
        assert_eq!(parsed["post_install_lookup_exact"],true);
        assert_eq!(parsed["current_installed_signature_verified"],false);
        assert_eq!(eligibility(Some(&record))["eligible"],false);
    }
    #[test] fn whole_file_inventory_covers_resources_nested_code_and_names() {
        let dir=tempfile::tempdir().unwrap();let root=dir.path();
        fs::write(root.join("main"),b"code").unwrap();
        fs::create_dir(root.join("Frameworks")).unwrap();
        fs::write(root.join("Frameworks/nested.dylib"),b"nested code").unwrap();
        fs::write(root.join("resource"),b"content").unwrap();
        let before=files(root).unwrap(); assert_eq!(before.len(),3);
        fs::rename(root.join("resource"),root.join("renamed")).unwrap();
        assert_ne!(before,files(root).unwrap());
        fs::write(root.join("Frameworks/nested.dylib"),b"changed").unwrap();
        assert_ne!(before,files(root).unwrap());
        #[cfg(unix)] {
            std::os::unix::fs::symlink(root.join("main"),root.join("link")).unwrap();
            assert!(files(root).is_err());
        }
    }
    fn signature() -> Vec<u8> {
        let cms=include_bytes!("../tests/cms-fixtures/valid-test.der");
        let cd_off=28usize; let cms_off=cd_off+44; let len=cms_off+8+cms.len();
        let mut b=vec![0u8;len];
        for (offset,value) in [(0,0xfade0cc0u32),(4,len as u32),(8,2),(12,0),(16,cd_off as u32),
            (20,0x10000),(24,cms_off as u32),(cd_off,0xfade0c02),(cd_off+4,44),
            (cms_off,0xfade0b01),(cms_off+4,(8+cms.len()) as u32)] {
            b[offset..offset+4].copy_from_slice(&value.to_be_bytes());
        }
        b[cd_off+36]=32;b[cd_off+37]=2;b[cms_off+8..].copy_from_slice(cms);b
    }
    #[test] fn signature_hash_metadata_is_not_cryptographic_or_installed_validation() {
        let b=signature();let evidence=signature_evidence(&b).unwrap();
        assert_eq!(evidence["cryptographically_validated"],false);
        assert_eq!(evidence["code_directories"][0]["codedirectory_sha256"],digest(&b[28..72]));
        assert_eq!(evidence["code_directories"][0]["cdhash"],hex::encode(&Sha256::digest(&b[28..72])[..20]));
        assert_eq!(evidence["leaf_certificate_sha256"].as_str().unwrap().len(),64);
        for n in 0..b.len() {
            assert!(signature_evidence(&b[..n]).is_err(),"{n}");
        }
        let mut changed=b.clone();changed[28+37]=255;assert!(signature_evidence(&changed).is_err());
        let mut changed=b.clone();changed[24..28].copy_from_slice(&28u32.to_be_bytes());
        assert!(signature_evidence(&changed).is_err());
        let mut changed=b.clone();changed[20..24].copy_from_slice(&0u32.to_be_bytes());
        assert!(signature_evidence(&changed).is_err());
    }
}


#[cfg(test)]
mod capture_tests {
    use super::*;
    fn ent(id:&str)->Dictionary {
        let mut e=Dictionary::new();
        e.insert("application-identifier".into(),format!("TEAM.{id}").into());
        e.insert("com.apple.developer.team-identifier".into(),"TEAM".into());
        e.insert("get-task-allow".into(),false.into()); e
    }
    // Deliberately NOT cryptographically valid installation fixtures.
    // prepare() only records signed-output metadata; no OS/trust claim follows.
    fn profile(id:&str)->Vec<u8> {
        use cms::{content_info::ContentInfo,signed_data::SignedData,cert::CertificateChoices};
        use x509_cert::der::{asn1::OctetString,Decode,Encode};
        let mut ci=ContentInfo::from_der(include_bytes!("../tests/cms-fixtures/valid-test.der")).unwrap();
        let mut sd=ci.content.decode_as::<SignedData>().unwrap();
        let mut p=Dictionary::new();
        p.insert("TeamIdentifier".into(),Value::Array(vec!["TEAM".into()]));
        p.insert("UUID".into(),format!("PROFILE.{id}").into());
        p.insert("ProvisionedDevices".into(),Value::Array(vec!["DEVICE".into()]));
        p.insert("ExpirationDate".into(),Value::Date((std::time::SystemTime::now()+std::time::Duration::from_secs(86400)).into()));
        p.insert("Entitlements".into(),Value::Dictionary(ent(id)));
        let certs=sd.certificates.as_ref().unwrap().0.iter().filter_map(|c| {
            let CertificateChoices::Certificate(c)=c else {return None};
            Some(Value::Data(c.to_der().unwrap()))
        }).collect();
        p.insert("DeveloperCertificates".into(),Value::Array(certs));
        let mut b=Vec::new();Value::Dictionary(p).to_writer_xml(&mut b).unwrap();
        sd.encap_content_info.econtent=Some(x509_cert::der::Any::from_der(
            &OctetString::new(b).unwrap().to_der().unwrap()).unwrap());
        ci.content=x509_cert::der::Any::from_der(&sd.to_der().unwrap()).unwrap();ci.to_der().unwrap()
    }
    fn code(id:&str)->Vec<u8> {
        let cms=include_bytes!("../tests/cms-fixtures/valid-test.der");
        let mut cd=vec![0;44];cd[0..4].copy_from_slice(&0xfade0c02u32.to_be_bytes());
        cd[4..8].copy_from_slice(&44u32.to_be_bytes());cd[36]=32;cd[37]=2;
        let mut xml=Vec::new();Value::Dictionary(ent(id)).to_writer_xml(&mut xml).unwrap();
        let wrap=|magic:u32,b:&[u8]| {
            let mut v=magic.to_be_bytes().to_vec();
            v.extend_from_slice(&((8+b.len()) as u32).to_be_bytes());v.extend_from_slice(b);v
        };
        let blobs=[(0u32,cd),(5,wrap(0xfade7171,&xml)),(0x10000,wrap(0xfade0b01,cms))];
        let mut sb=vec![0;12+blobs.len()*8];let mut at=sb.len();
        sb[0..4].copy_from_slice(&0xfade0cc0u32.to_be_bytes());
        sb[8..12].copy_from_slice(&(blobs.len() as u32).to_be_bytes());
        for (i,(slot,b)) in blobs.iter().enumerate() {
            sb[12+i*8..16+i*8].copy_from_slice(&slot.to_be_bytes());
            sb[16+i*8..20+i*8].copy_from_slice(&(at as u32).to_be_bytes());
            sb.extend_from_slice(b);at+=b.len();
        }
        sb[4..8].copy_from_slice(&(at as u32).to_be_bytes());
        let mut macho=vec![0;48];
        macho[0..4].copy_from_slice(&0xfeedfacfu32.to_le_bytes());
        macho[16..20].copy_from_slice(&1u32.to_le_bytes());
        macho[20..24].copy_from_slice(&16u32.to_le_bytes());
        macho[32..36].copy_from_slice(&0x1du32.to_le_bytes());
        macho[36..40].copy_from_slice(&16u32.to_le_bytes());
        macho[40..44].copy_from_slice(&48u32.to_le_bytes());
        macho[44..48].copy_from_slice(&(sb.len() as u32).to_le_bytes());
        macho.extend_from_slice(&sb);macho
    }
    fn bundle(path:&Path,id:&str,profiled:bool) {
        fs::create_dir_all(path).unwrap();
        let mut d=Dictionary::new();
        for (k,v) in [("CFBundleIdentifier",id),("CFBundleExecutable","Main"),("CFBundleVersion","17"),("CFBundleShortVersionString","1.2")] {
            d.insert(k.into(),v.into());
        }
        Value::Dictionary(d).to_file_xml(path.join("Info.plist")).unwrap();
        fs::write(path.join("Main"),code(id)).unwrap();
        if profiled {fs::write(path.join("embedded.mobileprovision"),profile(id)).unwrap();}
    }
    #[test] fn historical_capture_inventories_all_nested_code_and_exact_profile_targets() {
        let dir=tempfile::tempdir().unwrap();let root=dir.path().join("Test.app");
        bundle(&root,"example.main",true);
        bundle(&root.join("PlugIns/Ext.appex"),"example.main.ext",true);
        bundle(&root.join("Watch/Watch.app"),"example.watch",true);
        bundle(&root.join("Frameworks/Test.framework"),"example.framework",false);
        bundle(&root.join("Resources/Executable.bundle"),"example.bundle",false);
        fs::write(root.join("Frameworks/test.dylib"),code("example.dylib")).unwrap();
        fs::write(root.join("Resource"),b"sealed content").unwrap();
        let c=prepare(&root,"DEVICE","TEAM").unwrap();
        assert_eq!(c.targets.len(),3);
        assert_eq!(c.record["signed_output_code"].as_object().unwrap().len(),6);
        assert_eq!(c.record["components"].as_array().unwrap().len(),3);
        assert!(c.record["signed_output_code"]["Frameworks/Test.framework/Main"].is_object());
        assert!(c.record["signed_output_code"]["Resources/Executable.bundle/Main"].is_object());
        assert!(c.record["signed_output_code"]["Frameworks/test.dylib"].is_object());
        assert!(prepare(&root,"WRONG","TEAM").is_err());
        assert!(prepare(&root,"DEVICE","WRONG").is_err());
        let apps=c.targets.iter().map(|t| {
            let mut d=Dictionary::new();
            d.insert("CFBundleIdentifier".into(),t.id.clone().into());
            d.insert("CFBundleVersion".into(),t.version.clone().into());
            d.insert("CFBundleShortVersionString".into(),t.short_version.clone().unwrap());
            d.insert("Entitlements".into(),t.entitlements.clone().into());
            (t.id.clone(),d.into())
        }).collect();
        let receipt=finish(c,&root,&apps,true).unwrap();
        assert_eq!(eligibility(Some(&receipt))["eligible"],false);
        fs::write(root.join("Resources/Executable.bundle/embedded.mobileprovision"),profile("example.bundle")).unwrap();
        assert!(prepare(&root,"DEVICE","TEAM").is_err()); // unknown profile-bearing node
    }
}

