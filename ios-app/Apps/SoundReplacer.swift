import Foundation
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// Sounds replacement («الأصوات»).
///
/// Scans the extracted app copy for audio files (main app + .appex +
/// .bundle), previews them, and stages replacements as BundleOverlay
/// writeFile ops. PersonalCertificateSigner.prepare applies the overlay to
/// the signing workspace copy right after extraction — before injection and
/// signing — so the signed app contains the replaced sounds. The original
/// IPA is never modified: restore drops the op (and its staged blob), and
/// the original bytes always live in the extracted original copy under
/// MirsaBundleFiles/<appID>/original.
///
/// Replacements come from two sources, both funnelled through the same
/// convert → stage → writeFile path:
///  - Files: the user picks an audio file; it is converted to the original
///    file's format (AVFoundation), same name, same path.
///  - «إنشاء صوت»: the user types text; SoundTTSClient asks the server for
///    generated audio, which then takes the same path.

// MARK: - Model

struct SoundFile: Identifiable, Equatable {
    /// Bundle-relative path, "/"-separated (e.g. "notify.caf" or
    /// "PlugIns/Widget.appex/notify.caf").
    let path: String
    let name: String
    let size: Int
    /// Lowercased extension: mp3, m4a, caf, wav, aiff.
    let format: String
    var id: String { path }
    /// Directory part of the path, "" = main app bundle root.
    var directory: String { (path as NSString).deletingLastPathComponent }
    var displaySize: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }
}

// MARK: - Discovery

enum SoundScanner {
    static let audioExtensions: Set<String> = ["mp3", "m4a", "caf", "wav", "aiff"]

    static func isAudio(path: String) -> Bool {
        audioExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    /// Enumerates the extracted .app tree (main bundle, .appex, .bundle).
    /// Symlinks and hidden files are skipped; results are sorted by path.
    static func scan(root: URL) -> [SoundFile] {
        var out: [SoundFile] = []
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let ext = url.pathExtension.lowercased()
            guard audioExtensions.contains(ext) else { continue }
            guard url.path.hasPrefix(root.path + "/") else { continue }
            let rel = String(url.path.dropFirst(root.path.count + 1))
            out.append(SoundFile(path: rel, name: url.lastPathComponent, size: values.fileSize ?? 0, format: ext))
        }
        return out.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}

// MARK: - Format conversion (AVFoundation)

enum SoundFormatConverter {
    static let maxInputBytes = BundleLimits.maxImportBytes // 64 MB, same as bundle imports

    enum Failure: Error, LocalizedError {
        case unreadable
        case tooLarge(Int)
        case unsupportedTarget(String)
        /// AVFoundation cannot encode MP3 on iOS — the user must pick an MP3 file.
        case mp3NotSupported
        case conversionFailed(String)
        var errorDescription: String? {
            switch self {
            case .unreadable:
                return tr("Could not read this sound file.", "ما قدرنا نقرأ هالصوت.", ckb: "Could not read this sound file.", kmr: "Could not read this sound file.")
            case let .tooLarge(n):
                return tr("This sound is too large (\(n) bytes).", "هالصوت كبير (\(n) بايت).", ckb: "This sound is too large (\(n) bytes).", kmr: "This sound is too large (\(n) bytes).")
            case let .unsupportedTarget(ext):
                return tr("Format .\(ext) is not supported.", "الصيغة .\(ext) مو مدعومة.", ckb: "Format .\(ext) is not supported.", kmr: "Format .\(ext) is not supported.")
            case .mp3NotSupported:
                return tr("Could not convert this sound. MP3 encoding is not supported — pick an MP3 file instead.", "ما قدرنا نحوّل هالصوت. ترميز MP3 مو مدعوم — اختار ملف MP3.", ckb: "Could not convert this sound. MP3 encoding is not supported — pick an MP3 file instead.", kmr: "Could not convert this sound. MP3 encoding is not supported — pick an MP3 file instead.")
            case let .conversionFailed(detail):
                return tr("Sound conversion failed: \(detail)", "فشل تحويل الصوت: \(detail)", ckb: "Sound conversion failed: \(detail)", kmr: "Sound conversion failed: \(detail)")
            }
        }
    }

