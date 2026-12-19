#!/usr/bin/env python3
"""Compile actual options/Codable and consent identity/tests on Linux.
Only SHA256 transport uses openssl instead of unavailable CryptoKit. This is
not Apple SDK, hosted XCTest, native hashing, or device performance evidence.
"""
from pathlib import Path
import os, platform, subprocess, tempfile
root=Path(__file__).resolve().parents[1]; apps=root/'ios-app/Apps'
def decl(file, prefix):
    text=(apps/file).read_text(); at=text.index(prefix)
    return text[at:text.index('\n}',at)+2]
source='import Foundation\nimport XCTest\nfunc personalText(_ a: String, _ b: String) -> String { a }\n'
for file,prefix in [
    ('PersonalProjectOptions.swift','struct PersonalProjectOptions:'),
    ('PersonalProjectOptions.swift','struct PersonalProjectDraft:'),
    ('PersonalProjectOptions.swift','struct ExistingLibraryExpectedTarget:'),
    ('PersonalProjectOptions.swift','struct ExistingLibraryEdit:'),
    ('SigningSoundStore.swift','struct SigningSoundReplacement:'),
    ('InjectionMethod.swift','enum InjectionMethod:'),
    ('InjectionMethod.swift','struct OriginalPluginReplacement:'),
    ('InjectionMethod.swift','struct InjectionPlanEntry:'),
    ('BackgroundNotifications.swift','enum BackgroundNotificationMethod:'),
]: source += decl(file,prefix)+'\n'
source += next(line for line in (apps/'PersonalProjectOptions.swift').read_text().splitlines() if line.startswith('enum PersonalGameMode:'))+'\n'
source += (apps/'BundleFileModel.swift').read_text()+'\n'+(apps/'SigningTools43Entitlements.swift').read_text()
source += '''
enum ArabicTranslatePrefs { static func isOn(_ id: String) -> Bool { false } }
func tr(_ a: String, _ b: String, ckb: String, kmr: String) -> String { a }
enum SHA256 {
    static func hash(data: Data) -> [UInt8] {
        let process=Process(); process.executableURL=URL(fileURLWithPath:"/usr/bin/openssl")
        process.arguments=["dgst","-sha256","-binary"]
        let input=Pipe(), output=Pipe(); process.standardInput=input;process.standardOutput=output
        try! process.run();try! input.fileHandleForWriting.write(contentsOf:data);try! input.fileHandleForWriting.close()
        let result=output.fileHandleForReading.readDataToEndOfFile();process.waitUntilExit()
        precondition(process.terminationStatus==0 && result.count==32);return Array(result)
    }
}
enum PersonalInjectionProof {
'''
signer=(apps/'PersonalCertificateView.swift').read_text()
start=signer.index('    static func preparationIdentity(')
end=signer.index('\n    static func componentHashes(',start)
source += signer[start:end]+'\n}\n'
tests=(root/'tests/PreparedSigningCache62Tests.swift').read_text().replace('import XCTest','').replace('@testable import Mirsa','')
source += tests+'\nXCTMain([testCase([("exact",PreparedSigningCache62Tests.testExactOptionsAndComponentBytesBindConsentRetry),("options",PreparedSigningCache62Tests.testPreparationOptionsDoNotCollapseWithSameDraftRevision)])])\n'
assert 'identity: preparationIdentity' in signer
assert 'sourceSHA256: originalSHA' in signer
assert 'guard originalSHA == cached.sourceSHA256 else' in signer
with tempfile.TemporaryDirectory(prefix='mirsa-consent62-') as tmp:
    p=Path(tmp); (p/'main.swift').write_text(source)
    compiler_flags = []
    if platform.system() == 'Darwin':
        # XCTest ships in the selected Xcode platform, not the macOS SDK.
        developer = Path(subprocess.check_output(['xcode-select', '-p'], text=True).strip())
        frameworks = developer / 'Platforms/MacOSX.platform/Developer/Library/Frameworks'
        assert (frameworks / 'XCTest.framework').is_dir(), frameworks
        compiler_flags = ['-F', str(frameworks), '-Xlinker', '-rpath', '-Xlinker', str(frameworks)]
    subprocess.run([os.environ.get('SWIFTC','swiftc'),'-swift-version','5',*compiler_flags,str(p/'main.swift'),'-o',str(p/'test')],check=True)
    subprocess.run([str(p/'test')],check=True)
print('PASS actual consent preparation identity/options runtime, not Apple SDK proof')
