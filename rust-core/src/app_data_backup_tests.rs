use super::*;
use std::{collections::{BTreeMap, HashMap}, sync::{Arc, Mutex}};
use idevice::{Idevice, services::afc::{MAGIC, opcode::AfcOpcode, packet::{AfcPacket, AfcPacketHeader}}};

fn identity() -> Identity { Identity { bundle_id: "com.test.app".into(), team: "TEAM".into(), application_id: "TEAM.com.test.app".into(), pairing_sha256: "pair".into() } }
fn empty_manifest() -> Manifest { Manifest { version: 1, identity: identity(), entries: ["Documents", "Library"].iter().map(|p| Entry { path: p.to_string(), directory: true, size: 0, sha256: String::new() }).collect() } }
fn archive(path: &Path, m: &Manifest, content: &[u8], extra: Option<(&str, &[u8])>) {
    let mut zip = ZipWriter::new(File::create(path).unwrap());
    let opts = SimpleFileOptions::default();
    for e in &m.entries {
        if e.directory { zip.add_directory(format!("{}/", e.path), opts).unwrap(); }
        else { zip.start_file(&e.path, opts).unwrap(); zip.write_all(content).unwrap(); }
    }
    if let Some((name, bytes)) = extra { zip.start_file(name, opts).unwrap(); zip.write_all(bytes).unwrap(); }
    zip.start_file("mirsa-backup.json", opts).unwrap(); zip.write_all(&serde_json::to_vec(m).unwrap()).unwrap(); zip.finish().unwrap();
}
#[test]
fn archives_fail_before_restore_for_corrupt_hash_extra_entries_and_wrong_device() {
    let tmp = tempfile::tempdir().unwrap(); let path = tmp.path().join("backup.zip");
    let mut m = empty_manifest();
    m.entries.push(Entry { path: "Documents/data".into(), directory: false, size: 4, sha256: hex::encode(Sha256::digest(b"good")) });
    archive(&path, &m, b"good", None);
    let (_, stage) = stage_archive(&path, &identity()).unwrap(); assert_eq!(std::fs::read(stage.path().join("Documents/data")).unwrap(), b"good");
    archive(&path, &m, b"evil", None); assert!(stage_archive(&path, &identity()).is_err());
    archive(&path, &m, b"good", Some(("../outside", b"evil"))); assert!(stage_archive(&path, &identity()).is_err());
    archive(&path, &m, b"good", None); let mut other = identity(); other.pairing_sha256 = "other".into(); assert!(stage_archive(&path, &other).is_err());
    m.entries[2].size = MAX_FILE + 1; archive(&path, &m, b"good", None); assert!(stage_archive(&path, &identity()).is_err());
}
#[test]
fn case_and_unicode_aliases_and_file_parent_collisions_are_rejected() {
    for names in [["Documents/Data", "Documents/data"], ["Documents/é", "Documents/e\u{301}"]] {
        let mut m = empty_manifest();
        for name in names { m.entries.push(Entry { path: name.into(), directory: true, size: 0, sha256: String::new() }); }
        assert!(validate_manifest(&m, &identity()).is_err());
    }
    let mut m = empty_manifest();
    m.entries.push(Entry { path: "Documents/file".into(), directory: false, size: 0, sha256: hex::encode(Sha256::digest(b"")) });
    m.entries.push(Entry { path: "Documents/file/child".into(), directory: true, size: 0, sha256: String::new() });
    assert!(validate_manifest(&m, &identity()).is_err());
}
#[test]
fn legacy_extraction_rejects_traversal_symlinks_and_bombs() {
    let tmp = tempfile::tempdir().unwrap(); let zip_path = tmp.path().join("legacy.zip"); let output = tmp.path().join("output");
    let req = serde_json::json!({"bundle_id":"com.test.app", "archive_path":zip_path}).to_string();
    for name in ["../escape", "com.test.app/../../escape", "/absolute", "Documents/a\\b"] {
        std::fs::create_dir_all(&output).unwrap();
        let mut z = ZipWriter::new(File::create(&zip_path).unwrap()); z.start_file(name, SimpleFileOptions::default()).unwrap(); z.write_all(b"x").unwrap(); z.finish().unwrap();
        assert!(stage_local(&req, output.to_str().unwrap()).is_err());
        assert!(!tmp.path().join("escape").exists());
    }
    let mut z = ZipWriter::new(File::create(&zip_path).unwrap()); z.add_symlink("com.test.app/Documents/link", "/etc/passwd", SimpleFileOptions::default()).unwrap(); z.finish().unwrap();
    assert!(stage_local(&req, output.to_str().unwrap()).is_err());
    let mut z = ZipWriter::new(File::create(&zip_path).unwrap()); z.start_file("com.test.app/Documents/a", SimpleFileOptions::default()).unwrap(); z.write_all(b"good").unwrap(); z.finish().unwrap();
    assert!(stage_local(&req, output.to_str().unwrap()).is_ok()); assert_eq!(std::fs::read(output.join("Documents/a")).unwrap(), b"good");
}

