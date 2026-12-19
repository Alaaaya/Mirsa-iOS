//! Method capabilities are read-only. Shared eligibility uses exact resolved
//! bundled dependency identities, never a filename guess. Missing/inherited
//! rpaths and ambiguous resolutions fail closed, not "best effort".
use super::*;
use serde::Serialize;

fn thin(path: &Path, library: bool) -> Result<()> {
    let bytes = read_macho_ro(path)?;
    if bytes.get(..4) != Some(&[0xcf, 0xfa, 0xed, 0xfe]) {
        return Err("shared_unsupported_fat_or_abi".into());
    }
    macho(bytes, library).map(|_| ())
}
fn reachable(
    app: &Path,
    id: &str,
    edges: &BTreeMap<String, Vec<Option<String>>>,
    active: &mut HashSet<String>,
    done: &mut HashSet<String>,
    libraries: &mut HashSet<String>,
    depth: usize,
) -> Result<()> {
    if depth > 128 || done.len() > 4096 { return Err("shared_graph_limit".into()); }
    if active.contains(id) { return Err("shared_dependency_cycle".into()); }
    if done.contains(id) { return Ok(()); }
    let path = app.join(relative(id)?);
    // Filetype, full command bounds, encryption and generic arm64 checked before
    // exposing any candidate. Even a different unsupported reachable dependency
    // disables this optimization rather than silently losing a process slice.
    thin(&path, depth != 0)?;
    active.insert(id.into());
    if let Some(deps) = edges.get(id) {
        for target in deps {
            let target = target.as_ref().ok_or("shared_unresolved_or_ambiguous_dependency")?;
            libraries.insert(target.clone());
            reachable(app,target,edges,active,done,libraries,depth+1)?;
        }
    }
    active.remove(id);
    done.insert(id.into());
    Ok(())
}
pub(super) fn shared_candidates(app: &Path, processes: &[String]) -> Result<Vec<String>> {
    tweak_targets::checked_ipa_tree(app)?;
    let app = fs::canonicalize(app).map_err(err)?;
    let targets = tweak_targets::targets(&app)?;
    if processes.len() < 2 || processes.len() > 65 { return Err("shared_requires_main_and_extension".into()); }
    let mut seen = HashSet::new();
    for id in processes {
        if !seen.insert(id) { return Err("duplicate_process_target".into()); }
        if !targets.iter().any(|t|t.id == *id && matches!(t.kind.as_str(),"main"|"extension")) {
            return Err("shared_requires_process_targets".into());
        }
    }
    if !processes.iter().any(|p|targets.iter().any(|t|t.id == *p && t.kind == "main"))
        || !processes.iter().any(|p|targets.iter().any(|t|t.id == *p && t.kind == "extension")) {
        return Err("shared_requires_main_and_extension".into());
    }
    let mut edges:BTreeMap<String, Vec<Option<String>>> = BTreeMap::new();
    for library in existing_libraries::graph(&app)? {
        if !matches!(library.kind.as_str(),"load"|"reexport") { continue; }
        // A library's executable-relative path is process-context dependent.
        // Existing graph inspection intentionally has no inherited process context.
        // Never treat its root-app resolution as proof for an extension.
        let resolved = if library.load_path.starts_with("@executable_path/")
            && !targets.iter().any(|t| t.id == library.owner && matches!(t.kind.as_str(),"main"|"extension")) {
            None
        } else { library.bundled_path };
        edges.entry(library.owner).or_default().push(resolved);
    }
    let mut common:Option<HashSet<String>> = None;
    for process in processes {
        let mut libraries = HashSet::new();
        reachable(&app, process, &edges, &mut HashSet::new(), &mut HashSet::new(), &mut libraries,0)?;
        common = Some(match common { None => libraries, Some(c) => c.intersection(&libraries).cloned().collect() });
    }
    let mut result:Vec<_> = common.unwrap_or_default().into_iter().collect();
    result.sort();
    if result.is_empty() { return Err("shared_no_common_dependency".into()); }
    Ok(result)
}
#[derive(Serialize)]
struct Method { id: &'static str, enabled: bool, reason: Option<&'static str> }
#[derive(Serialize)]
struct Candidate { id:String, label:String, processes:Vec<String> }
pub(super) fn capabilities(app:&Path,out:&Path)->Result<()> { capabilities_for(app,&[],out) }
pub(super) fn capabilities_for(app:&Path,items:&[tweak_targets::Injection],out:&Path)->Result<()> {
    if items.len()>64{return Err("capability_item_limit".into())}
    let targets = tweak_targets::targets(app)?;
    if targets.len()>128 {return Err("capability_target_limit".into())}
    let main=targets.iter().find(|t|t.kind=="main").ok_or("Missing main target")?;
    let extensions:Vec<_>=targets.iter().filter(|t|t.kind=="extension").collect();
    if extensions.len()>64{return Err("capability_extension_limit".into())}
    let mut scratch = if items.is_empty() { None } else { Some(CapabilityScratch::new(app)?) };
    // The same verified app graph applies to every imported component. Build
    // each main/extension pair once, rather than once per tweak and pair.
    let shared_pairs: Vec<_> = extensions.iter().map(|extension| {
        target_checkpoint()?;
        let processes = vec![main.id.clone(), extension.id.clone()];
        let candidates = shared_candidates(app, &processes);
        target_checkpoint()?;
        Ok((processes, candidates))
    }).collect::<Result<_>>()?;
    let mut components=Vec::new();
    for item in items {
        target_checkpoint()?;
        let mut methods=Vec::new();
        let mut eligible=serde_json::Map::new();
        for method in ["direct","load_control","separate_extension"] {
            let mut ids=Vec::new();let mut reason=None;
            for target in &targets {
                target_checkpoint()?;
                if method=="load_control" && target.kind=="framework" {continue}
                if method=="separate_extension" && target.kind!="extension" {continue}
                let mut probe=item.clone();probe.method=Some(method.into());
                probe.target=target.id.clone();probe.targets=vec![target.id.clone()];probe.shared_target=None;
                match scratch.as_mut().ok_or("Missing capability workspace")?.probe(&probe)? {Ok(())=>ids.push(target.id.clone()),Err(e)=>reason=Some(e)}
            }
            let enabled=!ids.is_empty();
            methods.push(serde_json::json!({"id":method,"enabled":enabled,"reason":if enabled{None}else{reason.or(Some("no_eligible_targets".into()))}}));
            eligible.insert(method.into(),serde_json::json!(ids));
        }
        let mut verified=Vec::new();let mut shared_reason=None;
        // Each actual main+appex pair is inspected independently. Unselected
        // extensions cannot hide valid shared targets. No combinatorial subsets.
        for (processes, candidates) in &shared_pairs {
            target_checkpoint()?;
            match candidates {
                Ok(candidates)=>for id in candidates {
                    let mut probe=item.clone();probe.method=Some("shared_library".into());
                    probe.target=main.id.clone();probe.targets=processes.clone();probe.shared_target=Some(id.clone());
                    match scratch.as_mut().ok_or("Missing capability workspace")?.probe(&probe)? {
                        Ok(())=>verified.push(Candidate{id:id.clone(),label:id.clone(),processes:processes.clone()}),
                        Err(e)=>shared_reason=Some(e)
                    }
                },
                Err(e)=>shared_reason=Some(e.clone())
            }
        }
        let enabled=!verified.is_empty();
        methods.insert(2,serde_json::json!({"id":"shared_library","enabled":enabled,"reason":if enabled{None}else{shared_reason.or(Some("shared_requires_main_and_extension".into()))}}));
        components.push(serde_json::json!({"id":item.id,"methods":methods,"eligibleTargets":eligible,"sharedCandidates":verified}));
    }
    let targets = tweak_targets::targets(app)?;
    let processes:Vec<_> = targets.iter().filter(|t|matches!(t.kind.as_str(),"main"|"extension")).map(|t|t.id.clone()).collect();
    let has_extension = targets.iter().any(|t|t.kind=="extension");
    let (shared,reason) = match shared_candidates(app,&processes) {
        Ok(ids)=>(ids.into_iter().map(|id|Candidate{label:id.clone(),id,processes:processes.clone()}).collect::<Vec<_>>(),None),
        Err(e)=>(Vec::new(),Some(e))
    };
    let methods = vec![
        Method{id:"direct",enabled:true,reason:None},
        Method{id:"load_control",enabled:true,reason:None},
        Method{id:"shared_library",enabled:!shared.is_empty(),reason:if shared.is_empty(){Some("shared_unavailable")}else{None}},
        Method{id:"separate_extension",enabled:has_extension,reason:if has_extension{None}else{Some("no_extensions")}},
    ];
    fs::write(out,serde_json::to_vec(&serde_json::json!({
        "targets":targets,"methods":methods,"sharedCandidates":shared,"sharedDisabledReason":reason,"components":components
    })).map_err(err)?).map_err(err)
}


