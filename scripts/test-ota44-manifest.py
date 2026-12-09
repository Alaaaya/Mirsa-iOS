from pathlib import Path
import os, subprocess, tempfile
repo = Path(__file__).resolve().parents[1]
root = Path(tempfile.mkdtemp(prefix="mirsa-ota44-"))
source=(repo/'ios-app/Apps/LocalOTAServer.swift').read_text()
# Exact production Foundation helpers; Network is only required by the server.
source=source[:source.index('/// Serves exactly one file')].replace('import Network','#if canImport(FoundationNetworking)\nimport FoundationNetworking\n#endif')
source+='''\nfinal class OTANoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
@main struct Test {
static func main() async throws {
    let token = String(repeating: "a", count: 32)
    let url = LocalOTAManifest.url(base: URL(string: "https://example.test/manifest.plist")!, port: 51234,
        token: token, bundleID: "com.test.app", version: "7", title: "عربي & + ?", bytes: 100)!
    let package = "http://127.0.0.1:51234/\\(token)/Mirsa.ipa"
    func manifest(_ package: String, bundle: String = "com.test.app", version: String = "7") throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: ["items": [[
            "assets": [["kind": "software-package", "url": package]],
            "metadata": ["kind": "software", "bundle-identifier": bundle, "bundle-version": version]
        ]]], format: .xml, options: 0)
    }
    assert(LocalOTAManifest.validate(try manifest(package), manifestURL: url, port: 51234))
    for bad in [package + "?extra=1", package.replacingOccurrences(of: token, with: "wrong"), "http://evil.test/\\(token)/Mirsa.ipa"] {
        assert(!LocalOTAManifest.validate(try manifest(bad), manifestURL: url, port: 51234))
    }
    assert(!LocalOTAManifest.validate(try manifest(package, bundle: "wrong"), manifestURL: url, port: 51234))
    assert(!LocalOTAManifest.validate(try manifest(package, version: "8"), manifestURL: url, port: 51234))
    assert(!LocalOTAManifest.validate(Data("<html>software-package \\(package)</html>".utf8), manifestURL: url, port: 51234))
    assert(URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first(where: {$0.name == "title"})!.value == "عربي & + ?")
    assert(try LocalOTARange.parse("bytes=10-19", size: 100) == 10...19)
    assert(try LocalOTARange.parse("bytes=-10", size: 100) == 90...99)
    for bad in ["bytes=100-", "bytes=5-2", "items=1-2", "bytes=0-1,3-4", "bytes=x-"] {
        do { _ = try LocalOTARange.parse(bad, size: 100); fatalError("accepted invalid range") } catch {}
    }
    print("PASS production manifest exact-token/metadata validation, malformed response rejection, Arabic URL roundtrip, range parsing")
}
}
'''
# assert autoclosure cannot throw.
source=source.replace('assert(LocalOTAManifest.validate(try manifest(package),','let valid = try manifest(package)\n    assert(LocalOTAManifest.validate(valid,')
source=source.replace('assert(!LocalOTAManifest.validate(try manifest(bad),','let data = try manifest(bad)\n        assert(!LocalOTAManifest.validate(data,')
source=source.replace('assert(!LocalOTAManifest.validate(try manifest(package, bundle: "wrong"),','let wrongBundle = try manifest(package, bundle: "wrong")\n    assert(!LocalOTAManifest.validate(wrongBundle,')
source=source.replace('assert(!LocalOTAManifest.validate(try manifest(package, version: "8"),','let wrongVersion = try manifest(package, version: "8")\n    assert(!LocalOTAManifest.validate(wrongVersion,')
source=source.replace('assert(try LocalOTARange.parse("bytes=10-19", size: 100) == 10...19)','let range = try LocalOTARange.parse("bytes=10-19", size: 100)\n    assert(range == 10...19)').replace('assert(try LocalOTARange.parse("bytes=-10", size: 100) == 90...99)','let suffix = try LocalOTARange.parse("bytes=-10", size: 100)\n    assert(suffix == 90...99)')
(root/'main.swift').write_text(source)

try:
    subprocess.run([os.environ.get("SWIFTC", "swiftc"), "-parse-as-library", str(root/"main.swift"), "-o", str(root/"check")], check=True)
    subprocess.run([str(root/"check")], check=True)
finally:
    import shutil
    shutil.rmtree(root)