    /// Converts `source` to `targetExtension` and returns the converted file
    /// (a temp file the caller owns). Same format = returned as-is, no work.
    static func convert(source: URL, to targetExtension: String) async throws -> URL {
        let target = targetExtension.lowercased()
        let sourceExt = source.pathExtension.lowercased()
        guard SoundScanner.audioExtensions.contains(target) else { throw Failure.unsupportedTarget(target) }
        guard FileManager.default.fileExists(atPath: source.path) else { throw Failure.unreadable }
        if let size = (try? FileManager.default.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.intValue,
           size > maxInputBytes { throw Failure.tooLarge(size) }
        if sourceExt == target { return source }
        guard target != "mp3" else { throw Failure.mp3NotSupported }
        let asset = AVURLAsset(url: source)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw Failure.unreadable }
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("mirsa-sound-\(UUID().uuidString).\(target)")
        switch target {
        case "m4a":
            try await exportM4A(asset: asset, to: out)
        case "wav":
            try await transcodePCM(asset: asset, to: out, fileType: .wav, bigEndian: false)
        case "aiff":
            try await transcodePCM(asset: asset, to: out, fileType: .aiff, bigEndian: true)
        case "caf":
            try await transcodePCM(asset: asset, to: out, fileType: .caf, bigEndian: false)
        default:
            throw Failure.unsupportedTarget(target)
        }
        return out
    }

    private static func exportM4A(asset: AVAsset, to outputURL: URL) async throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw Failure.conversionFailed("export session")
        }
        session.outputURL = outputURL
        session.outputFileType = .m4a
        await session.export()
        guard session.status == .completed else {
            throw Failure.conversionFailed(session.error?.localizedDescription ?? "export failed")
        }
    }

    /// Decode to 16-bit PCM and write it into a WAV/AIFF/CAF container.
    /// Fixed 44.1 kHz stereo: the container format is what the app checks,
    /// and up/down-sampling to the common rate keeps the file playable.
    private static func transcodePCM(asset: AVAsset, to outputURL: URL, fileType: AVFileType, bigEndian: Bool) async throws {
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else { throw Failure.unreadable }
        let pcm: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: bigEndian,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleavedKey: false,
        ]
        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: asset) } catch { throw Failure.conversionFailed(error.localizedDescription) }
        let readerOutput = AVAssetReaderTrackOutput(track: track, outputSettings: pcm)
        reader.add(readerOutput)
        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: outputURL, fileType: fileType) } catch { throw Failure.conversionFailed(error.localizedDescription) }
        let writerInput = AVAssetWriterInput(mediaType: .audio, outputSettings: pcm)
        writer.add(writerInput)
        guard writer.startWriting() else { throw Failure.conversionFailed(writer.error?.localizedDescription ?? "writer start") }
        writer.startSession(atSourceTime: .zero)
        guard reader.startReading() else { throw Failure.conversionFailed(reader.error?.localizedDescription ?? "reader start") }
        let queue = DispatchQueue(label: "mirsa.sound.transcode")
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            var finished = false
            func finish(_ error: Error?) {
                guard !finished else { return }
                finished = true
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            }
            writerInput.requestMediaDataWhenReady(on: queue) {
                while writerInput.isReadyForMoreMediaData {
                    if reader.status == .failed {
                        finish(Failure.conversionFailed(reader.error?.localizedDescription ?? "reader failed"))
                        return
                    }
                    if let sample = readerOutput.copyNextSampleBuffer() {
                        if !writerInput.append(sample) {
                            finish(Failure.conversionFailed(writer.error?.localizedDescription ?? "writer append"))
                            return
                        }
                    } else {
                        writerInput.markAsFinished()
                        writer.finishWriting {
                            if writer.status == .failed {
                                finish(Failure.conversionFailed(writer.error?.localizedDescription ?? "writer finish"))
                            } else { finish(nil) }
                        }
                        return
                    }
                }
            }
        }
    }
}

// MARK: - Server text-to-speech («إنشاء صوت»)

