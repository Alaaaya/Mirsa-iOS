#!/usr/bin/env python3
"""Compile the actual encrypted ZIP implementation and exercise hostile/interoperable fixtures.
Requires cc, 7z, zip, a Swift frontend/toolchain, and clang. No account or network access.
macOS runs production Apple CommonCrypto/Security through xcrun clang and swiftc.
Linux uses upstream OpenSSL. The iOS app compile gate remains separate.
"""
from pathlib import Path
import subprocess, shutil, tempfile, os, zipfile, struct, json, sys

r = Path(__file__).resolve().parents[1]
temporary = tempfile.TemporaryDirectory(prefix="encryptedzip43-tests-")
w = Path(temporary.name)
src = r/'vendor/EncryptedZip43/Sources/EncryptedZip43C'
engine = src/'engine'
apple = sys.platform == 'darwin'
library = w/('libencryptedzip43.dylib' if apple else 'libencryptedzip43.so')
cc = ['xcrun','clang'] if apple else [os.environ.get('CC','cc')]
subprocess.run([*cc, '-dynamiclib' if apple else '-shared','-fPIC','-O1',
 '-DHAVE_ZLIB','-DZLIB_COMPAT','-DHAVE_PKCRYPT','-DHAVE_WZAES','-D_DEFAULT_SOURCE',
 '-I',str(src/'include'),'-I',str(engine),str(src/'bridge.c'),str(src/'crypto.c'),
 *map(str,engine.glob('*.c')),'-lz',
 *(['-framework','Security','-framework','CoreFoundation'] if apple else ['-lcrypto']),
 '-o',str(library)],check=True)
seven = shutil.which('7zz') or shutil.which('7z')
if not seven: raise SystemExit('Install 7zip (macOS: brew install sevenzip)')

src=r/'vendor/EncryptedZip43/Sources/EncryptedZip43C'
(w/'module.modulemap').write_text('module EncryptedZip43C { header "'+str(src/'include/EncryptedZip43.h')+'" export * }')
shutil.copy(r/'ios-app/Apps/EncryptedZip43.swift',w)
shutil.copy(r/'ios-app/Apps/BundleZip.swift',w)
shutil.copy(r/'ios-app/Discovery/DiscoveryArchive.swift',w)
path=(r/'ios-app/Apps/BundlePathGuard.swift').read_text().split('/// Guardrails:')[0]
(w/'BundlePath.swift').write_text(path)
(w/'Stubs.swift').write_text('''import Foundation
enum MirsaCompressionLevel { case fast, standard, maximum }
enum MirsaSigningSettings { static let compressionLevel: MirsaCompressionLevel = .standard }
enum SigningMemoryFootprint { static let residentMB: Int? = nil }
#if os(Linux)
func autoreleasepool<T>(invoking body: () throws -> T) rethrows -> T { try body() }
#endif
enum BundleFileError: Error {
case invalidPath(String), symlinkNotAllowed(String), notFound(String), outsideBundle(String), conflict(String), tooLarge(Int), applyFailed(String)
}
enum FileToolsLimits {
static let maxTreeBytes = 64 * 1024 * 1024
static let maxTreeEntries = 20_000
static let maxDepth = 64
}
''')
(w/'Main.swift').write_text('''import Foundation
@main struct Main {
static func main() {
let a = CommandLine.arguments
do {
switch a[1] {
case "relative": print(try EncryptedZip43.relativeEntry(URL(fileURLWithPath: a[2]), in: URL(fileURLWithPath: a[3])))
case "legacy-write": try BundleZipWriter.write(tree: URL(fileURLWithPath: a[2]), rootName: "Payload", to: URL(fileURLWithPath: a[3]), level: .fast)
case "legacy-extract": try BundleZipExtractor.extract(archive: URL(fileURLWithPath: a[2]), to: URL(fileURLWithPath: a[3]))
case "dispatch-write": try BundleZipWriter.write(tree: URL(fileURLWithPath: a[2]), rootName: "root", to: URL(fileURLWithPath: a[3]), level: .standard, password: a[4])
case "dispatch-extract": try BundleZipExtractor.extract(archive: URL(fileURLWithPath: a[2]), to: URL(fileURLWithPath: a[3]), password: a[4])
case "write": try EncryptedZip43.write(tree: URL(fileURLWithPath: a[2]), rootName: a[3], to: URL(fileURLWithPath: a[4]), password: a[5], level: .standard)
case "extract": try EncryptedZip43.extract(archive: URL(fileURLWithPath: a[2]), to: URL(fileURLWithPath: a[3]), password: a[4])
case "probe": print(try EncryptedZip43.requiresPassword(archive: URL(fileURLWithPath: a[2])) ? "encrypted" : "plain")
default: exit(2)
}
} catch { print(error.localizedDescription); exit(1) }
}
}
''')
if apple:
    # Real SDK modules and native Apple crypto; only app-boundary stubs above.
    subprocess.run(['xcrun','swiftc','-parse-as-library','-swift-version','5',
        '-I',str(w),*map(str,w.glob('*.swift')),str(library),
        '-Xlinker','-rpath','-Xlinker',str(w),'-o',str(w/'harness')],check=True)
