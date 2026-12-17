//! Process-private provenance for opt-in extract/pack pairs.
//! Never accepts caller-provided digests or uses timestamps as byte identity.
use super::*;
use sha2::{Digest, Sha256};
use std::sync::{Mutex, OnceLock};

pub(super) struct HashingReader<R> { inner: R, hash: Sha256 }
impl<R> HashingReader<R> {
    pub(super) fn new(inner: R) -> Self { Self { inner, hash: Sha256::new() } }
    pub(super) fn digest(&self) -> [u8; 32] { self.hash.clone().finalize().into() }
}
impl<R: Read> Read for HashingReader<R> {
    fn read(&mut self, bytes: &mut [u8]) -> io::Result<usize> {
        let n = self.inner.read(bytes)?;
        self.hash.update(&bytes[..n]);
        Ok(n)
    }
}
#[derive(Clone)]
pub(super) struct Entry { pub index: usize, pub digest: [u8; 32], pub size: u64, pub method: zip::CompressionMethod, pub compressed_size: u64 }
pub(super) struct Provenance {
    root: PathBuf,
    archive: ZipArchive<File>,
    entries: BTreeMap<PathBuf, Entry>,
    bytes: u64,
    pub(super) source_totals: SourceTotals,
}
fn registry() -> &'static Mutex<Vec<Provenance>> {
    static REGISTRY: OnceLock<Mutex<Vec<Provenance>>> = OnceLock::new();
    REGISTRY.get_or_init(|| Mutex::new(Vec::new()))
}
pub(super) fn snapshot(mut source: File) -> Result<File> {
    let size = source.metadata().map_err(err)?.len();
    if size > IPA_FILE_LIMIT { return Err("Source archive exceeds snapshot limit".into()); }
    // tempfile is unlinked immediately on Unix (including iOS); its descriptor
    // is never exposed through JSON or an attacker-controlled workspace path.
    let mut private = tempfile::tempfile().map_err(err)?;
    let copied = io::copy(&mut source.by_ref().take(IPA_FILE_LIMIT + 1), &mut private).map_err(err)?;
    if copied != size { return Err("Source archive changed during snapshot".into()); }
    private.seek(SeekFrom::Start(0)).map_err(err)?;
    Ok(private)
}
pub(super) fn remember(root: &Path, source: File, entries: BTreeMap<PathBuf, Entry>, source_totals: SourceTotals) -> Result<()> {
    let root = fs::canonicalize(root).map_err(err)?;
    let bytes = source.metadata().map_err(err)?.len();
    let archive = ZipArchive::new(source).map_err(err)?;
    let mut all = registry().lock().map_err(|_| "Archive provenance lock poisoned")?;
    all.retain(|p| p.root != root && p.root.is_dir());
    // Bounded disk/metadata retention, no per-file sidecars. Eviction only
    // removes an optimization: a later pack always falls back to rewriting.
    while !all.is_empty() && (all.len() >= 2 || all.iter().map(|p| p.bytes).sum::<u64>() + bytes > IPA_FILE_LIMIT) {
        all.remove(0);
    }
    all.push(Provenance { root, archive, entries, bytes, source_totals });
    Ok(())
}
pub(super) struct Lease(Option<Provenance>);
impl std::ops::Deref for Lease {
    type Target = Provenance;
    fn deref(&self) -> &Provenance { self.0.as_ref().unwrap() }
}
impl std::ops::DerefMut for Lease {
    fn deref_mut(&mut self) -> &mut Provenance { self.0.as_mut().unwrap() }
}
impl Drop for Lease {
    fn drop(&mut self) {
        if let Some(p) = self.0.take() {
            if !p.root.is_dir() { return; }
            if let Ok(mut all) = registry().lock() {
                all.retain(|old| old.root != p.root && old.root.is_dir());
                while !all.is_empty() && (all.len() >= 2 || all.iter().map(|p| p.bytes).sum::<u64>() + p.bytes > IPA_FILE_LIMIT) {
                    all.remove(0);
                }
                all.push(p);
            }
        }
    }
}
pub(super) fn release(root: &Path) -> Result<()> {
    let root = fs::canonicalize(root).unwrap_or_else(|_| root.to_owned());
    let mut all = registry().lock().map_err(|_| "Archive provenance lock poisoned")?;
    all.retain(|p| p.root != root && p.root.is_dir());
    Ok(())
}
pub(super) fn take(root: &Path) -> Result<Option<Lease>> {
    let root = fs::canonicalize(root).map_err(err)?;
    let mut all = registry().lock().map_err(|_| "Archive provenance lock poisoned")?;
    Ok(all.iter().position(|p| p.root == root).map(|i| Lease(Some(all.remove(i)))))
}
pub(super) fn check_cancel(path: &Path) -> Result<()> {
    if !path.as_os_str().is_empty() && path.try_exists().map_err(err)? {
        return Err("Archive packing cancelled".into());
    }
    Ok(())
}
fn open_regular(path: &Path) -> Result<File> {
    let mut options = fs::OpenOptions::new();
    options.read(true);
    #[cfg(unix)] {
        use std::os::unix::fs::OpenOptionsExt;
        options.custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK);
    }
    let file = options.open(path).map_err(err)?;
    if !file.metadata().map_err(err)?.is_file() { return Err("Expected regular archive resource".into()); }
    Ok(file)
}
# [derive(Clone, Default)]
pub(super) struct SourceTotals {
    pub counts: [u64; 3], pub compressed: [u64; 3], pub expanded: [u64; 3],
}
impl SourceTotals {
    pub(super) fn add(&mut self, method: zip::CompressionMethod, compressed: u64, expanded: u64) {
        let bin = match method { zip::CompressionMethod::Stored => 0, zip::CompressionMethod::Deflated => 1, _ => 2 };
        self.counts[bin] += 1; self.compressed[bin] += compressed; self.expanded[bin] += expanded;
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum CopyOutcome { Copied, Missing, SizeChanged, ContentChanged, NameChanged }
impl CopyOutcome {
    pub(super) fn index(self) -> usize { self as usize }
}
impl Provenance {
    pub(super) fn original_entry(&self, root: &Path, path: &Path) -> Option<&Entry> {
        self.entries.get(path.strip_prefix(root).ok()?)
    }
    pub(super) fn copy_unchanged<W: io::Write + Seek>(
        &mut self, root: &Path, path: &Path, name: &str, mode: u32,
        writer: &mut ZipWriter<W>, cancellation: &Path,
    ) -> Result<CopyOutcome> {
        let rel = path.strip_prefix(root).map_err(err)?;
        let Some(entry) = self.entries.get(rel) else { return Ok(CopyOutcome::Missing); };
        let mut file = open_regular(path)?;
        if file.metadata().map_err(err)?.len() != entry.size { return Ok(CopyOutcome::SizeChanged); }
        let mut hash = Sha256::new();
        let mut buffer = vec![0; 1 << 20];
        let mut count = 0u64;
        loop {
            check_cancel(cancellation)?;
            let n = file.read(&mut buffer).map_err(err)?;
            if n == 0 { break; }
            count += n as u64;
            if count > entry.size { return Ok(CopyOutcome::SizeChanged); }
            hash.update(&buffer[..n]);
        }
        if count != entry.size || <[u8; 32]>::from(hash.finalize()) != entry.digest { return Ok(CopyOutcome::ContentChanged); }
        let source = self.archive.by_index(entry.index).map_err(err)?;
        // Only identical canonical names can reuse their original stream.
        // Renames/additions/deletions are governed by the actual workspace walk.
        if source.name() != name { return Ok(CopyOutcome::NameChanged); }
        let date = source.last_modified().unwrap_or_default();
        writer.raw_copy_file_touch(source, date, Some(mode & 0o777)).map_err(err)?;
        Ok(CopyOutcome::Copied)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    static TEST_LOCK: Mutex<()> = Mutex::new(());
    fn fixture(path: &Path) {
        let mut zip = ZipWriter::new(File::create(path).unwrap());
        let options = SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated).unix_permissions(0o755);
        for (name, data) in [
            ("Payload/A.app/data.txt", (0..200_000).map(|i| (i % 251) as u8).collect::<Vec<_>>()),
            ("Payload/A.app/Binary", [vec![0xcf,0xfa,0xed,0xfe], vec![0x5b; 40_000]].concat()),
            ("Payload/A.app/Info.plist", b"original plist".to_vec()),
            ("Payload/A.app/deleted", b"delete me".to_vec()),
        ] {
            zip.start_file(name, options).unwrap();
            zip.write_all(&data).unwrap();
        }
        zip.finish().unwrap();
    }
    fn compressed(path: &Path, name: &str) -> (Vec<u8>, u32, u64, u32) {
        let bytes = fs::read(path).unwrap();
        let mut z = ZipArchive::new(Cursor::new(&bytes)).unwrap();
        let f = z.by_name(name).unwrap();
        let start = f.data_start() as usize;
        (bytes[start..start + f.compressed_size() as usize].to_vec(), f.crc32(), f.size(), f.unix_mode().unwrap() & 0o777)
    }
    fn reusable(input: &Path, root: &Path) {
        super::super::extract_zip_options(input, root, false, true).unwrap();
    }
    fn repack(root: &Path, out: &Path) {
        super::super::pack_options(root, out, 0, true, Path::new("")).unwrap();
    }
    // Models signing: a large compressed executable changes in place while
    // resource streams remain byte-identical. Timings are host-only, not iOS.
    #[test]
    fn compressed_signing_mutation_methods_sizes_and_rewrite_reasons() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let t = tempfile::tempdir().unwrap();
        let input = t.path().join("input.ipa");
        let mut random = vec![0; 1 << 20];
        let mut state = 123456789u32;
        for b in &mut random { state ^= state << 13; state ^= state >> 17; state ^= state << 5; *b = state as u8; }
        // Alternating entropy and zeros gives a realistic ~2:1 expansion,
        // unlike tiny repeated-text fixtures.
        let mut block = random; block.extend(vec![0; 1 << 20]);
        let mut z = ZipWriter::new(File::create(&input).unwrap());
        let options = SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated).compression_level(Some(1));
        for name in ["Payload/A.app/Binary", "Payload/A.app/resource"] {
            z.start_file(name, options).unwrap();
            for _ in 0..8 { z.write_all(&block).unwrap(); }
        }
        z.finish().unwrap();
        let root = t.path().join("tree");
        reusable(&input, &root);
        let binary = root.join("Payload/A.app/Binary");
        let mut file = fs::OpenOptions::new().write(true).open(&binary).unwrap();
        file.seek(SeekFrom::Start(4096)).unwrap(); file.write_all(b"signed mutation").unwrap(); drop(file);
        for addon in [false, true] {
        if addon { fs::write(root.join("Payload/A.app/addon.dylib"), b"new addon").unwrap(); }
        let baseline = t.path().join(format!("baseline-{addon}.ipa"));
        let start = std::time::Instant::now();
        super::super::pack_options(&root, &baseline, 0, false, Path::new("")).unwrap();
        eprintln!("archive44 host benchmark legacy-store addon={} seconds={:.3} input={} output={}", addon, start.elapsed().as_secs_f64(), input.metadata().unwrap().len(), baseline.metadata().unwrap().len());
        for level in [0, 1, 6] {
            let mut lease = take(&root).unwrap().unwrap();
            let SourceTotals { counts, compressed: compressed_sizes, expanded } = &lease.source_totals;
            assert_eq!(*counts, [0, 2, 0]);
            assert!(compressed_sizes[1] < expanded[1] * 3 / 4);
            let mut scratch = ZipWriter::new(Cursor::new(Vec::new()));
            assert_eq!(lease.copy_unchanged(&root, &binary, "Payload/A.app/Binary", 0o644, &mut scratch, Path::new("")).unwrap(), CopyOutcome::ContentChanged);
            drop(lease);
            let out = t.path().join(format!("out-{addon}-{level}.ipa"));
            let start = std::time::Instant::now();
            super::super::pack_options(&root, &out, level, true, Path::new("")).unwrap();
            eprintln!("archive44 host benchmark addon={} level={} seconds={:.3} input={} output={}", addon, level, start.elapsed().as_secs_f64(), input.metadata().unwrap().len(), out.metadata().unwrap().len());
            assert_eq!(compressed(&input, "Payload/A.app/resource").0, compressed(&out, "Payload/A.app/resource").0);
            let mut zip = ZipArchive::new(File::open(&out).unwrap()).unwrap();
            let expected = zip::CompressionMethod::Deflated;
            assert_eq!(zip.by_name("Payload/A.app/Binary").unwrap().compression(), expected);
            let verify = t.path().join(format!("verify-{addon}-{level}"));
            super::super::extract_zip(&out, &verify).unwrap();
            assert_eq!(fs::read(verify.join("Payload/A.app/Binary")).unwrap(), fs::read(&binary).unwrap());
        }
        }
        release(&root).unwrap();
    }
    #[test]
    fn production_mixed_reuse_modified_macho_plist_rename_delete() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let t = tempfile::tempdir().unwrap();
        let input = t.path().join("in.ipa"); fixture(&input);
        let root = t.path().join("tree"); reusable(&input, &root);
        let data = root.join("Payload/A.app/data.txt");
        #[cfg(unix)] {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&data, fs::Permissions::from_mode(0o640)).unwrap();
        }
        // Same size tamper must not pass byte identity, even when timestamps
        // or inode numbers have not changed.
        let binary = root.join("Payload/A.app/Binary");
        let mut b = fs::read(&binary).unwrap(); b[100] ^= 1; fs::write(binary, b.clone()).unwrap();
        fs::write(root.join("Payload/A.app/Info.plist"), b"changed plist!").unwrap();
        fs::rename(root.join("Payload/A.app/deleted"), root.join("Payload/A.app/renamed")).unwrap();
        let output = t.path().join("out.ipa"); repack(&root, &output);
        let old = compressed(&input, "Payload/A.app/data.txt");
        let new = compressed(&output, "Payload/A.app/data.txt");
        assert_eq!(old.0, new.0); assert_eq!(old.1, new.1); assert_eq!(old.2, new.2);
        #[cfg(unix)] assert_eq!(new.3, 0o640);
        let mut z = ZipArchive::new(File::open(&output).unwrap()).unwrap();
        assert!(z.by_name("Payload/A.app/deleted").is_err());
        assert!(z.by_name("Payload/A.app/renamed").is_ok());
        let mut actual = Vec::new(); z.by_name("Payload/A.app/Binary").unwrap().read_to_end(&mut actual).unwrap();
        assert_eq!(actual, b);
        assert_eq!(z.by_name("Payload/A.app/Binary").unwrap().compression(), zip::CompressionMethod::Stored);
        assert_eq!(z.by_name("Payload/A.app/Info.plist").unwrap().compression(), zip::CompressionMethod::Stored);
        let verify = t.path().join("verified");
        super::super::extract_zip(&output, &verify).unwrap();
        assert_eq!(fs::read(verify.join("Payload/A.app/Binary")).unwrap(), b);
        assert!(output.metadata().unwrap().len() < 100_000);
    }
    #[test]
    fn original_path_mutation_cannot_poison_private_source() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let t = tempfile::tempdir().unwrap(); let input = t.path().join("in.ipa"); fixture(&input);
        let before = compressed(&input, "Payload/A.app/data.txt");
        let root = t.path().join("tree"); reusable(&input, &root);
        fs::write(&input, b"overwritten source archive").unwrap();
        let out = t.path().join("out.ipa"); repack(&root, &out);
        assert_eq!(compressed(&out, "Payload/A.app/data.txt").0, before.0);
    }
    #[test]
    fn signer_crc_guards_actual_packed_bytes_without_a_second_binary_read() {
        let _lock = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        for mutate in [false, true] {
            let t = tempfile::tempdir().unwrap();
            let root = t.path().join("root");
            fs::create_dir_all(root.join("Payload/A.app")).unwrap();
            let binary = root.join("Payload/A.app/Main");
            let mut d = vec![0u8; 512];
            fn u32w(d: &mut [u8], a: usize, v: u32) { d[a..a+4].copy_from_slice(&v.to_le_bytes()); }
            fn u64w(d: &mut [u8], a: usize, v: u64) { d[a..a+8].copy_from_slice(&v.to_le_bytes()); }
            for (a,v) in [(0,0xfeedfacf),(4,0x100000c),(12,2),(16,3),(20,160)] { u32w(&mut d,a,v); }
            for (a,name,off,size) in [(32,"__TEXT",0,512),(104,"__LINKEDIT",512,0)] {
                u32w(&mut d,a,0x19); u32w(&mut d,a+4,72);
                d[a+8..a+8+name.len()].copy_from_slice(name.as_bytes());
                u64w(&mut d,a+32,4096); u64w(&mut d,a+40,off); u64w(&mut d,a+48,size);
            }
            for (a,v) in [(176,0x1d),(180,16),(184,512)] { u32w(&mut d,a,v); }
            fs::write(&binary, d).unwrap();
            let entitlements = plist::Dictionary::new();
            let config = apple_codesign_quick::MachOSigningConfig::new("test.crc", "TEAM", &entitlements, None);
            apple_codesign_quick::sign_macho_file(&binary, &config).unwrap();
            let signed = fs::read(&binary).unwrap();
            if mutate {
                let mut changed = signed.clone(); changed[256] ^= 0x55;
                fs::write(&binary, changed).unwrap();
            }
            let output = t.path().join("out.ipa");
            let result = super::super::pack_options(&root, &output, 0, false, Path::new(""));
            if mutate {
                assert!(result.unwrap_err().contains("changed after signing"));
                assert!(!output.exists());
            } else {
                result.unwrap();
                let mut zip = ZipArchive::new(File::open(output).unwrap()).unwrap();
                let mut actual = Vec::new();
                zip.by_name("Payload/A.app/Main").unwrap().read_to_end(&mut actual).unwrap();
                assert_eq!(actual, signed);
            }
            assert!(apple_codesign_quick::macho::take_signed_write_crc(&binary).is_none());
        }
    }

    #[test]
    fn initial_crc_corruption_rejected_no_provenance_or_tree() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let t = tempfile::tempdir().unwrap(); let input = t.path().join("in.ipa"); fixture(&input);
        let mut bytes = fs::read(&input).unwrap();
        let mut z = ZipArchive::new(Cursor::new(&bytes)).unwrap();
        let offset = z.by_name("Payload/A.app/data.txt").unwrap().data_start() as usize;
        drop(z); bytes[offset + 4] ^= 0x55; fs::write(&input, bytes).unwrap();
        let root = t.path().join("tree");
        assert!(super::super::extract_zip_options(&input, &root, false, true).is_err());
        assert!(!root.exists());
    }
    #[test]
    fn traversal_links_duplicate_paths_rejected() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        for name in ["../outside", "/absolute", "Payload/A.app/../bad"] {
            // relative() deliberately permits CurDir but not ParentDir.
            let t = tempfile::tempdir().unwrap(); let input = t.path().join("bad.zip");
            let mut z = ZipWriter::new(File::create(&input).unwrap());
            z.start_file(name, SimpleFileOptions::default()).unwrap(); z.write_all(b"x").unwrap(); z.finish().unwrap();
            assert!(super::super::extract_zip_options(&input, &t.path().join("tree"), false, true).is_err());
        }
        let t = tempfile::tempdir().unwrap(); let input = t.path().join("bad.zip");
        let mut z = ZipWriter::new(File::create(&input).unwrap());
        z.add_symlink("Payload/A.app/link", "/etc/passwd", SimpleFileOptions::default()).unwrap(); z.finish().unwrap();
        assert!(super::super::extract_zip_options(&input, &t.path().join("tree"), false, true).is_err());
        let input = t.path().join("duplicate.zip");
        let mut z = ZipWriter::new(File::create(&input).unwrap());
        for name in ["Payload/A.app/file", "Payload/A.app/FILE"] {
            z.start_file(name, SimpleFileOptions::default()).unwrap(); z.write_all(b"x").unwrap();
        }
        z.finish().unwrap();
        assert!(super::super::extract_zip_options(&input, &t.path().join("tree2"), false, true).is_err());
    }
    #[test]
    fn cancelled_pack_is_atomic_and_legacy_fallback_works() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let t = tempfile::tempdir().unwrap(); let input = t.path().join("in.ipa"); fixture(&input);
        let root = t.path().join("tree"); reusable(&input, &root);
        let cancel = t.path().join("cancel"); fs::write(&cancel, b"").unwrap();
        let out = t.path().join("out.ipa");
        assert!(super::super::pack_options(&root, &out, 0, true, &cancel).is_err()); assert!(!out.exists());
        assert_eq!(fs::read_dir(t.path()).unwrap().count(), 3);
        // A retry retains trusted provenance; it never downgrades to a
        // full rewrite merely because a prior output was cancelled.
        repack(&root, &out);
        let mut z = ZipArchive::new(File::open(&out).unwrap()).unwrap();
        assert_eq!(z.by_name("Payload/A.app/data.txt").unwrap().compression(), zip::CompressionMethod::Deflated);
        drop(z);
        let prior = fs::read(&out).unwrap();
        assert!(super::super::pack_options(&root, &out, 6, true, Path::new("")).is_err());
        assert_eq!(fs::read(&out).unwrap(), prior);
    }
    #[test]
    fn actual_json_contract_and_proof_leave_full_provenance_intact() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        fn request(value: serde_json::Value) -> serde_json::Value {
            let text = CString::new(value.to_string()).unwrap();
            let response = unsafe { super::super::al_ipa_editor_run(text.as_ptr()) };
            let owned = unsafe { CString::from_raw(response) };
            serde_json::from_slice(owned.as_bytes()).unwrap()
        }
        let t = tempfile::tempdir().unwrap(); let input = t.path().join("in.ipa"); fixture(&input);
        let root = t.path().join("full");
        assert_eq!(request(serde_json::json!({"operation":"extract","input":input,"output":root,"reuse_compressed_entries":true}))["ok"], true);
        let partial = t.path().join("partial");
        assert_eq!(request(serde_json::json!({"operation":"extract_proof","input":input,"output":partial,"order":["Binary"]}))["ok"], true);
        let out = t.path().join("out.ipa");
        let result = request(serde_json::json!({"operation":"pack","input":root,"output":out,"store_entries":true,"reuse_compressed_entries":true}));
        assert_eq!(result["ok"], true);
        assert!(result["diagnostics"].as_array().unwrap().iter().any(|v| v.as_str().unwrap().contains("raw-copy=4 rewrite=0")));
        assert_eq!(compressed(&input,"Payload/A.app/data.txt").0, compressed(&out,"Payload/A.app/data.txt").0);
        let retry = t.path().join("retry.ipa");
        assert_eq!(request(serde_json::json!({"operation":"pack","input":root,"output":retry,"store_entries":true,"reuse_compressed_entries":true}))["ok"], true);
        assert_eq!(compressed(&input,"Payload/A.app/data.txt").0, compressed(&retry,"Payload/A.app/data.txt").0);
        assert_eq!(request(serde_json::json!({"operation":"release_archive_reuse","input":root}))["ok"], true);
        assert!(take(&root).unwrap().is_none());
    }
    #[test]
    fn selective_proof_crc_scope_and_missing_paths() {
        let t = tempfile::tempdir().unwrap(); let input = t.path().join("in.ipa"); fixture(&input);
        let root = t.path().join("proof");
        super::super::extract_proof(&input, &root, &["Binary".into()]).unwrap();
        assert!(root.join("Payload/A.app/Info.plist").is_file());
        assert!(root.join("Payload/A.app/Binary").is_file());
        assert!(!root.join("Payload/A.app/data.txt").exists());
        assert!(super::super::extract_proof(&input, &t.path().join("missing"), &["absent".into()]).is_err());
        assert!(!t.path().join("missing").exists());
        for path in ["../outside", "/absolute", "a/../../bad", "."] {
            assert!(super::super::extract_proof(&input, &t.path().join("unsafe"), &[path.into()]).is_err());
        }
        let mut bytes = fs::read(&input).unwrap();
        let mut z = ZipArchive::new(Cursor::new(&bytes)).unwrap();
        let offset = z.by_name("Payload/A.app/data.txt").unwrap().data_start() as usize;
        drop(z); bytes[offset + 4] ^= 0x55; fs::write(&input, &bytes).unwrap();
        // Skipped payload is NOT decompressed. Names/headers are still checked.
        super::super::extract_proof(&input, &t.path().join("skipped"), &["Binary".into()]).unwrap();
        assert!(super::super::extract_proof(&input, &t.path().join("badcrc"), &["data.txt".into()]).is_err());
        assert!(!t.path().join("badcrc").exists());
    }
    #[test]
    fn selected_stored_crc_failure_is_cleaned() {
        let t = tempfile::tempdir().unwrap(); let input = t.path().join("bad.ipa");
        let mut z = ZipWriter::new(File::create(&input).unwrap());
        for (name, bytes) in [("Payload/A.app/Info.plist", b"plist".as_slice()), ("Payload/A.app/Binary", b"binary".as_slice())] {
            z.start_file(name, SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored)).unwrap();
            z.write_all(bytes).unwrap();
        }
        z.finish().unwrap();
        let mut bytes = fs::read(&input).unwrap();
        let mut z = ZipArchive::new(Cursor::new(&bytes)).unwrap();
        let at = z.by_name("Payload/A.app/Binary").unwrap().data_start() as usize;
        drop(z); bytes[at] ^= 1; fs::write(&input, bytes).unwrap();
        let root = t.path().join("tree");
        assert!(super::super::extract_proof(&input, &root, &["Binary".into()]).is_err());
        assert!(!root.exists());
        assert!(super::super::extract_zip_options(&input, &root, false, true).is_err());
        assert!(!root.exists());
    }
    #[test]
    fn exact_duplicate_and_header_mismatch_rejected_before_writes() {
        let t = tempfile::tempdir().unwrap(); let input = t.path().join("bad.zip");
        let mut z = ZipWriter::new(File::create(&input).unwrap());
        for name in ["Payload/A.app/Info.plist", "Payload/A.app/file", "Payload/A.app/FILE"] {
            z.start_file(name, SimpleFileOptions::default()).unwrap(); z.write_all(b"entry").unwrap();
        }
        z.finish().unwrap();
        let original = fs::read(&input).unwrap(); let mut bytes = original.clone();
        for part in bytes.windows(4).enumerate().filter_map(|(i,b)| (b==b"FILE").then_some(i)).collect::<Vec<_>>() {
            bytes[part..part+4].copy_from_slice(b"file");
        }
        fs::write(&input, bytes).unwrap();
        let root = t.path().join("duplicate");
        assert!(super::super::extract_proof(&input, &root, &[]).is_err()); assert!(!root.exists());
        // Mutate only local spelling, leaving the central safe spelling intact.
        let mut bytes = original;
        let at = bytes.windows(4).position(|b| b == b"file").unwrap(); bytes[at] = b'x';
        fs::write(&input, bytes).unwrap();
        assert!(super::super::extract_proof(&input, &t.path().join("mismatch"), &[]).is_err());
    }
    #[test]
    fn proof_rejects_multiple_apps_and_symlink_ancestors_and_bombs() {
        for kind in 0..3 {
            let t = tempfile::tempdir().unwrap(); let input = t.path().join("bad.zip");
            let mut z = ZipWriter::new(File::create(&input).unwrap());
            z.start_file("Payload/A.app/Info.plist", SimpleFileOptions::default()).unwrap(); z.write_all(b"plist").unwrap();
            if kind == 0 {
                z.start_file("Payload/B.app/Info.plist", SimpleFileOptions::default()).unwrap(); z.write_all(b"plist").unwrap();
            } else if kind == 1 {
                z.add_symlink("Payload/A.app/dir", "/tmp", SimpleFileOptions::default()).unwrap();
            } else {
                z.start_file("Payload/A.app/bomb", SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated)).unwrap();
                z.write_all(&vec![0; 4 << 20]).unwrap();
            }
            z.finish().unwrap();
            let root = t.path().join("out");
            assert!(super::super::extract_proof(&input, &root, &[]).is_err()); assert!(!root.exists());
        }
    }
    #[test]
    fn legacy_extract_pack_modes_unchanged() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let t = tempfile::tempdir().unwrap(); let input = t.path().join("in.ipa"); fixture(&input);
        let root = t.path().join("tree"); super::super::extract_zip(&input, &root).unwrap();
        for level in [0, 6] {
            let out = t.path().join(format!("out{level}.ipa"));
            super::super::pack(&root, &out, level).unwrap();
            let mut z = ZipArchive::new(File::open(&out).unwrap()).unwrap();
            assert_eq!(z.by_name("Payload/A.app/data.txt").unwrap().compression(),
                if level == 0 { zip::CompressionMethod::Stored } else { zip::CompressionMethod::Deflated });
        }
    }
    #[cfg(unix)]
    #[test]
    fn replaced_workspace_symlink_fails_without_output() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let t = tempfile::tempdir().unwrap(); let input = t.path().join("in.ipa"); fixture(&input);
        let root = t.path().join("tree"); reusable(&input, &root);
        let path = root.join("Payload/A.app/data.txt"); fs::remove_file(&path).unwrap();
        std::os::unix::fs::symlink(&input, &path).unwrap();
        let out = t.path().join("out.ipa");
        assert!(super::super::pack_options(&root, &out, 0, true, Path::new("")).is_err());
        assert!(!out.exists());
    }
}