enum SoundTTSClient {
    /// TODO(server): no text-to-speech endpoint exists yet (2026-12-01).
    /// This client is wired and ready: POST the forge staging server with
    /// {"action": "sound_tts", "text": ..., "language": ...} and the shared
    /// forge device token (same auth as DylibForgeClient). The server answers
    /// 200 with raw audio bytes and an audio/* Content-Type. Until the server
    /// implements the action, every call fails with .notConfigured and the UI
    /// says so plainly — never a silent fake.
    static let maxTextCharacters = 500
    static let maxAudioBytes = 16 * 1024 * 1024

    enum Failure: Error, LocalizedError {
        case textEmpty
        case textTooLong
        case notConfigured
        case unauthorized
        case dailyLimit
        case tooLarge
        case invalidResponse
        case server(String)
        case network(Error)
        var errorDescription: String? {
            switch self {
            case .textEmpty:
                return tr("Write some text first.", "اكتب نص أولاً.", ckb: "Write some text first.", kmr: "Write some text first.")
            case .textTooLong:
                return tr("Text is too long (max \(maxTextCharacters) characters).", "النص طويل (الحد \(maxTextCharacters) حرف).", ckb: "Text is too long (max \(maxTextCharacters) characters).", kmr: "Text is too long (max \(maxTextCharacters) characters).")
            case .notConfigured:
                return tr("Voice creation is not available on the server yet.", "خدمة إنشاء الصوت مو مفعّلة على السيرفر بعد.", ckb: "Voice creation is not available on the server yet.", kmr: "Voice creation is not available on the server yet.")
            case .unauthorized:
                return DylibForgeText.registrationUnavailable
            case .dailyLimit:
                return DylibForgeText.dailyLimit
            case .tooLarge:
                return tr("The generated sound is too large.", "الصوت المولّد كبير.", ckb: "The generated sound is too large.", kmr: "The generated sound is too large.")
            case .invalidResponse:
                return tr("The server answered with something that is not a sound.", "السيرفر رد بشي مو صوت.", ckb: "The server answered with something that is not a sound.", kmr: "The server answered with something that is not a sound.")
            case let .server(code):
                return tr("Server error: \(code)", "خطأ بالسيرفر: \(code)", ckb: "Server error: \(code)", kmr: "Server error: \(code)")
            case .network:
                return DylibForgeText.networkError
            }
        }
    }

