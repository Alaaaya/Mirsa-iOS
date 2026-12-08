import Foundation

/// Read-only proof of selected final archive bytes. The extractor must validate
/// the ENTIRE ZIP directory before creating output and CRC-check selected entries.
/// This is a partial tree and must never stand in for a full runtime-proof stage.
enum SelectiveInjectionProof {
    enum Invalid: Error { case path, missing, identity, loads }
    static func paths(dependencies: [String: [String]], resources: [String: String]) throws -> [String] {
        let paths = Set(dependencies.keys).union(resources.keys).sorted()
        var aliases = Set<String>()
        for path in paths {
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard !path.isEmpty, path.utf8.count <= 4096, parts.count <= 64,
                  !path.contains("\\"), !path.contains("\0"),
                  parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  aliases.insert(path.precomposedStringWithCanonicalMapping.lowercased()).inserted else { throw Invalid.path }
        }
        return paths
    }
    /// Reject links in every ancestor, not just in the final file.
    static func regular(_ path: String, in root: URL) throws -> URL {
        var file = root
        for part in [String?](arrayLiteral: nil) + path.split(separator: "/").map({ Optional(String($0)) }) {
            if let part { file.appendPathComponent(part) }
            let values = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey])
            guard values.isSymbolicLink != true else { throw Invalid.path }
            if file.path == root.appendingPathComponent(path).path {
                guard values.isRegularFile == true else { throw Invalid.missing }
            } else {
                guard values.isDirectory == true else { throw Invalid.path }
            }
        }
        return file
    }
    static func verify(dependencies: [String: [String]], resources: [String: String],
                       signedApp: URL, packedApp: URL,
                       hash: (URL) throws -> String,
                       loads: (URL) throws -> [String]) throws {
        for path in try paths(dependencies: dependencies, resources: resources) {
            let signed = try regular(path, in: signedApp)
            let packed = try regular(path, in: packedApp)
            let signedHash = try hash(signed)
            let packedHash = try hash(packed)
            guard signedHash == packedHash else { throw Invalid.identity }
            if let expected = resources[path], packedHash != expected { throw Invalid.identity }
            if let expected = dependencies[path], try loads(packed) != expected { throw Invalid.loads }
        }
    }
}