// zip 2.x indexes its central directory by name. Inspect framing too, so an
// exact duplicate hidden by that index cannot evade whole-archive validation.
// This supplements (never replaces) the pinned parser and never inflates data.
pub(super) fn validate_headers<R: Read + Seek>(zip: &mut ZipArchive<R>, source: &mut File) -> Result<()> {
    let length = source.metadata().map_err(err)?.len();
    let central = zip.central_directory_start();
    source.seek(SeekFrom::Start(central)).map_err(err)?;
    let mut count = 0usize;
    loop {
        let mut fixed = [0u8; 46];
        source.read_exact(&mut fixed[..4]).map_err(err)?;
        if fixed[..4] != [0x50, 0x4b, 0x01, 0x02] { break; }
        source.read_exact(&mut fixed[4..]).map_err(err)?;
        count += 1;
        if count > ENTRY_LIMIT { return Err("Too many archive headers".into()); }
        let n = u16::from_le_bytes([fixed[28], fixed[29]]) as u64;
        let x = u16::from_le_bytes([fixed[30], fixed[31]]) as u64;
        let c = u16::from_le_bytes([fixed[32], fixed[33]]) as u64;
        let end = source.stream_position().map_err(err)?.checked_add(n+x+c).ok_or("Archive header overflow")?;
        if end > length { return Err("Truncated central archive header".into()); }
        source.seek(SeekFrom::Start(end)).map_err(err)?;
    }
    if count != zip.len() { return Err("Duplicate or inconsistent archive entry count".into()); }
    let mut ranges = Vec::new();
    for i in 0..zip.len() {
        let f = zip.by_index(i).map_err(err)?;
        let start = f.header_start();
        let data = f.data_start();
        let end = data.checked_add(f.compressed_size()).ok_or("Archive entry overflow")?;
        if end > central || start >= data { return Err("Archive entry outside data region".into()); }
        source.seek(SeekFrom::Start(f.central_header_start() + 28)).map_err(err)?;
        let mut n = [0; 2]; source.read_exact(&mut n).map_err(err)?;
        let n = u16::from_le_bytes(n) as usize;
        source.seek(SeekFrom::Start(f.central_header_start() + 46)).map_err(err)?;
        let mut central_name = vec![0; n]; source.read_exact(&mut central_name).map_err(err)?;
        source.seek(SeekFrom::Start(start)).map_err(err)?;
        let mut local = [0; 30]; source.read_exact(&mut local).map_err(err)?;
        let n = u16::from_le_bytes([local[26], local[27]]) as usize;
        let mut local_name = vec![0; n]; source.read_exact(&mut local_name).map_err(err)?;
        if central_name != local_name { return Err("Local and central archive names differ".into()); }
        ranges.push((start, end));
    }
    ranges.sort_unstable();
    if ranges.windows(2).any(|p| p[0].1 > p[1].0) { return Err("Overlapping archive entries".into()); }
    Ok(())
}

