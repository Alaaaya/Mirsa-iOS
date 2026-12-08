import Foundation
#if canImport(Compression)
import Compression
#endif

enum CRC32 {
    static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
        return c
    }
    static func update(_ crc: UInt32, _ data: Data) -> UInt32 {
        var c = ~crc
        for b in data { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return ~c
    }
}

/// Minimal zip writer (store or deflate), no zip64, symlinks never followed. Used for "Compress".
///
/// Streaming (#38): every file is read in 1 MiB chunks, never loaded whole,
/// deflate goes through a streaming compressor into a temp file (the local
/// header needs the sizes first), and each file runs in its own
/// autoreleasepool. Large already-compressed media is stored, not deflated.
enum BundleZipWriter {
    /// Already-compressed media: deflating these buys nothing.
    /// Keep in sync with is_stored_media() in rust-core/src/ipa_editor.rs.
    static let storedExtensions: Set<String> = [
        "mp4", "mov", "m4v", "3gp", "mkv", "webm", "avi",
        "jpg", "jpeg", "png", "webp", "heic", "heif", "gif",
        "mp3", "m4a", "aac", "ogg", "opus", "flac",
        "gz", "bz2", "xz", "zst", "zip", "7z", "car",
    ]
    /// Files at or above this size with a stored extension skip deflate.
    static let storeThreshold: UInt64 = 1 << 20
    /// Streaming chunk: one buffer, reused per file, never a whole file.
    static let chunkSize = 1 << 20

    /// CRC32 of a file, streamed in 1 MiB chunks.
    static func crcOfFile(_ url: URL) throws -> UInt32 {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var crc: UInt32 = 0
        while let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty {
            crc = CRC32.update(crc, chunk)
        }
        return crc
    }

    /// Copy a file to the output handle in 1 MiB chunks.
    static func copyFile(_ url: URL, to out: FileHandle) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        while let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty {
            try out.write(contentsOf: chunk)
        }
    }

#if canImport(Compression)
    /// Stream-compress `url` into `temp` in one pass (1 MiB chunks),
    /// returning the CRC and both sizes. The temp file holds the compressed
    /// payload; the caller writes the local header (which needs the sizes
    /// first) and then copies the temp file into the archive.
    static func deflateStreamed(_ url: URL, to temp: URL) throws -> (crc: UInt32, rawSize: UInt64, compressedSize: UInt64) {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: temp.path, contents: nil) else {
            throw BundleFileError.conflict("cannot create archive")
        }
        let output = try FileHandle(forWritingTo: temp)
        defer { try? output.close() }
        // #40: compression_stream's pointer fields are non-optional in
        // Swift, so they cannot start as nil. Two real 1-byte dummy buffers
        // stand in until drain() arms the real output buffer and the chunk
        // loop arms the real input. They are explicitly allocated (not array
        // storage) so the pointers stay valid for the stream's whole life;
        // the destroy defer is registered after these, so it runs first.
        let dummyOut = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { dummyOut.deallocate() }
        let dummyIn = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { dummyIn.deallocate() }
        var stream = compression_stream(dst_ptr: dummyOut, dst_size: 0,
                                        src_ptr: UnsafePointer(dummyIn), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw BundleFileError.applyFailed("compression unavailable")
        }
        defer { compression_stream_destroy(&stream) }
        var crc: UInt32 = 0
        var rawSize: UInt64 = 0
        var compressedSize: UInt64 = 0
        var outBuf = [UInt8](repeating: 0, count: 64 * 1024)
        // Drain whatever the compressor produced into `temp`, re-arming the
        // destination buffer on every call. With finalize it loops until END;
        // otherwise it stops once the fed chunk is fully consumed.
        func drain(finalize: Bool) throws -> compression_status {
            var status = COMPRESSION_STATUS_OK
            repeat {
                status = outBuf.withUnsafeMutableBytes { dst in
                    // baseAddress is non-nil: outBuf always holds 64 KiB.
                    stream.dst_ptr = dst.bindMemory(to: UInt8.self).baseAddress!
                    // #42: dst.count, not outBuf.count — reading outBuf
                    // inside its own withUnsafeMutableBytes is an
                    // overlapping access (the buffer is borrowed here).
                    stream.dst_size = dst.count
                    // #41: compression_stream_process takes Int32 flags, so
                    // both ternary branches must be Int32 — the rawValue of
                    // the FINALIZE constant, or 0 for a plain pass.
                    return compression_stream_process(&stream, finalize ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
                }
                guard status != COMPRESSION_STATUS_ERROR else {
                    throw BundleFileError.applyFailed("compression failed")
                }
                let written = outBuf.count - stream.dst_size
                if written > 0 {
                    try output.write(contentsOf: Data(outBuf[0..<written]))
                    compressedSize += UInt64(written)
                }
            } while (finalize && status != COMPRESSION_STATUS_END) || (!finalize && stream.src_size > 0)
            return status
        }
        while true {
            let chunk = try input.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty {
                // Point src back at the dummy before finalize: the previous
                // chunk's storage is already dead, and src_size is 0 anyway.
                stream.src_ptr = UnsafePointer(dummyIn)
                stream.src_size = 0
                let status = try drain(finalize: true)
                guard status == COMPRESSION_STATUS_END else {
                    throw BundleFileError.applyFailed("compression failed")
                }
                break
            }
            crc = CRC32.update(crc, chunk)
            rawSize += UInt64(chunk.count)
            try chunk.withUnsafeBytes { src in
                // baseAddress is non-nil: chunk is non-empty here.
                stream.src_ptr = src.bindMemory(to: UInt8.self).baseAddress!
                // #42: same pattern as dst above — read the size off the
                // buffer pointer, never off chunk inside its own closure.
                stream.src_size = src.count
                try drain(finalize: false)
            }
        }
        return (crc, rawSize, compressedSize)
    }