    /// Asks the server to speak `text`; returns raw audio bytes and their
    /// extension (sniffed from Content-Type, m4a when unknown).
    static func generate(text: String, language: String) async throws -> (data: Data, ext: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Failure.textEmpty }
        guard trimmed.count <= maxTextCharacters else { throw Failure.textTooLong }
        let token = try await DylibForgeRegistration.shared.ensureToken()
        var req = URLRequest(url: DylibForgeClient.base, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["action": "sound_tts", "text": trimmed, "language": language])
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.urlCache = nil
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: req) } catch { throw Failure.network(error) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200:
            guard !data.isEmpty else { throw Failure.invalidResponse }
            guard data.count <= maxAudioBytes else { throw Failure.tooLarge }
            return (data, ext(from: (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")))
        case 401:
            throw Failure.unauthorized
        case 404, 501:
            throw Failure.notConfigured
        case 429:
            throw Failure.dailyLimit
        default:
            let code = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            if code == "sound_tts_not_configured" || code == "not_configured" { throw Failure.notConfigured }
            throw Failure.server(code ?? "server_\(status)")
        }
    }

    private static func ext(from contentType: String?) -> String {
        let t = (contentType ?? "").lowercased()
        if t.contains("audio/mpeg") { return "mp3" }
        if t.contains("audio/mp4") || t.contains("audio/x-m4a") { return "m4a" }
        if t.contains("audio/wav") || t.contains("audio/x-wav") { return "wav" }
        if t.contains("audio/aiff") || t.contains("audio/x-aiff") { return "aiff" }
        if t.contains("audio/x-caf") { return "caf" }
        return "m4a"
    }
}

// MARK: - Store (scan / preview / replace / restore)

@MainActor final class SoundReplacementStore: ObservableObject {
    static let audioTypes: [UTType] = ([.audio] + ["caf"].compactMap { UTType(filenameExtension: $0) })

    @Published var sounds: [SoundFile] = []
    @Published var loaded = false
    @Published var scanning = false
    @Published var busyPath: String?
    @Published var generatingPath: String?
    @Published var playingPath: String?
    private var player: AVAudioPlayer?
    private var playTimer: Timer?

    /// Extracts the project's IPA once (original stays untouched, same as the
    /// file manager) and scans the extracted copy for audio files.
    func load(ipa: URL, dirs: (original: URL, staging: URL)) async throws {
        guard !scanning else { return }
        scanning = true
        defer { scanning = false }
        let root = try await ensureOriginal(ipa: ipa, dirs: dirs)
        let found = await Task.detached(priority: .userInitiated) { SoundScanner.scan(root: root) }.value
        sounds = found
        loaded = true
    }

    private func ensureOriginal(ipa: URL, dirs: (original: URL, staging: URL)) async throws -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: dirs.original.path) { return dirs.original }
        return try await Task.detached(priority: .userInitiated) {
            let tmp = dirs.original.deletingLastPathComponent()
                .appendingPathComponent("extract-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmp.deletingLastPathComponent(), withIntermediateDirectories: true)
            try IPAEditorService.run("extract", input: ipa, output: tmp)
            let app = try IPAEditorService.app(in: tmp)
            try fm.moveItem(at: app, to: dirs.original)
            try? fm.removeItem(at: tmp)
            return dirs.original
        }.value
    }

    // MARK: replacement state (derived from the project overlay)

    func replacementBlob(_ path: String, overlay: BundleOverlay?) -> String? {
        guard let overlay else { return nil }
        for op in overlay.ops.reversed() {
            if case let .writeFile(p, blob) = op, p == path { return blob }
        }
        return nil
    }

    func isReplaced(_ path: String, overlay: BundleOverlay?) -> Bool {
        replacementBlob(path, overlay: overlay) != nil
    }

    /// Shared path for Files replacements and server-generated sounds:
    /// convert to the original format, stage the result as a blob, and upsert
    /// a writeFile op. The previous op for this path (if any) is dropped and
    /// its blob deleted, so no stray copies pile up in staging.
    func applyReplacement(sound: SoundFile, fileURL: URL, appRoot: URL, staging: URL, overlay: inout BundleOverlay) async throws {
        busyPath = sound.path
        defer { busyPath = nil }
        let converted = try await SoundFormatConverter.convert(source: fileURL, to: sound.format)
        defer { if converted != fileURL { try? FileManager.default.removeItem(at: converted) } }
        let manager = try BundleFileManager(root: appRoot, stagingDirectory: staging, overlay: overlay)
        let blob = try manager.copyBlob(from: converted)
        removeWriteOps(for: sound.path, staging: staging, overlay: &overlay)
        overlay.ops.append(.writeFile(path: sound.path, blob: blob))
    }

    /// «رجّع الأصلي»: drops the replacement op (and its staged blob). The
    /// original bytes are untouched — they live in the extracted original
    /// copy, and the source IPA is never modified.
    func restore(sound: SoundFile, staging: URL, overlay: inout BundleOverlay) {
        removeWriteOps(for: sound.path, staging: staging, overlay: &overlay)
    }

    private func removeWriteOps(for path: String, staging: URL, overlay: inout BundleOverlay) {
        var blobs: [String] = []
        overlay.ops.removeAll { op in
            if case let .writeFile(p, blob) = op, p == path { blobs.append(blob); return true }
            return false
        }
        for blob in blobs { try? FileManager.default.removeItem(at: staging.appendingPathComponent(blob)) }
    }

    // MARK: preview

    func togglePreview(_ sound: SoundFile, appRoot: URL, overlay: BundleOverlay?, staging: URL) {
        if playingPath == sound.path { stopPreview(); return }
        stopPreview()
        let url: URL
        if let blob = replacementBlob(sound.path, overlay: overlay) {
            url = staging.appendingPathComponent(blob)
        } else {
            url = appRoot.appendingPathComponent(sound.path)
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            let p = try AVAudioPlayer(contentsOf: url)
            p.prepareToPlay()
            guard p.play() else { return }
            player = p
            playingPath = sound.path
            playTimer?.invalidate()
            playTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    if self.player?.isPlaying != true { self.stopPreview() }
                }
            }
        } catch { playingPath = nil }
    }

    func stopPreview() {
        playTimer?.invalidate(); playTimer = nil
        player?.stop(); player = nil
        playingPath = nil
    }
}