else:
    # Use the installed toolchain's real Foundation/Dispatch modules. Empty
    # shadow modules conflict with complete Swift 6 toolchains.
    f = os.environ.get('SWIFT_FRONTEND') or shutil.which('swift-frontend')
    if not f: raise SystemExit('Set SWIFT_FRONTEND to a working Swift frontend')
    clang = os.environ.get('CLANG') or shutil.which('clang')
    if not clang: raise SystemExit('Set CLANG to a working clang')
    resource=subprocess.check_output([clang,'-print-resource-dir'],text=True).strip()
    subprocess.run([f,'-emit-object','-whole-module-optimization','-parse-as-library','-swift-version','5','-I',str(w),'-Xcc','-resource-dir','-Xcc',resource,*map(str,w.glob('*.swift')),'-o',str(w/'Harness.o')],check=True)
    lib=Path(f).parent.parent/'lib/swift/linux'
    subprocess.run([clang,str(lib/'x86_64/swiftrt.o'),str(w/'Harness.o'),str(library),'-L',str(lib),'-Wl,-rpath,'+str(lib),'-lswiftCore','-lswiftSwiftOnoneSupport','-lswift_Concurrency','-lswiftGlibc','-lFoundation','-lFoundationEssentials','-lFoundationInternationalization','-lswiftDispatch','-ldispatch','-o',str(w/'harness')],check=True)

harness = w/'harness'
fixtures = w/'fixtures'
fixtures.mkdir()
password = 'fixture-password'
checks = []
def call(*args, success=True):
    p = subprocess.run([str(harness), *map(str,args)], text=True, capture_output=True)
    assert (p.returncode == 0) == success, (args[0],p.returncode,p.stdout,p.stderr)
    return p.stdout.strip()
def check(label, operation):
    operation()
    checks.append(label)
def rejection(label, archive):
    output = fixtures/('rejected-' + str(len(checks)))
    call('extract',archive,output,password,success=False)
    assert not output.exists()
    assert not list(fixtures.glob('.encryptedzip43-*'))
    checks.append(label)
def make_zip(label, entries):
    archive = fixtures/(label+'.zip')
    with zipfile.ZipFile(archive,'w',zipfile.ZIP_DEFLATED) as z:
        for name, value in entries:
            z.writestr(name,value)
    return archive

source = fixtures/'source'
source.mkdir()
(source/'empty').mkdir()
(source/'hello.txt').write_text('hello world\n'*5000)
(source/'صورة.txt').write_text('مرحبا بالعالم')
(source/'zero').write_bytes(b'')
(source/'binary').write_bytes(bytes(range(256))*1000)
legacy_writer = fixtures/'unchanged.ipa'
call('legacy-write',source,legacy_writer)
with zipfile.ZipFile(legacy_writer) as z:
    assert all(not(e.flag_bits & 1) for e in z.infolist())
    assert z.read('Payload/hello.txt') == (source/'hello.txt').read_bytes()
call('legacy-extract',legacy_writer,fixtures/'unchanged-out')
assert (fixtures/'unchanged-out/Payload/binary').read_bytes() == (source/'binary').read_bytes()
checks.append('actual unchanged no-password BundleZip IPA writer/extractor roundtrip')
dispatched = fixtures/'dispatched.zip'
call('dispatch-write',source,dispatched,password)
call('dispatch-extract',dispatched,fixtures/'dispatch-out',password)
assert (fixtures/'dispatch-out/root/hello.txt').read_bytes() == (source/'hello.txt').read_bytes()
checks.append('actual BundleZip optional-password entry points dispatch encrypted operations')
# Parent-directory aliases are allowed, but links inside the selected tree are not.
# On macOS these synthetic aliases also exercise the real /var -> /private/var
# root mismatch because tempfile's caller spelling differs from Foundation enumeration.
alias = fixtures/'parent-alias'
alias.symlink_to(fixtures.resolve(), target_is_directory=True)
physical = source.resolve()
aliased = alias/'source'
for label, root, entry in [
    ('alias root physical entry', aliased, physical/'hello.txt'),
    ('physical root alias entry', physical, aliased/'hello.txt'),
]:
    assert call('relative',entry,root) == 'hello.txt'
    archive = fixtures/(label.replace(' ','-')+'.zip')
    call('write',root,'root',archive,password)
    extracted = fixtures/(archive.stem+'-out')
    call('extract',archive,extracted,password)
    assert (extracted/'root/hello.txt').read_bytes() == (source/'hello.txt').read_bytes()
    checks.append(label+' bounded encrypted roundtrip')