#endif

    /// Patch #66 — compression level (default: the signing setting).
    /// Fast stores everything (no deflate at all); standard deflates
    /// non-media and stores large already-compressed media; maximum
    /// deflates everything, including large media.
    static func write(tree: URL, rootName: String, to dest: URL,
                      level: MirsaCompressionLevel = MirsaSigningSettings.compressionLevel,
                      password: String? = nil) throws {
        if let password {
            try EncryptedZip43.write(tree: tree, rootName: rootName, to: dest, password: password, level: level)
            return
        }
        let fm = FileManager.default
        guard fm.createFile(atPath: dest.path, contents: nil) else { throw BundleFileError.conflict("cannot create archive") }
        let out = try FileHandle(forWritingTo: dest); defer { try? out.close() }
        // #43: the central directory streams to its own temp file instead
        // of accumulating in a Data array — on a huge tree that array holds
        // megabytes of archive structure in memory for no reason.
        let centralTemp = dest.deletingLastPathComponent()
            .appendingPathComponent(".mirsa-zip-central-\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: centralTemp.path, contents: nil) else { throw BundleFileError.conflict("cannot create archive") }
        let centralOut = try FileHandle(forWritingTo: centralTemp)
        defer { try? fm.removeItem(at: centralTemp) }
        defer { try? centralOut.close() }
        var centralSize: UInt64 = 0
        var offset: UInt64 = 0, count = 0
        // #43: memory log every 200 files (see add()).
        var loggedFiles = 0
        print("[BundleZip] start mem=\(SigningMemoryFootprint.residentMB.map { "\($0)MB" } ?? "?")")
        func le16(_ v: UInt16) -> Data { Data([UInt8(v & 0xFF), UInt8(v >> 8)]) }
        func le32(_ v: UInt32) -> Data { Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)]) }
        func add(name: String, fileURL: URL?, isDir: Bool) throws {
            guard count < 0xFFFE, offset < 0xF000_0000 else { throw BundleFileError.tooLarge(count) }
            let nameData = Data((isDir ? name + "/" : name).utf8)
            // #38: one autorelease pool per file — a huge tree must not
            // accumulate autoreleased temporaries across files.
            try autoreleasepool {
                var crc: UInt32 = 0
                var rawSize: UInt64 = 0
                var method: UInt16 = 0
                var payloadSize: UInt64 = 0
                // Where the payload bytes come from: the original file, or
                // a staged temp file holding the deflated bytes.
                var payloadSource: URL? = fileURL
                var stagedTemp: URL? = nil
                defer { if let stagedTemp { try? FileManager.default.removeItem(at: stagedTemp) } }
                if let u = fileURL {
                    let values = try u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                    guard values.isRegularFile == true, let fileSize = values.fileSize else {
                        throw BundleFileError.notFound(name)
                    }
                    // #45: the writer streams (1 MiB chunks) and holds no file
                    // in memory, so the old 64 MiB per-file cap no longer
                    // protects anything — a real app binary is often bigger.
                    // Zip32 fields are 32-bit, and the archive offset guard
                    // below still bounds the total archive.
                    guard fileSize <= Int(UInt32.max) else {
                        throw BundleFileError.tooLarge(fileSize)
                    }
                    let size = UInt64(fileSize)
                    rawSize = size
                    let ext = u.pathExtension.lowercased()
                    // Patch #66 — whether this file is deflated depends on
                    // the compression level, not just its extension/size.
                    let isStoredMedia = size >= BundleZipWriter.storeThreshold && BundleZipWriter.storedExtensions.contains(ext)
                    let shouldDeflate: Bool
                    switch level {
                    case .fast: shouldDeflate = false
                    case .standard: shouldDeflate = !isStoredMedia && size > 64
                    case .maximum: shouldDeflate = size > 64
                    }
                    if shouldDeflate {
                        #if canImport(Compression)
                        let temp = dest.deletingLastPathComponent()
                            .appendingPathComponent(".mirsa-zip-\(UUID().uuidString).tmp")
                        stagedTemp = temp
                        let r = try BundleZipWriter.deflateStreamed(u, to: temp)
                        crc = r.crc
                        rawSize = r.rawSize
                        if r.compressedSize < r.rawSize {
                            method = 8
                            payloadSize = r.compressedSize
                            payloadSource = temp
                        } else {
                            // Incompressible: store the original.
                            payloadSize = r.rawSize
                            payloadSource = u
                        }
                        #else
                        crc = try BundleZipWriter.crcOfFile(u)
                        payloadSize = size
                        #endif
                    } else {
                        // Fast level, already-compressed media (standard),
                        // or a file too small to bother deflating: store.
                        crc = try BundleZipWriter.crcOfFile(u)
                        payloadSize = size
                    }
                }
                var local = Data()
                local += le32(0x04034b50) + le16(20) + le16(0x0800) + le16(method) + le16(0) + le16(0x21) + le32(crc)
                local += le32(UInt32(payloadSize)) + le32(UInt32(rawSize)) + le16(UInt16(nameData.count)) + le16(0) + nameData
                try out.write(contentsOf: local)
                if let payloadSource { try BundleZipWriter.copyFile(payloadSource, to: out) }
                // #43: central entry goes straight to the temp file.
                var centralEntry = Data()
                centralEntry += le32(0x02014b50) + le16(20) + le16(20) + le16(0x0800) + le16(method) + le16(0) + le16(0x21) + le32(crc)
                centralEntry += le32(UInt32(payloadSize)) + le32(UInt32(rawSize)) + le16(UInt16(nameData.count)) + le16(0) + le16(0) + le16(0) + le16(0)
                centralEntry += le32(isDir ? 0x41ED0000 : 0x81A40000) + le32(UInt32(offset)) + nameData
                try centralOut.write(contentsOf: centralEntry)
                centralSize += UInt64(centralEntry.count)
                offset += UInt64(local.count) + payloadSize; count += 1
                // #43: memory log every 200 files — the 2456MB jetsam needs
                // a footprint timeline, not just the final number.
                if !isDir {
                    loggedFiles += 1
                    if loggedFiles % 200 == 0 {
                        print("[BundleZip] file \(loggedFiles) mem=\(SigningMemoryFootprint.residentMB.map { "\($0)MB" } ?? "?") current=\(name)")
                    }
                }
            }
        }
        let isDirRoot = (try? tree.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        if !isDirRoot { try add(name: rootName, fileURL: tree, isDir: false) }
        else {
            try add(name: rootName, fileURL: nil, isDir: true)
            guard let en = fm.enumerator(at: tree, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return }
            var rels: [(String, Bool, URL)] = []
            for case let u as URL in en {
                let v = try u.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if v.isSymbolicLink == true { continue }
                let rel = String(u.standardizedFileURL.path.dropFirst(tree.standardizedFileURL.path.count + 1))
                rels.append((rel, v.isDirectory == true, u))
            }
            for (rel, d, u) in rels.sorted(by: { $0.0 < $1.0 }) { try add(name: rootName + "/" + rel, fileURL: d ? nil : u, isDir: d) }
        }
        let cdOffset = offset
        // #43: central directory was streamed to its temp file — close it
        // and copy it in, then the end record with its real size.
        try? centralOut.close()
        try BundleZipWriter.copyFile(centralTemp, to: out)
        var end = Data()
        end += le32(0x06054b50) + le16(0) + le16(0) + le16(UInt16(count)) + le16(UInt16(count))
        end += le32(UInt32(centralSize)) + le32(UInt32(cdOffset)) + le16(0)
        try out.write(contentsOf: end)
        print("[BundleZip] done files=\(loggedFiles) mem=\(SigningMemoryFootprint.residentMB.map { "\($0)MB" } ?? "?")")
    }
}