#[derive(serde::Serialize, serde::Deserialize)]
struct SnapshotEntry62 {
    name: PathBuf, index: usize, digest: [u8;32], size: u64, method: u16, compressed_size: u64,
}
#[derive(serde::Serialize, serde::Deserialize)]
struct Snapshot62 { version: u32, pin: String, entries: Vec<SnapshotEntry62> }

/// Per-file CoW avoids recursively locking a whole directory in clonefile(2).
/// Unsupported filesystems get a correct ordinary copy, never a hard link.
fn clone_tree62(source: &Path, dest: &Path) -> Result<()> {
    let root_metadata = fs::symlink_metadata(source).map_err(err)?;
    if !root_metadata.is_dir() || root_metadata.file_type().is_symlink() {
        return Err("Snapshot tree must be a real directory".into());
    }
    fresh_dir(dest)?;
    let mut paths = Vec::new();
    walk(source, &mut paths)?;
    paths.sort();
    for path in paths {
        let rel = path.strip_prefix(source).map_err(err)?;
        relative(rel.to_str().ok_or("Invalid snapshot name")?)?;
        let out = dest.join(rel);
        let metadata = fs::symlink_metadata(&path).map_err(err)?;
        if metadata.is_dir() { fs::create_dir_all(&out).map_err(err)?; continue; }
        #[allow(unused_mut)]
        let mut cloned = false;
        #[cfg(target_vendor = "apple")] {
            use std::os::unix::ffi::OsStrExt;
            let src = CString::new(path.as_os_str().as_bytes()).map_err(err)?;
            let dst = CString::new(out.as_os_str().as_bytes()).map_err(err)?;
            // SAFETY: both C strings remain live. Files were checked by walk;
            // the private snapshot is not concurrently mutated by app code.
            cloned = unsafe { libc::clonefile(src.as_ptr(), dst.as_ptr(), 1) } == 0;
        }
        if !cloned { fs::copy(&path, &out).map_err(err)?; }
        fs::set_permissions(&out, metadata.permissions()).map_err(err)?;
    }
    Ok(())
}