outside = fixtures/'source-outside'
outside.mkdir()
(outside/'secret').write_text('outside')
for label, entry in [('sibling prefix',outside/'secret'), ('root itself',physical)]:
    call('relative',entry,aliased,success=False)
    checks.append('canonical boundary rejects '+label)
for label,target in [('outside',outside),('inside',source/'empty')]:
    link = source/('link-'+label)
    link.symlink_to(target.resolve(),target_is_directory=True)
    child = link/('secret' if label == 'outside' else 'child')
    if label == 'inside': (source/'empty/child').write_text('inside')
    call('relative',child,aliased,success=False)
    rejected = fixtures/('writer-link-'+label+'.zip')
    call('write',aliased,'root',rejected,password,success=False)
    assert not rejected.exists()
    link.unlink()
    if label == 'inside': (source/'empty/child').unlink()
    checks.append('canonical derivation and writer reject '+label+' descendant symlink')
root_link = fixtures/'root-link'
root_link.symlink_to(physical,target_is_directory=True)
call('write',root_link,'root',fixtures/'root-link.zip',password,success=False)
assert not (fixtures/'root-link.zip').exists()
checks.append('selected symlink root rejected before canonicalization')
# The staging directory must not enter its source tree through an alias.
nested_output = aliased/'nested.zip'
call('write',physical,'root',nested_output,password,success=False)
assert not nested_output.exists()
assert not list(source.glob('.encryptedzip43-*'))
checks.append('aliased destination inside source rejected without staging residue')
alias.unlink()
created = fixtures/'created.zip'
call('write',source,'root',created,password)
assert call('probe',created) == 'encrypted'
out = fixtures/'roundtrip'
call('extract',created,out,password)
for original in source.rglob('*'):
    target = out/'root'/original.relative_to(source)
    assert target.is_dir() if original.is_dir() else target.read_bytes() == original.read_bytes()
checks.append('AES256 roundtrip, empty files/directories, Unicode names, binary payload')
with zipfile.ZipFile(created) as z:
    assert all(e.flag_bits & 1 for e in z.infolist() if not e.is_dir())
    assert all(e.compress_type == 99 for e in z.infolist() if not e.is_dir())
subprocess.run([seven,'t','-p'+password,str(created)],check=True,capture_output=True)
external_out = fixtures/'external-out'
subprocess.run([seven,'x','-p'+password,'-o'+str(external_out),str(created)],check=True,capture_output=True)
assert (external_out/'root/hello.txt').read_bytes() == (source/'hello.txt').read_bytes()
checks.append('independent 7z decrypts and verifies native WinZip AES256 output')
external = fixtures/'external-aes.zip'
subprocess.run([seven,'a','-tzip','-mem=AES256','-p'+password,str(external),'.'],cwd=source,check=True,capture_output=True)
call('extract',external,fixtures/'external-native',password)
assert (fixtures/'external-native/hello.txt').read_bytes() == (source/'hello.txt').read_bytes()
checks.append('independent 7z AES256 fixture extracted and authenticated')
legacy = fixtures/'legacy.zip'
subprocess.run(['zip','-q','-r','-P',password,str(legacy),'.'],cwd=source,check=True,capture_output=True)
call('extract',legacy,fixtures/'legacy-out',password)
assert (fixtures/'legacy-out/hello.txt').read_bytes() == (source/'hello.txt').read_bytes()
checks.append('independent Info-ZIP traditional encrypted fixture extracted with CRC')
plain = make_zip('plain',[('folder/file.txt','plain content')])
assert call('probe',plain) == 'plain'
call('extract',plain,fixtures/'plain-out',password)
checks.append('unencrypted ZIP accepted through explicit file-manager password route')
wrong = fixtures/'wrong'
call('extract',created,wrong,'incorrect',success=False)
assert not wrong.exists()
checks.append('wrong password rejected without published partial output')
call('write',source,'root',fixtures/'no-password.zip','',success=False)
assert not (fixtures/'no-password.zip').exists()
checks.append('empty password rejected, not silently unencrypted')
for label,name in [
 ('parent','../escape'),('absolute','/escape'),('backslash','a\\b'),
 ('drive','C:/escape'),('dot','a/./b'),('empty-component','a//b'),
 ('ads','a:b'),('deep','/'.join(['a']*65)),('long-component','a'*256),
 ('control','a\x01b')]:
    rejection(label,make_zip(label,[(name,'payload')]))