/// Safe extraction on top of ZipReader (no zip64, bounded sizes, no symlinks, no traversal).
enum BundleZipExtractor {
    static func extract(archive: URL, to dest: URL, password: String? = nil) throws {
        if let password {
            try EncryptedZip43.extract(archive: archive, to: dest, password: password)
            return
        }
        let fm = FileManager.default
        var limits = IPALimits()
        limits.maxEntries = FileToolsLimits.maxTreeEntries
        limits.maxTotalUncompressed = UInt64(FileToolsLimits.maxTreeBytes)
        limits.maxFileSize = UInt64(FileToolsLimits.maxTreeBytes)
        limits.maxPathDepth = FileToolsLimits.maxDepth
        limits.rejectSymlinks = true
        let data: Data
        do { data = try Data(contentsOf: archive, options: .mappedIfSafe) } catch { throw BundleFileError.notFound(archive.lastPathComponent) }
        let zip: ZipReader
        do { zip = try ZipReader(data: data, limits: limits) } catch { throw BundleFileError.applyFailed(String(describing: error)) }
        try fm.createDirectory(at: dest, withIntermediateDirectories: false)
        var seen = Set<String>(), dirs = Set<String>()
        for e in zip.entries {
            let isDir = e.name.hasSuffix("/")
            let clean = isDir ? String(e.name.dropLast()) : e.name
            if clean.isEmpty { continue }
            let parts = try BundlePath.components(clean)           // rejects ., .., empty, backslash
            if parts.first == "__MACOSX" || parts.last == ".DS_Store" { continue }
            let key = clean.lowercased()
            guard seen.insert(key).inserted else { throw BundleFileError.conflict("duplicate entry " + clean) }
            for i in 1..<max(parts.count, 1) { dirs.insert(parts[0..<i].joined(separator: "/").lowercased()) }
            if isDir { dirs.insert(key) }
            let target = try BundlePath.resolve(clean, in: dest, mustExist: false)
            if isDir { try fm.createDirectory(at: target, withIntermediateDirectories: true); continue }
            guard !dirs.contains(key) else { throw BundleFileError.conflict("file/folder clash " + clean) }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            // re-check after creating parents: no symlink anywhere on the path
            _ = try BundlePath.resolve(BundlePath.parent(clean), in: dest, mustExist: false)
            guard fm.createFile(atPath: target.path, contents: nil) else { throw BundleFileError.conflict(clean) }
            let h = try FileHandle(forWritingTo: target); defer { try? h.close() }
            var off: UInt64 = 0
            let step: UInt64 = 4 << 20
            while off < e.uncompressedSize {
                let chunk: Data
                do { chunk = try zip.read(e, offset: off, length: step, limits: limits) } catch { throw BundleFileError.applyFailed(String(describing: error)) }
                if chunk.isEmpty { break }
                try h.write(contentsOf: chunk); off += UInt64(chunk.count)
            }
            guard off == e.uncompressedSize else { throw BundleFileError.applyFailed("corrupt entry " + clean) }
        }
    }
}