fn restore_snapshot62(input: &Path, dest: &Path, cache: &Path, pin: &str) -> Result<()> {
    let metadata = cache.join("manifest.json");
    let file = open_regular(&metadata)?;
    if file.metadata().map_err(err)?.len() > 32 << 20 { return Err("Snapshot manifest too large".into()); }
    let saved: Snapshot62 = serde_json::from_reader(file).map_err(err)?;
    if saved.version != 1 || saved.pin != pin || saved.entries.len() > ENTRY_LIMIT {
        return Err("Snapshot identity mismatch".into());
    }
    clone_tree62(&cache.join("tree"), dest)?;
    let mut paths = Vec::new();
    walk(dest, &mut paths)?;
    let actual_files = paths.iter().filter(|p| p.is_file()).count();
    if actual_files != saved.entries.len() { return Err("Snapshot entry count mismatch".into()); }
    let source = snapshot(open_regular(input)?)?;
    let mut headers = source.try_clone().map_err(err)?;
    let mut zip = ZipArchive::new(source.try_clone().map_err(err)?).map_err(err)?;
    validate_zip(&mut zip)?;
    validate_headers(&mut zip, &mut headers)?;
    let mut entries = BTreeMap::new();
    let mut totals = SourceTotals::default();
    let mut buffer = vec![0u8; 1 << 20];
    for saved in saved.entries {
        let name = relative(saved.name.to_str().ok_or("Invalid snapshot entry")?)?;
        let path = dest.join(&name);
        let mut file = open_regular(&path)?;
        if file.metadata().map_err(err)?.len() != saved.size { return Err("Snapshot size mismatch".into()); }
        let mut hash = Sha256::new();
        loop {
            let n = file.read(&mut buffer).map_err(err)?;
            if n == 0 { break; }
            hash.update(&buffer[..n]);
        }
        if <[u8;32]>::from(hash.finalize()) != saved.digest { return Err("Snapshot digest mismatch".into()); }
        let original = zip.by_index(saved.index).map_err(err)?;
        if relative(original.name())? != name || original.size() != saved.size ||
            original.compression().to_u16() != saved.method || original.compressed_size() != saved.compressed_size {
            return Err("Snapshot source entry mismatch".into());
        }
        let method = original.compression();
        totals.add(method, saved.compressed_size, saved.size);
        let entry = Entry { index: saved.index, digest: saved.digest, size: saved.size, method, compressed_size: saved.compressed_size };
        if entries.insert(name, entry).is_some() { return Err("Duplicate snapshot entry".into()); }
    }
    remember(dest, source, entries, totals)
}

