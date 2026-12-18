import Foundation
import AVFoundation
import AudioToolbox

/// A single editor owns its extraction and replacements. Source archives are never written.
final class SigningSoundWorkspace: @unchecked Sendable {
    struct Entry: Identifiable, Sendable {
        let id: String
        let original: URL
        let seconds: Double
        let format: String
        let editable: Bool
    }
    struct Metadata {
        let container: AudioFileTypeID
        let asbd: AudioStreamBasicDescription
        let frames: AVAudioFramePosition
        var seconds: Double { Double(frames) / asbd.mSampleRate }
        var outputExtension: String? {
            switch container {
            case kAudioFileWAVEType: return "wav"
            case kAudioFileCAFType: return "caf"
            case kAudioFileAIFFType: return "aiff"
            case kAudioFileMP3Type: return "mp3"
            case kAudioFileAAC_ADTSType: return "aac"
            case kAudioFileM4AType: return "m4a"
            case kAudioFileMPEG4Type: return "mp4"
            default: return nil
            }
        }
        var label: String {
            func fourCC(_ code: UInt32) -> String {
                String(bytes: [24, 16, 8, 0].map { UInt8((code >> $0) & 255) }, encoding: .ascii) ?? "?"
            }
            return (outputExtension?.uppercased() ?? fourCC(container)) + " / " + fourCC(asbd.mFormatID)
        }
        var isAAC: Bool { asbd.mFormatID == kAudioFormatMPEG4AAC }
        var isMP3: Bool { container == kAudioFileMP3Type && asbd.mFormatID == kAudioFormatMPEGLayer3 }
        // ADTS cannot signal gapless trim. Accept at most encoder priming plus one packet.
        // Other containers should carry packet tables, but still verify decoded duration.
        var frameTolerance: AVAudioFramePosition { isAAC || isMP3 ? 4096 : 0 }
        var writable: Bool {
            if isMP3 { return SigningSoundMP3.supports(rate: asbd.mSampleRate, channels: asbd.mChannelsPerFrame) }
            if isAAC {
                return [kAudioFileAAC_ADTSType, kAudioFileM4AType,
                        kAudioFileMPEG4Type, kAudioFileCAFType].contains(container)
            }
            return [kAudioFileWAVEType, kAudioFileCAFType, kAudioFileAIFFType].contains(container)
            && asbd.mFormatID == kAudioFormatLinearPCM
            && [16, 24, 32].contains(asbd.mBitsPerChannel)
        }
    }
    static let extensions: Set<String> = ["wav", "wave", "caf", "aif", "aiff", "aifc", "m4a", "m4r", "mp3", "aac", "mp4", "ogg", "flac"]
    static let maximumBytes = 32 * 1024 * 1024
    static let maximumSeconds = 300.0
    static let maximumReplacementCount = 250
    static let maximumReplacementBytes = 128 * 1024 * 1024
    let root: URL
    let extraction: URL
    let app: URL
    let executable: String?
    private let scanner: Scanner
    private let scanLock = NSLock()
    private var loaded: [Entry] = []
    private var skipped = 0
    private var scanFinished = false
    private let lock = NSLock()
    private var replacements: [String: URL] = [:]

    private init(root: URL, extraction: URL, app: URL, executable: String?, scanner: Scanner) {
        self.root = root; self.extraction = extraction; self.app = app; self.executable = executable; self.scanner = scanner
    }
    deinit { MirsaManagedTmp.end(root) }
    static func fail(_ key: SigningSoundText.Key) -> Error { SideloadError.message(SigningSoundText.text(key)) }

