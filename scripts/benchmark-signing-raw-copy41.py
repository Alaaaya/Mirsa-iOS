#!/usr/bin/env python3
"""Paired host timings for the actual archive bodies. No device/signature claims."""
import argparse
import hashlib
import json
import pathlib
import shutil
import statistics
import struct
import subprocess
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
BASE = "30a80d670d2d4a224a22556f47b8f8c36eaeb0be"
PREFIX = """#![allow(dead_code,unused_imports)]
use std::{fs::{self,File},io::{self,Cursor,Read,Seek,SeekFrom},path::{Path,PathBuf,Component},collections::{HashSet,BTreeMap,VecDeque},sync::{Mutex,OnceLock},time::{Instant,Duration}};
use zip::{ZipWriter,ZipArchive,write::SimpleFileOptions};
use sha2::{Sha256,Digest};
"""
WRAPPER = """
pub fn execute(source:&str,root:&str,output:&str,sha:&str)->(f64,f64) {
 let started=Instant::now(); EXTRACT; let extraction=started.elapsed().as_secs_f64();
 super::edits(Path::new(root));
 let started=Instant::now(); pack(Path::new(root),Path::new(output),0).unwrap();
 (extraction,started.elapsed().as_secs_f64())
}
"""
MAIN = r"""
fn edits(root:&std::path::Path) {
 use std::fs;
 let app=root.join("Payload/Mirsa.app");
 let info=app.join("Info.plist");
 let mut bytes=fs::read(&info).unwrap(); let last=bytes.len()-1; bytes[last]^=1; fs::write(&info,bytes).unwrap();
 fs::create_dir_all(app.join("PerfInjected")).unwrap();
 fs::write(app.join("PerfInjected/fixture.dylib"),b"host-only injected fixture, not executable code").unwrap();
 fs::create_dir_all(app.join("PerfLocale.lproj")).unwrap();
 fs::write(app.join("PerfLocale.lproj/Localizable.strings"),b"host fixture localized resource").unwrap();
 let remove=app.join("PerfInjected/removed");fs::write(&remove,b"delete").unwrap();fs::remove_file(remove).unwrap();
 let old=app.join("PerfInjected/old");fs::write(&old,b"rename").unwrap();fs::rename(old,app.join("PerfInjected/new")).unwrap();
}
fn main() {
 let a:Vec<String>=std::env::args().collect();
 let (extract,pack)=if a[1]=="base"{base::execute(&a[2],&a[3],&a[4],&a[5])}else{candidate::execute(&a[2],&a[3],&a[4],&a[5])};
 println!("{{\"extractSeconds\":{extract},\"packSeconds\":{pack}}}");
}
"""


def sha(data):
    return hashlib.sha256(data).hexdigest()


def digest(z, name):
    h = hashlib.sha256()
    with z.open(name) as f:
        while chunk := f.read(1 << 20):
            h.update(chunk)
    return h.hexdigest()