/// Cache is an app-private reconstructible artifact. Never an editing workspace.
/// Every restored file is hash-verified once before any injection or signing.
pub(super) fn extract_cached(input: &Path, dest: &Path, cache_root: &Path, pin: &str) -> Result<()> {
    if pin.len() != 64 || !pin.bytes().all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase()) {
        return Err("Invalid snapshot source pin".into());
    }
    if dest.exists() { return Err("Extraction destination must not exist".into()); }
    fs::create_dir_all(cache_root).map_err(err)?;
    if fs::symlink_metadata(cache_root).map_err(err)?.file_type().is_symlink() {
        return Err("Snapshot cache must not be a link".into());
    }
    let cache = cache_root.join(pin);
    let started = std::time::Instant::now();
    if cache.exists() {
        if restore_snapshot62(input, dest, &cache, pin).is_ok() {
            diagnostic_line(format!("[mirsa-time] snapshot62 hit seconds={:.6} integrity=sha256", started.elapsed().as_secs_f64()));
            return Ok(());
        }
        // Only our new job workspace is removed. Do not silently delete saved
        // snapshots; the storage screen exposes cache size and explicit deletion.
        if dest.exists() { fs::remove_dir_all(dest).map_err(err)?; }
        release(dest)?;
        diagnostic_line("[mirsa-time] snapshot62 invalid fallback=full-extract".into());
    }
    extract_zip_options(input, dest, false, true)?;
    if !cache.exists() {
        let staged = tempfile::tempdir_in(cache_root).map_err(err)?;
        let tree = staged.path().join("tree");
        clone_tree62(dest, &tree)?;
        let provenance = take(dest)?.ok_or("Missing snapshot provenance")?;
        let entries = provenance.entries.iter().map(|(name, e)| SnapshotEntry62 {
            name: name.clone(), index: e.index, digest: e.digest, size: e.size,
            method: e.method.to_u16(), compressed_size: e.compressed_size,
        }).collect();
        let manifest = Snapshot62 { version: 1, pin: pin.into(), entries };
        fs::write(staged.path().join("manifest.json"), serde_json::to_vec(&manifest).map_err(err)?).map_err(err)?;
        fs::rename(staged.path(), &cache).map_err(err)?;
        diagnostic_line(format!("[mirsa-time] snapshot62 created seconds={:.6}", started.elapsed().as_secs_f64()));
    }
    Ok(())
}