rejection('case collision',make_zip('case',[('Foo','a'),('foo','b')]))
rejection('Unicode normalization collision',make_zip('unicode',[('é','a'),('e\u0301','b')]))
rejection('file ancestor before child',make_zip('clash1',[('a','x'),('a/b','y')]))
rejection('file ancestor after child',make_zip('clash2',[('a/b','y'),('a','x')]))
rejection('file then directory',make_zip('clash3',[('a','x'),('a/','')]))
rejection('directory then file',make_zip('clash4',[('a/',''),('a','x')]))
rejection('directory with payload',make_zip('dirpayload',[('a/','payload')]))
symlink = zipfile.ZipInfo('escape')
symlink.create_system = 3
symlink.external_attr = 0o120777 << 16
rejection('Unix symlink',make_zip('symlink',[(symlink,'../../outside')]))
fifo = zipfile.ZipInfo('fifo')
fifo.create_system = 3
fifo.external_attr = 0o010600 << 16
rejection('Unix FIFO',make_zip('fifo',[(fifo,'')]))
rejection('zip bomb advertised total',make_zip('bomb',[('data',b'0'*(64*1024*1024+1))]))
rejection('entry count bomb',make_zip('entries',[(str(i),b'') for i in range(20001)]))
bad_crc = fixtures/'bad-crc.zip'
with zipfile.ZipFile(bad_crc,'w',zipfile.ZIP_STORED) as z: z.writestr('data',b'original payload')
data = bytearray(bad_crc.read_bytes())
offset = data.index(b'original payload')
data[offset] ^= 1
bad_crc.write_bytes(data)
rejection('corrupt payload CRC',bad_crc)
aes_corrupt = fixtures/'bad-auth.zip'
data = bytearray(created.read_bytes())
with zipfile.ZipFile(created) as z:
    first = next(e for e in z.infolist() if not e.is_dir() and e.file_size > 0)
    start = first.header_offset
    n,e = struct.unpack_from('<HH',data,start+26)
    data[start+30+n+e+20] ^= 1
aes_corrupt.write_bytes(data)
rejection('AES ciphertext/authentication tamper',aes_corrupt)

# Authentication-only mutations must never publish even valid plaintext.
for empty_payload in (False, True):
    aes_source = fixtures/('tag-empty' if empty_payload else 'tag-content')
    aes_source.mkdir()
    payload = b'' if empty_payload else b'ORIGINAL'
    (aes_source/'a.txt').write_bytes(payload)
    base = fixtures/(aes_source.name+'.zip')
    subprocess.run([seven,'a','-tzip','-mx=0','-mem=AES256','-p'+password,str(base),'a.txt'],
                   cwd=aes_source,check=True,capture_output=True)
    for version in (1,2):
        data = bytearray(base.read_bytes())
        with zipfile.ZipFile(base) as z:
            info=z.infolist()[0]
            local=info.header_offset
            nl,el=struct.unpack_from('<HH',data,local+26)
            tag_end=local+30+nl+el+info.compress_size
        central=data.index(b'PK\x01\x02')
        for off,nlenoff,extraoff in [(local,26,30),(central,28,46)]:
            nl,el=struct.unpack_from('<HH',data,off+nlenoff)
            x=off+extraoff+nl
            end=x+el
            while x<end:
                kind,length=struct.unpack_from('<HH',data,x)
                if kind==0x9901: struct.pack_into('<H',data,x+4,version)
                x+=4+length
        import zlib
        crc=zlib.crc32(payload) if version==1 else 0
        struct.pack_into('<I',data,local+14,crc)
        struct.pack_into('<I',data,central+16,crc)
        good=fixtures/(aes_source.name+'-AE'+str(version)+'.zip')
        good.write_bytes(data)
        call('extract',good,fixtures/(good.stem+'-out'),password)
        checks.append('valid AE'+str(version)+' empty='+str(empty_payload))
        for target,nlenoff,extraoff in [(local,26,30),(central,28,46)]:
            oversized=bytearray(data)
            nl,el=struct.unpack_from('<HH',oversized,target+nlenoff)
            x=target+extraoff+nl
            end=x+el
            while x<end:
                kind,length=struct.unpack_from('<HH',oversized,x)
                if kind==0x9901: struct.pack_into('<H',oversized,x+2,8)
                x+=4+length
            malformed=fixtures/('oversized-aes-'+str(len(checks))+'.zip')
            malformed.write_bytes(oversized)
            rejection('declared AES extra length exceeds available header '+str(target),malformed)
        data[tag_end-1]^=1
        bad=fixtures/(good.stem+'-bad-tag.zip')
        bad.write_bytes(data)
        rejection('last-tag-only AE'+str(version)+' empty='+str(empty_payload),bad)
        # Inconsistent AES metadata is rejected in either header.
        for target in (local,central):
            meta=bytearray(good.read_bytes())
            flagoff=6 if target==local else 8
            flags=struct.unpack_from('<H',meta,target+flagoff)[0]
            struct.pack_into('<H',meta,target+flagoff,flags & ~1)
            malformed=fixtures/('aes-flag-'+str(len(checks))+'.zip')
            malformed.write_bytes(meta)
            rejection('AES flag mismatch '+str(target),malformed)