    /// Component-by-component lstat-style checks, not just a prefix comparison.
    static func safeFile(_ relative: String, inside base: URL) throws -> URL {
        guard base.isFileURL, (try base.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else { throw fail(.unsafe) }
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, !relative.contains("\\"), !relative.contains("\0"),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              !parts.contains(where: { ["frameworks", "plugins", "watch", "_codesignature"].contains($0.lowercased()) || $0.lowercased().hasSuffix(".framework") || $0.lowercased().hasSuffix(".appex") }) else { throw fail(.unsafe) }
        var cursor = base
        for part in parts {
            cursor.appendPathComponent(part)
            let values = try cursor.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw fail(.unsafe) }
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: cursor.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.referenceCount] as? NSNumber)?.intValue ?? 1 == 1,
              ((attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o111 == 0 else { throw fail(.unsafe) }
        guard cursor.resolvingSymlinksInPath().path.hasPrefix(base.resolvingSymlinksInPath().path + "/") else { throw fail(.unsafe) }
        return cursor
    }

    static func metadata(_ url: URL, beforeDecode: ((AVAudioFrameCount, Double) throws -> Void)? = nil) throws -> Metadata {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, size <= maximumBytes else { throw fail(.limits) }
        var handle: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &handle) == noErr, let handle else { throw fail(.invalid) }
        defer { AudioFileClose(handle) }
        var container: AudioFileTypeID = 0
        var count = UInt32(MemoryLayout<AudioFileTypeID>.size)
        guard AudioFileGetProperty(handle, kAudioFilePropertyFileFormat, &count, &container) == noErr else { throw fail(.invalid) }
        if [kAudioFileMPEG4Type, kAudioFileM4AType].contains(container) {
            let asset = AVURLAsset(url: url)
            // A movie is not an app sound. Do not replace its audio and silently discard video.
            guard asset.tracks(withMediaType: .video).isEmpty,
                  asset.tracks(withMediaType: .audio).count == 1 else { throw fail(.unsupported) }
        }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        var asbd = AudioStreamBasicDescription()
        count = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioFileGetProperty(handle, kAudioFilePropertyDataFormat, &count, &asbd) == noErr else { throw fail(.invalid) }
        guard asbd.mSampleRate.isFinite, (8000...96000).contains(asbd.mSampleRate),
              (1...2).contains(asbd.mChannelsPerFrame), file.length > 0,
              Double(file.length) / asbd.mSampleRate <= maximumSeconds else { throw fail(.limits) }
        // Decode the whole bounded file, not just its header, before accepting a preview.
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) else { throw fail(.invalid) }
        var decoded: AVAudioFramePosition = 0
        while file.framePosition < file.length {
            try Task.checkCancellation()
            let requested = AVAudioFrameCount(min(4096, file.length - file.framePosition))
            try beforeDecode?(requested, asbd.mSampleRate)
            try file.read(into: buffer, frameCount: requested)
            guard buffer.frameLength > 0 else { throw fail(.invalid) }
            decoded += AVAudioFramePosition(buffer.frameLength)
        }
        guard decoded == file.length else { throw fail(.invalid) }
        return Metadata(container: container, asbd: asbd, frames: file.length)
    }

    /// Header-only description of an original for LISTING. Applies no replacement limits (size, duration,
    /// rate, channels); those only decide whether the entry is editable. Throws only for this one file.
    static func listingMetadata(_ url: URL) throws -> (meta: Metadata, size: Int) {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0 else { throw fail(.invalid) }
        var handle: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &handle) == noErr, let handle else { throw fail(.invalid) }
        defer { AudioFileClose(handle) }
        var container: AudioFileTypeID = 0
        var count = UInt32(MemoryLayout<AudioFileTypeID>.size)
        guard AudioFileGetProperty(handle, kAudioFilePropertyFileFormat, &count, &container) == noErr else { throw fail(.invalid) }
        if [kAudioFileMPEG4Type, kAudioFileM4AType].contains(container) {
            let asset = AVURLAsset(url: url)
            guard asset.tracks(withMediaType: .video).isEmpty,
                  asset.tracks(withMediaType: .audio).count == 1 else { throw fail(.unsupported) }
        }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        var asbd = AudioStreamBasicDescription()
        count = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioFileGetProperty(handle, kAudioFilePropertyDataFormat, &count, &asbd) == noErr,
              asbd.mSampleRate.isFinite, asbd.mSampleRate > 0, asbd.mChannelsPerFrame > 0, file.length > 0 else { throw fail(.invalid) }
        return (Metadata(container: container, asbd: asbd, frames: file.length), size)
    }

    /// One entry, validated with component-level path checks. Over-limit files are listed but not editable.
    static func makeEntry(_ relative: String, inside app: URL) throws -> Entry {
        let checked = try safeFile(relative, inside: app)
        let (meta, size) = try listingMetadata(checked)
        let withinLimits = size <= maximumBytes && meta.seconds <= maximumSeconds
            && (8000...96000).contains(meta.asbd.mSampleRate) && (1...2).contains(meta.asbd.mChannelsPerFrame)
        return Entry(id: relative, original: checked, seconds: meta.seconds,
                     format: "\(meta.label) · \(Int(meta.asbd.mSampleRate)) Hz · \(meta.asbd.mChannelsPerFrame) ch",
                     editable: withinLimits && meta.writable)
    }

    /// Streams the app tree incrementally with no total cap. Each call is bounded by a page of entries
    /// and a visit budget, so it never blocks for long; call again to continue. Per-file failures
    /// only increment 'skipped'. Only a missing root or cancellation throws.
    final class Scanner {
        let app: URL
        let executable: String?
        private final class ReadErrors { var count = 0 }
        private let readErrors: ReadErrors
        private let walk: FileManager.DirectoryEnumerator
        private(set) var finished = false
        private(set) var skipped = 0
        init(app: URL, executable: String?) throws {
            let rootValues = try app.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true else { throw SigningSoundWorkspace.fail(.invalid) }
            self.app = app.resolvingSymlinksInPath().standardizedFileURL
            self.executable = executable
            let errors = ReadErrors()
            self.readErrors = errors
            guard let walk = FileManager.default.enumerator(at: self.app, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [], errorHandler: { _, _ in errors.count += 1; return true }) else { throw SigningSoundWorkspace.fail(.invalid) }
            self.walk = walk
        }
        func next(limit: Int, visitBudget: Int) throws -> [Entry] {
            var page: [Entry] = []
            var visited = 0
            while page.count < limit, visited < visitBudget {
                try Task.checkCancellation()
                guard let url = walk.nextObject() as? URL else { finished = true; break }
                visited += 1
                guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { skipped += 1; continue }
                if values.isSymbolicLink == true { walk.skipDescendants(); continue }
                if values.isDirectory == true {
                    if ["Frameworks", "PlugIns", "Watch", "_CodeSignature"].contains(url.lastPathComponent) || ["framework", "appex"].contains(url.pathExtension.lowercased()) { walk.skipDescendants() }
                    continue
                }
                guard SigningSoundWorkspace.extensions.contains(url.pathExtension.lowercased()) else { continue }
                let components = url.standardizedFileURL.pathComponents
                let rootComponents = app.pathComponents
                guard components.count > rootComponents.count,
                      Array(components.prefix(rootComponents.count)) == rootComponents else { skipped += 1; continue }
                let relative = components.dropFirst(rootComponents.count).joined(separator: "/")
                guard relative != executable else { continue }
                do { page.append(try SigningSoundWorkspace.makeEntry(relative, inside: app)) }
                catch is CancellationError { throw CancellationError() }
                catch { skipped += 1 }
            }
            skipped += readErrors.count
            readErrors.count = 0
            return page.sorted { $0.id < $1.id }
        }
    }

    /// Entries loaded so far (first page after open; more via loadMore).
    var entries: [Entry] { lock.lock(); defer { lock.unlock() }; return loaded }
    var skippedCount: Int { lock.lock(); defer { lock.unlock() }; return skipped }
    var hasMore: Bool { lock.lock(); defer { lock.unlock() }; return !scanFinished }

    /// Loads the next page, continuing the enumeration where it stopped. Returns the number added.
    @discardableResult
    func loadMore(limit: Int = 100) throws -> Int {
        scanLock.lock(); defer { scanLock.unlock() }
        try Task.checkCancellation()
        lock.lock(); let done = scanFinished; lock.unlock()
        guard !done else { return 0 }
        let page = try scanner.next(limit: max(1, min(limit, 100)), visitBudget: 20000)
        lock.lock()
        loaded.append(contentsOf: page); skipped = scanner.skipped; scanFinished = scanner.finished
        lock.unlock()
        return page.count
    }

    /// Direct lookup for recipes and auto-update, independent of which page is loaded.
    func entry(id: String) throws -> Entry {
        guard id != executable else { throw Self.fail(.unsupported) }
        return try Self.makeEntry(id, inside: app)
    }

    static func open(_ ipa: URL) throws -> SigningSoundWorkspace {
        let root = try MirsaManagedTmp.begin("sign-sounds")
        do {
            let extraction = root.appendingPathComponent("extracted", isDirectory: true)
            try IPAEditorService.run("extract", input: ipa, output: extraction)
            try Task.checkCancellation()
            let app = try IPAEditorService.app(in: extraction)
            let info = try IPAEditorService.info(in: app)
            let executable = info["CFBundleExecutable"] as? String
            let scanner = try Scanner(app: app, executable: executable)
            let workspace = SigningSoundWorkspace(root: root, extraction: extraction, app: app, executable: executable, scanner: scanner)
            try workspace.loadMore()
            return workspace
        } catch { MirsaManagedTmp.end(root); throw error }
    }

    /// Snapshot bridge for existing auto-update capture callers.
    func selectedReplacements() -> [String: URL] {
        lock.lock(); defer { lock.unlock() }; return replacements
    }

    func replacement(_ entry: Entry) -> URL? {
        lock.lock(); defer { lock.unlock() }; return replacements[entry.id]
    }
    func reset(_ entry: Entry) {
        lock.lock(); let old = replacements.removeValue(forKey: entry.id); lock.unlock()
        if let old { try? FileManager.default.removeItem(at: old) }
    }
    func recipe() throws -> [SigningSoundReplacement] {
        lock.lock(); let selected = replacements; lock.unlock()
        return try selected.sorted { $0.key < $1.key }.map {
            try SigningSoundStore.save($0.value, targetPath: $0.key)
        }
    }

    func restore(_ recipe: [SigningSoundReplacement]) throws {
        try SigningSoundStore.validate(recipe)
        for choice in recipe {
            try Task.checkCancellation()
            guard let entry = try? entry(id: choice.targetPath) else { throw Self.fail(.missingReplacement) }
            try replace(entry, with: SigningSoundStore.resource(choice))
        }
    }

    /// Trim from the end or append silence to exactly the original decoded frame count.
    /// No speed/pitch changes. AAC packetization is checked after the encoder closes.
    func replace(_ entry: Entry, with source: URL, persist: Bool = false) throws {
        guard entry.editable, try Self.makeEntry(entry.id, inside: app).editable, entry.id != executable else { throw Self.fail(.unsupported) }
        lock.lock(); let count = replacements.keys.filter { $0 != entry.id }.count; lock.unlock()
        guard count < Self.maximumReplacementCount else { throw Self.fail(.limits) }
        let original = try Self.safeFile(entry.id, inside: app)
        let out = try Self.converted(source, matching: original, inside: root)
        var accepted = false
        defer { if !accepted { try? FileManager.default.removeItem(at: out) } }
        lock.lock()
        guard replacements.keys.filter({ $0 != entry.id }).count < Self.maximumReplacementCount else {
            lock.unlock(); throw Self.fail(.limits)
        }
        let total = replacements.filter { $0.key != entry.id }.values.reduce(0) {
            $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        } + ((try? out.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Self.maximumBytes)
        guard total <= Self.maximumReplacementBytes else { lock.unlock(); throw Self.fail(.limits) }
        if persist {
            do { _ = try SigningSoundStore.save(out, targetPath: entry.id) }
            catch { lock.unlock(); throw error }
        }
        // Cancellation during durable hashing/writing must not publish a new selection.
        do { try Task.checkCancellation() }
        catch { lock.unlock(); throw error }
        let old = replacements.updateValue(out, forKey: entry.id)
        lock.unlock()
        accepted = true
        if let old { try? FileManager.default.removeItem(at: old) }
    }

    /// CallKit/system alerts cannot play AAC-in-CAF even when a media player can.
    /// Keep the resource name and CAF container, but use notification-safe PCM16.
    /// Other app media retains its original codec; never infer a container from a suffix.
    static func replacementMetadata(matching original: URL) throws -> Metadata {
        let originalMetadata = try metadata(original)
        let name = original.deletingPathExtension().lastPathComponent.lowercased()
        let alertName = ["ringtone", "notification", "alert", "tone", "incoming_call", "call_ringing"]
            .contains { name.contains($0) }
        guard originalMetadata.container == kAudioFileCAFType, alertName else { return originalMetadata }
        guard originalMetadata.seconds < 30 else { throw fail(.limits) }
        guard let pcm = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                      sampleRate: originalMetadata.asbd.mSampleRate,
                                      channels: originalMetadata.asbd.mChannelsPerFrame,
                                      interleaved: true) else { throw fail(.unsupported) }
        return Metadata(container: originalMetadata.container, asbd: pcm.streamDescription.pointee,
                        frames: originalMetadata.frames)
    }

    /// Full decode plus the same playback parser used by the editor, without activating
    /// an audio session/hardware or interrupting audio while a background signer runs.
    static func validatePlayback(_ url: URL, matching target: Metadata) throws {
        let result = try metadata(url)
        let mask = kAudioFormatFlagIsFloat | kAudioFormatFlagIsBigEndian | kAudioFormatFlagIsSignedInteger
        guard result.container == target.container, result.asbd.mFormatID == target.asbd.mFormatID,
              result.asbd.mSampleRate == target.asbd.mSampleRate,
              abs(result.frames - target.frames) <= target.frameTolerance,
              result.asbd.mChannelsPerFrame == target.asbd.mChannelsPerFrame,
              target.isAAC || target.isMP3 || (result.asbd.mBitsPerChannel == target.asbd.mBitsPerChannel
                && result.asbd.mFormatFlags & mask == target.asbd.mFormatFlags & mask) else { throw fail(.unsupported) }
        let player = try AVAudioPlayer(contentsOf: url)
        guard player.duration.isFinite, player.duration > 0,
              player.numberOfChannels == Int(target.asbd.mChannelsPerFrame),
              player.format.sampleRate == target.asbd.mSampleRate else { throw fail(.invalid) }
    }

    /// Shared native converter for editor and persisted recipes on an extracted signing copy.
    static func converted(_ source: URL, matching original: URL, inside root: URL) throws -> URL {
        let target = try Self.replacementMetadata(matching: original)
        guard target.writable else { throw Self.fail(.unsupported) }
        _ = try Self.metadata(source)
        guard let suffix = target.outputExtension else { throw Self.fail(.unsupported) }
        // Pick a real encoder container, independent of misleading bundle filename suffixes.
        // The resulting file is copied back to the exact original resource path at pack time.
        let out = root.appendingPathComponent(UUID().uuidString).appendingPathExtension(suffix)
        var accepted = false
        defer { if !accepted { try? FileManager.default.removeItem(at: out) } }
        let input = try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: target.asbd.mSampleRate, channels: target.asbd.mChannelsPerFrame, interleaved: false),
              let channelFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: input.processingFormat.sampleRate, channels: target.asbd.mChannelsPerFrame, interleaved: false),
              let converter = AVAudioConverter(from: channelFormat, to: format),
              let incoming = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 8192),
              let mapped = AVAudioPCMBuffer(pcmFormat: channelFormat, frameCapacity: 8192),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else { throw Self.fail(.unsupported) }
        do {
            let writer = try NativeWriter(out, target: target, pcm: format, original: original)
            defer { writer.abort() }
            var written: AVAudioFramePosition = 0
            var inputError: Error?
            var inputEnded = false
            var finished = false
            var stalls = 0
            while written < target.frames {
                try Task.checkCancellation()
                let remaining = AVAudioFrameCount(min(4096, target.frames - written))
                output.frameLength = 0
                if !finished {
                    var error: NSError?
                    let status = converter.convert(to: output, error: &error) { requested, state in
                        do {
                            try Task.checkCancellation()
                            // The converter can pull again after consuming the last buffer.
                            // Never ask AVAudioFile to read past EOF (it can throw nilError).
                            let available = input.length - input.framePosition
                            guard !inputEnded, available > 0 else {
                                inputEnded = true
                                state.pointee = .endOfStream
                                return nil
                            }
                            guard requested > 0 else { state.pointee = .noDataNow; return nil }
                            let count = min(requested, incoming.frameCapacity, AVAudioFrameCount(min(available, AVAudioFramePosition(incoming.frameCapacity))))
                            try input.read(into: incoming, frameCount: count)
                            guard incoming.frameLength > 0 else { throw Self.fail(.invalid) }
                            mapped.frameLength = incoming.frameLength
                            guard let src = incoming.floatChannelData, let dst = mapped.floatChannelData else { throw Self.fail(.invalid) }
                            for n in 0..<Int(incoming.frameLength) {
                                if input.processingFormat.channelCount == 2 && channelFormat.channelCount == 1 {
                                    dst[0][n] = (src[0][n] + src[1][n]) * 0.5
                                } else {
                                    for ch in 0..<Int(channelFormat.channelCount) {
                                        dst[ch][n] = src[min(ch, Int(input.processingFormat.channelCount) - 1)][n]
                                    }
                                }
                            }
                            state.pointee = .haveData
                            return mapped
                        } catch { inputError = error; state.pointee = .endOfStream; return nil }
                    }
                    if let inputError { throw inputError }
                    if let error { throw error }
                    guard status != .error else { throw Self.fail(.invalid) }
                    // Drain all buffered SRC output before deciding that remaining frames are silence.
                    finished = status == .endOfStream && output.frameLength == 0
                    if output.frameLength == 0 && !finished {
                        stalls += 1
                        guard stalls < 8 else { throw Self.fail(.invalid) }
                        continue
                    }
                    stalls = 0
                }
                if output.frameLength == 0 {
                    output.frameLength = remaining
                    for channel in 0..<Int(format.channelCount) {
                        guard let samples = output.floatChannelData?[channel] else { throw Self.fail(.invalid) }
                        samples.update(repeating: 0, count: Int(remaining))
                    }
                } else { output.frameLength = min(output.frameLength, remaining) }
                try writer.write(from: output)
                written += AVAudioFramePosition(output.frameLength)
            }
            try writer.finish()
        } // Close the writer before inspecting real output bytes.
        try Task.checkCancellation()
        try Self.validatePlayback(out, matching: target)
        try Task.checkCancellation()
        accepted = true
        return out
    }

    /// Bounded PCM chunks enter the native encoder. Explicit dispose flushes AAC packets
    /// and writes cookies/packet tables before the output is reopened for full decode.
    private final class NativeWriter {
        private var extended: ExtAudioFileRef?
        private var pcmFile: AVAudioFile?
        private var mp3: SigningSoundMP3?
        init(_ url: URL, target: Metadata, pcm: AVAudioFormat, original: URL) throws {
            if target.isMP3 {
                mp3 = try SigningSoundMP3(url: url, rate: target.asbd.mSampleRate, channels: target.asbd.mChannelsPerFrame)
                return
            }
            if !target.isAAC {
                let source = try AVAudioFile(forReading: original)
                var settings = source.fileFormat.settings
                if source.fileFormat.streamDescription.pointee.mFormatID != target.asbd.mFormatID
                    || source.fileFormat.streamDescription.pointee.mBitsPerChannel != target.asbd.mBitsPerChannel {
                    settings = [AVFormatIDKey: kAudioFormatLinearPCM,
                                AVSampleRateKey: target.asbd.mSampleRate,
                                AVNumberOfChannelsKey: target.asbd.mChannelsPerFrame,
                                AVLinearPCMBitDepthKey: target.asbd.mBitsPerChannel,
                                AVLinearPCMIsFloatKey: false,
                                AVLinearPCMIsBigEndianKey: false,
                                AVLinearPCMIsNonInterleaved: false]
                }
                pcmFile = try AVAudioFile(forWriting: url, settings: settings,
                                         commonFormat: .pcmFormatFloat32, interleaved: false)
                return
            }
            var compressed = AudioStreamBasicDescription()
            compressed.mSampleRate = target.asbd.mSampleRate
            compressed.mFormatID = kAudioFormatMPEG4AAC
            compressed.mChannelsPerFrame = target.asbd.mChannelsPerFrame
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            guard AudioFormatGetProperty(kAudioFormatProperty_FormatInfo, 0, nil, &size, &compressed) == noErr else {
                throw SigningSoundWorkspace.fail(.unsupported)
            }
            var created: ExtAudioFileRef?
            let status = ExtAudioFileCreateWithURL(url as CFURL, target.container, &compressed,
                                                  nil, 0, &created)
            guard status == noErr, let created else { throw SigningSoundWorkspace.fail(.unsupported) }
            extended = created
            var client = pcm.streamDescription.pointee
            let configured = ExtAudioFileSetProperty(created, kExtAudioFileProperty_ClientDataFormat,
                                                     UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &client)
            guard configured == noErr else {
                abort()
                throw SigningSoundWorkspace.fail(.unsupported)
            }
        }
        func write(from buffer: AVAudioPCMBuffer) throws {
            try Task.checkCancellation()
            if let mp3 {
                try mp3.write(from: buffer)
            } else if let extended {
                guard ExtAudioFileWrite(extended, buffer.frameLength, buffer.audioBufferList) == noErr else {
                    throw SigningSoundWorkspace.fail(.invalid)
                }
            } else if let pcmFile {
                try pcmFile.write(from: buffer)
            } else { throw SigningSoundWorkspace.fail(.invalid) }
        }
        func finish() throws {
            if let encoder = mp3 {
                try encoder.finish()
                mp3 = nil
            }
            pcmFile = nil
            if let handle = extended {
                extended = nil
                guard ExtAudioFileDispose(handle) == noErr else { throw SigningSoundWorkspace.fail(.invalid) }
            }
        }
        func abort() {
            mp3?.abort()
            mp3 = nil
            pcmFile = nil
            if let handle = extended { extended = nil; ExtAudioFileDispose(handle) }
        }
        deinit { abort() }
    }

    /// A second owned extraction is the sole place edits are applied; signing remains native.
    func signingInput() throws -> URL {
        lock.lock(); let selected = replacements; lock.unlock()
        let packRoot = root.appendingPathComponent("pack-\(UUID().uuidString)", isDirectory: true)
        var completed = false
        defer { if !completed { try? FileManager.default.removeItem(at: packRoot) } }
        try FileManager.default.copyItem(at: extraction, to: packRoot)
        let copiedApp = try IPAEditorService.app(in: packRoot)
        let previous = try SigningSoundStore.appliedResources(in: copiedApp)
        for (relative, replacement) in selected {
            try Task.checkCancellation()
            let target = try Self.safeFile(relative, inside: copiedApp)
            let policy = try Self.replacementMetadata(matching: target)
            try Self.validatePlayback(replacement, matching: policy)
            let data = try Data(contentsOf: replacement)
            try data.write(to: target, options: .atomic)
            // System sound readers must retain bundle-readable permissions, not blob permissions.
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
            guard try Data(contentsOf: target) == data else { throw Self.fail(.invalid) }
            try Self.validatePlayback(target, matching: policy)
        }
        try SigningSoundStore.recordApplied(paths: Array(selected.keys), in: copiedApp, previous: previous)
        let ipa = root.appendingPathComponent("edited-\(UUID().uuidString).ipa")
        do {
            try IPAEditorService.run("pack", input: packRoot, output: ipa)
            try Task.checkCancellation()
            try FileManager.default.removeItem(at: packRoot)
            completed = true
            return ipa
        } catch { try? FileManager.default.removeItem(at: ipa); throw error }
    }
}