def payload(z, name):
    i = z.getinfo(name)
    with open(z.filename, "rb") as f:
        f.seek(i.header_offset)
        header = f.read(30)
        namesize, extra = struct.unpack_from("<HH", header, 26)
        f.seek(namesize + extra, 1)
        return sha(f.read(i.compress_size))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--ipa", required=True, type=pathlib.Path)
    parser.add_argument("--output", required=True, type=pathlib.Path)
    parser.add_argument("--pairs", type=int, default=6)
    args = parser.parse_args()
    assert args.pairs >= 2
    dest = args.output.resolve()
    dest.mkdir(parents=True, exist_ok=True)
    work = ROOT / ".perf41"
    (work / "src").mkdir(parents=True, exist_ok=True)
    source_sha = sha(args.ipa.read_bytes())
    assert source_sha == "a93a00d811014e85f77c9106467da4869200ecd9f7ef09da00a4e7b1fd1b23ca"
    base = subprocess.check_output(["git", "show", BASE + ":rust-core/src/ipa_editor.rs"], cwd=ROOT, text=True)
    candidate = (ROOT / "rust-core/src/ipa_editor.rs").read_text()
    def module(name, source, extract):
        body = source[source.index("type Result<T>"):source.index("/// Debian ar envelope only.")]
        return "mod " + name + " {\n" + PREFIX + body + WRAPPER.replace("EXTRACT", extract) + "}\n"
    (work / "src/main.rs").write_text(
        module("base", base, "extract_zip(Path::new(source),Path::new(root)).unwrap()")
        + module("candidate", candidate, "extract_for_repack(Path::new(source),Path::new(root),sha).unwrap()") + MAIN)
    (work / "Cargo.toml").write_text("""[package]
name="archive-perf41"
version="0.1.0"
edition="2021"
[dependencies]
zip={version="=2.4.2",default-features=false,features=["deflate"]}
plist="=1.10.1"
sha2="0.10"
hex="0.4"
tempfile="3"
""")
    target = ROOT / ".perf39/target"
    with (dest / "harness-build.log").open("w") as log:
        subprocess.run(["cargo", "build", "--release", "--manifest-path", str(work / "Cargo.toml"),
                        "--target-dir", str(target)], check=True, stdout=log, stderr=log)
    binary = target / "release/archive-perf41"
    with zipfile.ZipFile(args.ipa) as z:
        assert z.testzip() is None
        expected = {n: digest(z, n) for n in z.namelist() if not n.endswith("/")}
        original_payload = {n: payload(z, n) for n in expected}
        total = sum(n.file_size for n in z.infolist())
        info = bytearray(z.read("Payload/Mirsa.app/Info.plist"))
        info[-1] ^= 1
        expected["Payload/Mirsa.app/Info.plist"] = sha(info)
    new = {"Payload/Mirsa.app/PerfInjected/fixture.dylib": b"host-only injected fixture, not executable code",
           "Payload/Mirsa.app/PerfLocale.lproj/Localizable.strings": b"host fixture localized resource",
           "Payload/Mirsa.app/PerfInjected/new": b"rename"}
    expected.update({n: sha(data) for n, data in new.items()})
    records = []
    for i in range(args.pairs):
        record = {"pair": i + 1}
        for variant in (["base", "candidate"] if i % 2 == 0 else ["candidate", "base"]):
            tree, out = work / (variant + "-tree"), work / (variant + ".ipa")
            if tree.exists():
                shutil.rmtree(tree)
            out.unlink(missing_ok=True)
            p = subprocess.run([str(binary), variant, str(args.ipa.resolve()), str(tree), str(out), source_sha],
                               check=True, capture_output=True, text=True)
            (dest / ("trial-%s-%s.log" % (i + 1, variant))).write_text(p.stderr)
            metrics = json.loads(p.stdout)
            record.update({variant + "ExtractSeconds": metrics["extractSeconds"],
                           variant + "PackSeconds": metrics["packSeconds"],
                           variant + "TotalSeconds": sum(metrics.values()), variant + "Bytes": out.stat().st_size})
            with zipfile.ZipFile(out) as z:
                assert z.testzip() is None
                assert {n: digest(z, n) for n in z.namelist() if not n.endswith("/")} == expected
                if variant == "candidate":
                    unchanged = [n for n in original_payload if n != "Payload/Mirsa.app/Info.plist"]
                    assert all(payload(z, n) == original_payload[n] for n in unchanged)
                    assert all(z.getinfo(n).compress_type == zipfile.ZIP_STORED
                               for n in [*new, "Payload/Mirsa.app/Info.plist"])
                    record["candidateUnchangedPayloadsExact"] = len(unchanged)
            out.unlink()
            shutil.rmtree(tree)
        records.append(record)
    medians = {k: statistics.median(r[k] for r in records) for k in records[0] if k != "pair"}
    medians["packReductionPercent"] = (1 - medians["candidatePackSeconds"] / medians["basePackSeconds"]) * 100
    medians["totalReductionPercent"] = (1 - medians["candidateTotalSeconds"] / medians["baseTotalSeconds"]) * 100
    report = {"scope": "Linux host production extraction and archive bodies, not Apple signing or device timing",
              "sourceBuild": "8.544.40", "sourceSHA256": source_sha, "inputBytes": args.ipa.stat().st_size,
              "uncompressedBytes": total, "fileCount": len(expected), "deviceAfterMeasured": False,
              "deviceReportedBefore": {"build": "8.544.40", "preparationSeconds": 3.5, "signingSeconds": 0.5, "archiveSeconds": 9.1},
              "alternatingPairs": records, "medians": medians,
              "allOutputResourcesSHA256AndCRCEqualExpectedEdits": True,
              "allUnchangedCompressedPayloadsByteExactSource": True, "changedAndNewEntriesSTORE": True,
              "productionBodiesCompiledUnchanged": True, "baselineHead": BASE,
              "candidateSourceSHA256": sha(candidate.encode()),
              "edits": "same-size Info.plist edit, new injection/localization fixtures, deletion and rename; not signature-valid fixtures"}
    (dest / "host-raw-copy.json").write_text(json.dumps(report, indent=2) + "\n")
    shutil.copy2(work / "src/main.rs", dest / "host-production-bodies.rs")
    print(json.dumps(medians, indent=2))


if __name__ == "__main__":
    main()