# AE2 marker attached to an unencrypted stored entry cannot suppress CRC checks.
fake=fixtures/'fake-ae2.zip'
zi=zipfile.ZipInfo('a.txt')
zi.extra=struct.pack('<HHH2sBH',0x9901,7,2,b'AE',3,0)
with zipfile.ZipFile(fake,'w') as z:
    z.writestr('first.txt',b'previous valid entry')
    z.writestr(zi,b'ORIGINAL')
fake.write_bytes(fake.read_bytes().replace(b'ORIGINAL',b'TAMPERED'))
rejection('unencrypted AE2 CRC bypass with rollback',fake)

truncated = make_zip('truncated',[('data','hello')])
truncated.write_bytes(truncated.read_bytes()[:-10])
rejection('truncated archive',truncated)

empty = make_zip('empty',[])
call('extract',empty,fixtures/'empty-out',password)
checks.append('empty ZIP supported')
zip64 = fixtures/'zip64.zip'
with zipfile.ZipFile(zip64,'w') as z:
    with z.open('wide.txt','w',force_zip64=True) as f: f.write(b'zip64 content')
call('extract',zip64,fixtures/'zip64-out',password)
assert (fixtures/'zip64-out/wide.txt').read_bytes() == b'zip64 content'
checks.append('ZIP64 local header fixture')
nul = make_zip('nul',[('safe-name','data')])
nul.write_bytes(nul.read_bytes().replace(b'safe-name',b'safe\x00name'))
rejection('embedded NUL in central/local name',nul)
forged = make_zip('forged',[('payload',b'a'*10000)])
data = bytearray(forged.read_bytes())
central = data.index(b'PK\x01\x02')
struct.pack_into('<I',data,central+24,1)
forged.write_bytes(data)
rejection('forged size smaller than actual output',forged)
late = make_zip('late',[('first','visible only on success'),('later','bad')])
# Deflate may not contain the literal; use a stored fixture for a deterministic late CRC failure.
with zipfile.ZipFile(late,'w',zipfile.ZIP_STORED) as z:
    z.writestr('first','visible only on success'); z.writestr('later','bad')
data = bytearray(late.read_bytes()); data[data.index(b'bad')] ^= 1; late.write_bytes(data)
rejection('late CRC failure rolls back earlier successful entry',late)
existing = fixtures/'existing'
existing.mkdir()
(existing/'sentinel').write_text('keep')
call('extract',created,existing,password,success=False)
assert (existing/'sentinel').read_text() == 'keep'
checks.append('existing destination untouched')
(source/'bad-link').symlink_to('/etc/passwd')
call('write',source,'root',fixtures/'symlink-source.zip',password,success=False)
assert not (fixtures/'symlink-source.zip').exists()
(source/'bad-link').unlink()
checks.append('symlink creation source rejected atomically')
assert not list(fixtures.glob('.encryptedzip43-*'))
print(json.dumps({'passed':len(checks),'checks':checks},ensure_ascii=False,indent=2))