#[derive(Default)]
struct MockFS {
    dirs: BTreeSet<String>, files: BTreeMap<String, Vec<u8>>, links: BTreeSet<String>,
    handles: HashMap<u64, (String, usize)>, next_fd: u64, writes: usize, removes: usize,
    denied: Option<String>, fail_reads: bool, corrupt_writes: bool,
}
impl MockFS {
    fn initial() -> Self { Self { dirs: ["Documents", "Library", "Library/Preferences"].iter().map(|s| s.to_string()).collect(),
        files: [("Documents/data".into(), b"original".to_vec()), ("Library/Preferences/prefs".into(), b"prefs".to_vec())].into_iter().collect(), ..Self::default() } }
    fn response(&mut self, p: &AfcPacket) -> (AfcOpcode, Vec<u8>, Vec<u8>) {
        use AfcOpcode::*;
        let text = |s: &[u8]| String::from_utf8(s.to_vec()).unwrap().trim_end_matches('\0').to_string();
        let status = |e: u64| (Status, e.to_le_bytes().to_vec(), vec![]);
        let word = |offset: usize| u64::from_le_bytes(p.header_payload[offset..offset+8].try_into().unwrap());
        match p.header.operation {
            GetFileInfo => {
                let path = text(&p.header_payload);
                if self.denied.as_ref() == Some(&path) { return status(10); }
                let kind = if self.links.contains(&path) { "S_IFLNK" } else if self.dirs.contains(&path) { "S_IFDIR" } else if self.files.contains_key(&path) { "S_IFREG" } else { return status(8); };
                let size = self.files.get(&path).map(|v| v.len()).unwrap_or(0).to_string();
                let payload = ["st_size", &size, "st_blocks", "1", "st_birthtime", "0", "st_mtime", "0", "st_nlink", "1", "st_ifmt", kind].join("\0") + "\0";
                (Data, vec![], payload.into_bytes())
            }
            ReadDir => {
                let path = text(&p.header_payload); let prefix = format!("{path}/");
                let children: BTreeSet<_> = self.dirs.iter().chain(self.files.keys()).chain(self.links.iter()).filter_map(|s| s.strip_prefix(&prefix)).filter(|s| !s.contains('/')).collect();
                let payload = children.into_iter().collect::<Vec<_>>().join("\0") + "\0";
                (Data, vec![], payload.into_bytes())
            }
            FileOpen => {
                let mode = word(0); let path = text(&p.header_payload[8..]);
                if mode != 1 { self.writes += 1; self.files.insert(path.clone(), vec![]); }
                if !self.files.contains_key(&path) { return status(8); }
                self.next_fd += 1; self.handles.insert(self.next_fd, (path, 0));
                (FileOpenRes, self.next_fd.to_le_bytes().to_vec(), vec![])
            }
            Read => {
                if self.fail_reads { return status(4); }
                let n = word(8) as usize; let (path, offset) = self.handles.get_mut(&word(0)).unwrap();
                let data = &self.files[path]; let end = (*offset + n).min(data.len());
                let bytes = data[*offset..end].to_vec(); *offset = end; (Data, vec![], bytes)
            }
            Write => {
                let (path, _) = &self.handles[&word(0)]; let bytes = self.files.get_mut(path).unwrap();
                bytes.extend_from_slice(&p.payload); if self.corrupt_writes && !bytes.is_empty() { bytes[0] ^= 1; } status(0)
            }
            FileClose => { self.handles.remove(&word(0)); status(0) }
            MakeDir => { self.writes += 1; self.dirs.insert(text(&p.header_payload)); status(0) }
            RenamePath => {
                let mut parts = p.header_payload.split(|b| *b == 0); let old = text(parts.next().unwrap()); let new = text(parts.next().unwrap());
                let bytes = self.files.remove(&old).unwrap(); self.files.insert(new, bytes); self.writes += 1; status(0)
            }
            RemovePath | RemovePathAndContents => { self.removes += 1; status(10) }
            _ => panic!("Unexpected AFC opcode {:?}", p.header.operation),
        }
    }
}
fn mock(fs: MockFS) -> (AfcClient, Arc<Mutex<MockFS>>, tokio::task::JoinHandle<()>) {
    let state = Arc::new(Mutex::new(fs)); let server_state = state.clone();
    let (client, server) = tokio::io::duplex(256 * 1024);
    let task = tokio::spawn(async move {
        let mut device = Idevice::new(Box::new(server), "backup-test");
        while let Ok(p) = AfcPacket::read(&mut device).await {
            let (opcode, header_payload, payload) = server_state.lock().unwrap().response(&p);
            let packet = AfcPacket { header: AfcPacketHeader { magic: MAGIC, entire_len: 40 + header_payload.len() as u64 + payload.len() as u64,
                header_payload_len: 40 + header_payload.len() as u64, packet_num: p.header.packet_num, operation: opcode }, header_payload, payload };
            if device.send_raw(&packet.serialize()).await.is_err() { break; }
        }
    });
    (AfcClient::new(Idevice::new(Box::new(client), "backup-test")), state, task)
}
#[tokio::test]
async fn real_afc_protocol_roundtrip_snapshots_before_non_deleting_restore() {
    let (mut c, fs, server) = mock(MockFS::initial()); let tmp = tempfile::tempdir().unwrap();
    let first = tmp.path().join("first.zip"); snapshot(&mut c, &identity(), &first).await.unwrap();
    let (m, stage) = stage_archive(&first, &identity()).unwrap();
    { let mut f = fs.lock().unwrap(); f.files.insert("Documents/data".into(), b"changed".to_vec()); f.files.insert("Documents/extra".into(), b"keep".to_vec()); }
    let safety = tmp.path().join("safety.zip"); snapshot(&mut c, &identity(), &safety).await.unwrap();
    restore(&mut c, &m, stage.path()).await.unwrap();
    { let f = fs.lock().unwrap(); assert_eq!(f.files["Documents/data"], b"original"); assert_eq!(f.files["Documents/extra"], b"keep"); assert_eq!(f.removes, 0); assert!(f.handles.is_empty()); }
    let (_, saved) = stage_archive(&safety, &identity()).unwrap(); assert_eq!(std::fs::read(saved.path().join("Documents/data")).unwrap(), b"changed");
    // Atomic publication refuses an existing destination rather than clobbering.
    assert!(snapshot(&mut c, &identity(), &first).await.is_err());
    server.abort();
}
#[tokio::test]
async fn denied_symlink_and_interrupted_reads_never_publish_partial_backups() {
    for mode in 0..3 {
        let mut state = MockFS::initial();
        match mode { 0 => state.denied = Some("Library".into()), 1 => { state.links.insert("Documents/link".into()); }, _ => state.fail_reads = true }
        let (mut c, fs, server) = mock(state); let tmp = tempfile::tempdir().unwrap(); let path = tmp.path().join("backup.zip");
        assert!(snapshot(&mut c, &identity(), &path).await.is_err()); assert!(!path.exists());
        assert_eq!(std::fs::read_dir(tmp.path()).unwrap().count(), 0);
        let f = fs.lock().unwrap(); assert_eq!(f.writes, 0); assert!(f.handles.is_empty()); drop(f); server.abort();
    }
}
#[tokio::test]
async fn restore_preflight_rejects_symlinks_before_writes_and_detects_corruption() {
    let (mut c, fs, server) = mock(MockFS::initial()); let tmp = tempfile::tempdir().unwrap(); let path = tmp.path().join("backup.zip");
    snapshot(&mut c, &identity(), &path).await.unwrap(); let (m, staged) = stage_archive(&path, &identity()).unwrap();
    fs.lock().unwrap().links.insert("Library/Preferences".into());
    assert!(restore(&mut c, &m, staged.path()).await.is_err()); assert_eq!(fs.lock().unwrap().writes, 0);
    { let mut f = fs.lock().unwrap(); f.links.clear(); f.corrupt_writes = true; }
    assert!(restore(&mut c, &m, staged.path()).await.is_err()); assert_eq!(fs.lock().unwrap().files["Documents/data"], b"original"); assert_eq!(fs.lock().unwrap().removes, 0);
    server.abort();
}
#[tokio::test]
async fn house_arrest_denial_does_not_become_afc() {
    for success in [false, true] {
        let (client, server) = tokio::io::duplex(4096);
        let task = tokio::spawn(async move {
            let mut d = Idevice::new(Box::new(server), "house-test");
            let length = u32::from_be_bytes(d.read_raw(4).await.unwrap().try_into().unwrap()) as usize;
            let request: plist::Dictionary = plist::from_bytes(&d.read_raw(length).await.unwrap()).unwrap(); assert_eq!(request["Command"].as_string(), Some("VendContainer"));
            let mut reply = plist::Dictionary::new();
            if success { reply.insert("Status".into(), "Complete".into()); }
            else { reply.insert("Error".into(), "InstallationLookupFailed".into()); }
            let mut bytes = Vec::new(); plist::Value::Dictionary(reply).to_writer_binary(&mut bytes).unwrap();
            d.send_raw(&(bytes.len() as u32).to_be_bytes()).await.unwrap(); d.send_raw(&bytes).await.unwrap();
        });
        let result = HouseArrestClient::new(Idevice::new(Box::new(client), "house-test")).vend_container("com.test.app").await;
        assert_eq!(result.is_ok(), success); task.await.unwrap();
    }
}

#[tokio::test]
async fn afc_packet_rejects_oversized_and_underflow_lengths_before_payload_reads() {
    for (entire, header) in [(39, 39), (40, 41), (u64::MAX, 40), (17 * 1024 * 1024, 40)] {
        let (client, mut server) = tokio::io::duplex(128);
        let bytes = AfcPacketHeader { magic: MAGIC, entire_len: entire, header_payload_len: header, packet_num: 0, operation: AfcOpcode::Data }.serialize();
        server.write_all(&bytes).await.unwrap();
        let mut device = Idevice::new(Box::new(client), "bounds-test");
        assert!(AfcPacket::read(&mut device).await.is_err());
    }
}