#[cfg(test)]
mod snapshot62_tests {
    use super::*;
    use std::io::Write;
    fn fixture(path: &Path) {
        let mut zip = ZipWriter::new(File::create(path).unwrap());
        let opt = SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
        for (name, data) in [
            ("Payload/A.app/Info.plist", b"plist".to_vec()),
            ("Payload/A.app/Binary", (0..8 << 20).map(|i| ((i * 17 + i / 251) % 256) as u8).collect()),
            ("Payload/A.app/Resource.dat", (0..2 << 20).map(|i| ((i * 31 + i / 127) % 256) as u8).collect()),
        ] {
            zip.start_file(name, opt).unwrap(); zip.write_all(&data).unwrap();
        }
        zip.finish().unwrap();
    }
    #[test]
    fn persistent_snapshot62_clone_isolation_corruption_and_raw_reuse() {
        let tmp = tempfile::tempdir().unwrap();
        let input = tmp.path().join("input.ipa");
        let cache = tmp.path().join("cache");
        let cold = tmp.path().join("cold");
        let warm = tmp.path().join("warm");
        let third = tmp.path().join("third");
        fixture(&input);
        let pin = format!("{:x}", Sha256::digest(fs::read(&input).unwrap()));
        let start = std::time::Instant::now();
        extract_cached(&input,&cold,&cache,&pin).unwrap();
        let first = start.elapsed();
        release(&cold).unwrap(); // Simulates a process restart, not just in-memory reuse.
        let start = std::time::Instant::now();
        extract_cached(&input,&warm,&cache,&pin).unwrap();
        let second = start.elapsed();
        fs::write(warm.join("Payload/A.app/Info.plist"),b"modified").unwrap();
        assert_eq!(fs::read(cache.join(&pin).join("tree/Payload/A.app/Info.plist")).unwrap(),b"plist");
        let output = tmp.path().join("out.ipa");
        pack_options(&warm,&output,0,true,Path::new("")).unwrap();
        let mut out = ZipArchive::new(File::open(&output).unwrap()).unwrap();
        let mut source = ZipArchive::new(File::open(&input).unwrap()).unwrap();
        let a = out.by_name("Payload/A.app/Binary").unwrap();
        let b = source.by_name("Payload/A.app/Binary").unwrap();
        assert_eq!(a.compression(), b.compression());
        assert_eq!(a.crc32(), b.crc32());
        assert_eq!(a.compressed_size(), b.compressed_size());
        // A corrupt cached tree is never signed. Fallback restores source bytes.
        fs::write(cache.join(&pin).join("tree/Payload/A.app/Info.plist"),b"bad!!").unwrap();
        extract_cached(&input,&third,&cache,&pin).unwrap();
        assert_eq!(fs::read(third.join("Payload/A.app/Info.plist")).unwrap(),b"plist");
        assert!(extract_cached(&input,&tmp.path().join("invalid"),&cache,"../escape").is_err());
        println!("snapshot62 host cold={:.4}s warm={:.4}s bytes={} (ordinary-copy Linux, not APFS)",first.as_secs_f64(),second.as_secs_f64(),fs::metadata(output).unwrap().len());
        release(&warm).unwrap();release(&third).unwrap();
    }
    #[cfg(unix)]
    #[test]
    fn snapshot62_rejects_symlink_tree() {
        let tmp=tempfile::tempdir().unwrap();
        let src=tmp.path().join("src");fs::create_dir(&src).unwrap();
        let link=tmp.path().join("link");std::os::unix::fs::symlink(&src,&link).unwrap();
        assert!(clone_tree62(&link,&tmp.path().join("out")).is_err());
    }
}