// Capabilities for an imported component use the real transaction/injector,
// with isolated copies. No user code runs, and original IPA data is never edited.
fn legacy_probe_method(app:&Path,item:&tweak_targets::Injection)->Result<()> {
    use std::sync::atomic::{AtomicU64,Ordering};
    static NEXT:AtomicU64=AtomicU64::new(0);
    let root=std::env::temp_dir().join(format!("mirsa-capability-{}-{}",std::process::id(),NEXT.fetch_add(1,Ordering::Relaxed)));
    fs::create_dir(&root).map_err(err)?;
    let work=root.join("Probe.app");
    let result=(||{tweak_targets::checked_ipa_tree(app)?;copy_tree(app,&work)?;
        tweak_targets::inject_plan(&work,&[item.clone()],&[],false,false)})();
    let _=fs::remove_dir_all(&root);result
}


/// One private app copy per capability request, never one copy per target.
/// The production ordinary injector writes only Mach-O files already present,
/// existing hook-engine Info.plist/LICENSE, and newly created nodes (loader
/// config/shim/imported resources). Replacement
/// has a different write frontier and deliberately retains the legacy sandbox.
/// Rollback removes every new node and restores all existing Mach-O/hook metadata bytes,
/// including transitive dependencies, after BOTH success and late failure.
/// No hardlinks, no original writes, no timestamp-based dirty detection.
struct CapabilityScratch {
    _root: tempfile::TempDir,
    original: PathBuf,
    work: PathBuf,
    entries: HashSet<PathBuf>,
    code: Vec<PathBuf>,
    #[cfg(test)]
    whole_app_copies: usize,
}
impl CapabilityScratch {
    fn new(app: &Path) -> Result<Self> {
        tweak_targets::checked_ipa_tree(app)?;
        let original = fs::canonicalize(app).map_err(err)?;
        let root = tempfile::Builder::new().prefix("mirsa-capability-").tempdir().map_err(err)?;
        let work = root.path().join("Probe.app");
        copy_tree(&original, &work)?;
        let mut files = Vec::new();
        walk(&original, &mut files)?;
        let mut entries = HashSet::new();
        let mut code = Vec::new();
        for file in files {
            target_checkpoint()?;
            let rel = file.strip_prefix(&original).map_err(err)?.to_path_buf();
            if file.is_file() {
                let mut head = [0;4];
                let mut f = File::open(&file).map_err(err)?;
                if (file.parent().and_then(|p|p.file_name()).is_some_and(|n|n == "CydiaSubstrate.framework")
                    && matches!(file.file_name().and_then(|n|n.to_str()), Some("Info.plist" | "LICENSE")))
                    || (f.read_exact(&mut head).is_ok() && matches!(head,
                    [0xcf,0xfa,0xed,0xfe] | [0xce,0xfa,0xed,0xfe] |
                    [0xfe,0xed,0xfa,0xcf] | [0xfe,0xed,0xfa,0xce] |
                    [0xca,0xfe,0xba,0xbe] | [0xca,0xfe,0xba,0xbf] |
                    [0xbe,0xba,0xfe,0xca] | [0xbf,0xba,0xfe,0xca])) {
                    code.push(rel.clone());
                }
            }
            entries.insert(rel);
        }
        Ok(Self {_root:root, original, work, entries, code, #[cfg(test)] whole_app_copies:1})
    }
    fn restore(&self) -> Result<()> {
        let mut current = Vec::new();
        walk(&self.work, &mut current)?;
        // Child-before-parent so restoring an absent Frameworks directory does
        // not leave imported files or empty directories from failed injections.
        current.sort_by_key(|p| std::cmp::Reverse(p.components().count()));
        for file in current {
            target_checkpoint()?;
            let rel = file.strip_prefix(&self.work).map_err(err)?;
            if !self.entries.contains(rel) {
                if file.is_dir() { fs::remove_dir(&file).map_err(err)?; }
                else { fs::remove_file(&file).map_err(err)?; }
            }
        }
        for rel in &self.code {
            target_checkpoint()?;
            let original = self.original.join(rel);
            let dest = self.work.join(rel);
            // Streaming byte comparison bounds memory independently of app size.
            if !same_file_bytes(&original, &dest)? {
                target_copy_file(&original, &dest).map_err(err)?;
            }
        }
        Ok(())
    }
    // Outer failure means rollback failed: abort the entire capability result,
    // rather than accidentally treating a dirty scratch as another disabled method.
    fn probe(&mut self, item: &tweak_targets::Injection) -> Result<Result<()>> {
        target_checkpoint()?;
        #[cfg(test)]
        if LEGACY_PROBES.with(|v| v.get()) { return Ok(legacy_probe_method(&self.original, item)); }
        if item.replacement.is_some() {
            return Ok(legacy_probe_method(&self.original, item));
        }
        let result = tweak_targets::inject_plan_in_place_with_options(&self.work, &[item.clone()], &[], false, false, true);
        self.restore()?;
        Ok(result)
    }
}
fn same_file_bytes(a: &Path, b: &Path) -> Result<bool> {
    let mut a = File::open(a).map_err(err)?;
    let mut b = File::open(b).map_err(err)?;
    if a.metadata().map_err(err)?.len() != b.metadata().map_err(err)?.len() { return Ok(false); }
    let mut left = [0u8;65536];
    let mut right = [0u8;65536];
    loop {
        target_checkpoint()?;
        let n = a.read(&mut left).map_err(err)?;
        if n == 0 { return Ok(true); }
        b.read_exact(&mut right[..n]).map_err(err)?;
        if left[..n] != right[..n] { return Ok(false); }
    }
}

#[cfg(test)]
thread_local! { static LEGACY_PROBES: std::cell::Cell<bool> = const { std::cell::Cell::new(false) }; }
#[cfg(test)]
mod scan_tests {
    use super::*;
    fn fixture(kind:u32)->Vec<u8>{
        let mut d=vec![0;8192];
        for(o,v)in[(0,0xfeedfacf),(4,0x100000c),(12,kind),(16,1),(20,152),(32,0x19),(36,152),(96,1),(152,4096)] {put32(&mut d,o,v)}
        d[80..88].copy_from_slice(&8192u64.to_le_bytes());
        d[144..152].copy_from_slice(&16u64.to_le_bytes());d
    }
    fn bundle(p:&Path,exe:&str) {
        fs::create_dir_all(p).unwrap();fs::write(p.join(exe),fixture(2)).unwrap();
        let mut d=plist::Dictionary::new();d.insert("CFBundleExecutable".into(),plist::Value::String(exe.into()));
        plist::Value::Dictionary(d).to_file_xml(p.join("Info.plist")).unwrap();
    }
    fn snapshot(app:&Path)->BTreeMap<PathBuf,Vec<u8>> {
        let mut files=Vec::new();walk(app,&mut files).unwrap();
        files.into_iter().map(|p|(p.strip_prefix(app).unwrap().to_path_buf(),if p.is_file(){fs::read(p).unwrap()}else{Vec::new()})).collect()
    }
    fn add_dep(p:&Path,dep:&str) {
        let m=macho(read_macho(p).unwrap(),false).unwrap();
        let mut cs:Vec<_>=m.commands.iter().map(|c|c.data.clone()).collect();
        cs.push(dylib_command(0xc,dep,None).unwrap());
        fs::write(p,write_commands(m,cs).unwrap()).unwrap();
    }
    fn scan(app:&Path,item:&tweak_targets::Injection,out:&Path,legacy:bool)->serde_json::Value {
        LEGACY_PROBES.with(|v|v.set(legacy));
        let result=capabilities_for(app,&[item.clone()],out);
        LEGACY_PROBES.with(|v|v.set(false));
        result.unwrap();serde_json::from_slice(&fs::read(out).unwrap()).unwrap()
    }
    #[test]
    fn production_ten_extension_equivalence_and_bounded_copy_rollback() {
        let root=tempfile::tempdir().unwrap();let app=root.path().join("Fixture.app");bundle(&app,"Main");
        for i in 0..10 {bundle(&app.join(format!("PlugIns/E{i}.appex")),&format!("E{i}"));}
        fs::create_dir_all(app.join("Assets")).unwrap();
        fs::write(app.join("Assets/video.bin"),vec![71;4*1024*1024]).unwrap();
        fs::create_dir_all(app.join("Frameworks")).unwrap();
        let shared=app.join("Frameworks/Shared.dylib");fs::write(&shared,fixture(6)).unwrap();
        add_dep(&app.join("Main"),"@loader_path/Frameworks/Shared.dylib");
        for i in 0..10 {add_dep(&app.join(format!("PlugIns/E{i}.appex/E{i}")),"@loader_path/../../Frameworks/Shared.dylib");}
        let lib=root.path().join("T.dylib");fs::write(&lib,fixture(6)).unwrap();
        let item=tweak_targets::Injection{id:"fixture".into(),library:lib.to_string_lossy().into(),target:"Main".into(),method:None,targets:Vec::new(),shared_target:None,replacement:None};
        let before=snapshot(&app);
        let start=std::time::Instant::now();
        let old=scan(&app,&item,&root.path().join("old.json"),true);let old_time=start.elapsed();
        let start=std::time::Instant::now();
        let new=scan(&app,&item,&root.path().join("new.json"),false);let new_time=start.elapsed();
        assert_eq!(old,new);
        assert_eq!(new["components"][0]["eligibleTargets"]["direct"].as_array().unwrap().len(),11);
        assert_eq!(new["components"][0]["sharedCandidates"].as_array().unwrap().len(),10);
        assert_eq!(snapshot(&app),before);
        let mut scratch=CapabilityScratch::new(&app).unwrap();
        for method in ["direct","load_control","separate_extension","shared_library"] {
            for i in 0..10 {
                let target=format!("PlugIns/E{i}.appex/E{i}");
                let mut probe=item.clone();probe.method=Some(method.into());probe.target=target.clone();probe.targets=vec![target.clone()];
                if method=="shared_library" {probe.targets=vec!["Main".into(),target];probe.shared_target=Some("Frameworks/Shared.dylib".into());}
                assert_eq!(scratch.probe(&probe).unwrap().is_ok(),legacy_probe_method(&app,&probe).is_ok());
                assert_eq!(snapshot(&scratch.work),before);
            }
        }
        assert_eq!(scratch.whole_app_copies,1);
        // A missing dependency fails after staging. A subsequent good probe
        // must still succeed, with no residual tweak or loader nodes.
        add_dep(&lib,"@rpath/Missing.dylib");
        assert!(scratch.probe(&item).unwrap().is_err());
        assert_eq!(snapshot(&scratch.work),before);
        fs::write(&lib,fixture(6)).unwrap();assert!(scratch.probe(&item).unwrap().is_ok());
        assert_eq!(snapshot(&scratch.work),before);
        // Unsupported component ABI must stay disabled, never false-positive.
        let mut bad=fixture(6);put32(&mut bad,8,2);fs::write(&lib,bad).unwrap();
        assert_eq!(scan(&app,&item,&root.path().join("bad-old.json"),true),scan(&app,&item,&root.path().join("bad-new.json"),false));
        assert_eq!(snapshot(&app),before);
        let scratch_root=scratch._root.path().to_path_buf();
        drop(scratch);assert!(!scratch_root.exists());
        // Full header/no load-command slack and encrypted process are checked
        // by the unchanged real injector, not a guessed read-only predicate.
        fs::write(&lib,fixture(6)).unwrap();
        for encrypted in [false,true] {
            let mut changed=fs::read(app.join("Main")).unwrap();
            if encrypted {
                let m=macho(changed,false).unwrap();
                let mut cs:Vec<_>=m.commands.iter().map(|c|c.data.clone()).collect();
                let mut enc=vec![0;24];put32(&mut enc,0,0x2c);put32(&mut enc,4,24);put32(&mut enc,16,1);cs.push(enc);
                changed=write_commands(m,cs).unwrap().to_vec();
            } else {put32(&mut changed,152,256);}
            fs::write(app.join("Main"),changed).unwrap();
            let mut constrained=CapabilityScratch::new(&app).unwrap();
            let state=snapshot(&app);
            for method in ["direct","load_control"] {
                let mut probe=item.clone();probe.method=Some(method.into());
                let actual=constrained.probe(&probe).unwrap();
                assert!(actual.is_err(), "unsupported encrypted={encrypted} method={method}");
                assert_eq!(actual.is_ok(),legacy_probe_method(&app,&probe).is_ok());
                assert_eq!(snapshot(&constrained.work),state);
            }
            fs::write(app.join("Main"),before.get(Path::new("Main")).unwrap()).unwrap();
        }
        eprintln!("10-extension production scan old={old_time:?} new={new_time:?}; reusable whole-app copies=1");
    }
}
