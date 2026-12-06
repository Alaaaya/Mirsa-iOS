import XCTest
import AVFoundation
@testable import Mirsa

final class SigningSoundWorkspaceTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    private func audio(_ url: URL, frames: AVAudioFrameCount = 8000, rate: Double = 8000, channels: AVAudioChannelCount = 1) throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for channel in 0..<Int(channels) {
            let samples = try XCTUnwrap(buffer.floatChannelData?[channel])
            for n in 0..<Int(frames) { samples[n] = Float(sin(Double(n) * 0.1) * 0.2) }
        }
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false], commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
    }
    private func fixture() throws -> (URL, URL) {
        let root = try directory()
        let stage = root.appendingPathComponent("archive")
        let app = stage.appendingPathComponent("Payload/Fixture.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": "com.mirsa.soundfixture", "CFBundleExecutable": "Fixture", "CFBundleVersion": "1"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: app.appendingPathComponent("Info.plist"))
        try Data([0xcf, 0xfa, 0xed, 0xfe]).write(to: app.appendingPathComponent("Fixture"))
        try audio(app.appendingPathComponent("tone.wav"))
        let framework = app.appendingPathComponent("Frameworks/Fixture.framework")
        try FileManager.default.createDirectory(at: framework, withIntermediateDirectories: true)
        try audio(framework.appendingPathComponent("private.wav"))
        let ipa = root.appendingPathComponent("original.ipa")
        try IPAEditorService.run("pack", input: stage, output: ipa)
        return (root, ipa)
    }
    func testScanBudgetCountsCandidatesAndFailedReadReservations() throws {
        let budget = SigningSoundWorkspace.ScanBudget()
        // Charges do not depend on safeFile/metadata succeeding.
        for _ in 0..<250 { try budget.candidate() }
        XCTAssertThrowsError(try budget.candidate())
        XCTAssertEqual(budget.candidates, 251)
        XCTAssertTrue(budget.exhausted)

        let reads = SigningSoundWorkspace.ScanBudget()
        // Reservations remain spent even when the subsequent decoder fails.
        try reads.decode(480000, rate: 8000)
        try reads.decode(480000, rate: 8000)
        XCTAssertEqual(reads.seconds, 120)
        XCTAssertThrowsError(try reads.decode(1, rate: 8000))
        XCTAssertTrue(reads.exhausted)
        XCTAssertEqual(reads.frames, 960001)
    }

    func testMetadataCallsBudgetBeforeReadingAndPropagatesItsFailure() throws {
        let root = try directory()
        let good = root.appendingPathComponent("budget.wav")
        try audio(good)
        enum Stop: Error { case budget }
        var calls = 0
        XCTAssertThrowsError(try SigningSoundWorkspace.metadata(good, beforeDecode: { frames, rate in
            calls += 1
            XCTAssertEqual(frames, 4096)
            XCTAssertEqual(rate, 8000)
            throw Stop.budget
        })) { error in
            guard case Stop.budget = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertEqual(calls, 1)
    }

    func testPathGuards() throws {
        let root = try directory()
        try audio(root.appendingPathComponent("tone.wav"))
        XCTAssertNoThrow(try SigningSoundWorkspace.safeFile("tone.wav", inside: root))
        for value in ["", "../tone.wav", "/tone.wav", "./tone.wav", "a//tone.wav", "a\\tone.wav", "Frameworks/a.wav", "f.framework/a.wav", "PlugIns/a.wav", "Watch/a.wav", "_CodeSignature/a.wav", "a.appex/a.wav"] {
            XCTAssertThrowsError(try SigningSoundWorkspace.safeFile(value, inside: root), value)
        }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.wav"), withDestinationURL: root.appendingPathComponent("tone.wav"))
        XCTAssertThrowsError(try SigningSoundWorkspace.safeFile("link.wav", inside: root))
        try FileManager.default.linkItem(at: root.appendingPathComponent("tone.wav"), to: root.appendingPathComponent("hard.wav"))
        XCTAssertThrowsError(try SigningSoundWorkspace.safeFile("hard.wav", inside: root))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("tone.wav").path)
        XCTAssertThrowsError(try SigningSoundWorkspace.safeFile("tone.wav", inside: root))
    }
    func testMetadataRejectsFakeAudioAndExcessiveChannels() throws {
        let root = try directory()
        let fake = root.appendingPathComponent("fake.wav")
        try Data("not audio".utf8).write(to: fake)
        XCTAssertThrowsError(try SigningSoundWorkspace.metadata(fake))
        let surround = root.appendingPathComponent("surround.wav")
        try audio(surround, channels: 6)
        XCTAssertThrowsError(try SigningSoundWorkspace.metadata(surround))
        let good = root.appendingPathComponent("good.wav")
        try audio(good)
        let meta = try SigningSoundWorkspace.metadata(good)
        XCTAssertTrue(meta.writable)
        XCTAssertEqual(meta.frames, 8000)
        XCTAssertEqual(meta.seconds, 1, accuracy: 0.0001)
    }
    func testPaddingTrimmingResamplingResetAndSourcePreservation() throws {
        let (root, ipa) = try fixture()
        let before = try Data(contentsOf: ipa)
        let workspace = try SigningSoundWorkspace.open(ipa)
        XCTAssertEqual(workspace.entries.map(\.id), ["tone.wav"])
        let entry = try XCTUnwrap(workspace.entries.first)
        let originalBytes = try Data(contentsOf: entry.original)
        let short = root.appendingPathComponent("short.wav")
        try audio(short, frames: 4000)
        try workspace.replace(entry, with: short)
        let padded = try XCTUnwrap(workspace.replacement(entry))
        XCTAssertEqual(try SigningSoundWorkspace.metadata(padded).frames, 8000)
        let decoded = try AVAudioFile(forReading: padded, commonFormat: .pcmFormatFloat32, interleaved: false)
        decoded.framePosition = 6000
        let tail = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: decoded.processingFormat, frameCapacity: 1000))
        try decoded.read(into: tail)
        XCTAssertLessThan(abs(tail.floatChannelData![0][500]), 0.0001)
        let long = root.appendingPathComponent("long.wav")
        try audio(long, frames: 32000, rate: 16000, channels: 2)
        try workspace.replace(entry, with: long)
        XCTAssertFalse(FileManager.default.fileExists(atPath: padded.path))
        let converted = try XCTUnwrap(workspace.replacement(entry))
        let meta = try SigningSoundWorkspace.metadata(converted)
        XCTAssertEqual(meta.frames, 8000)
        XCTAssertEqual(meta.asbd.mSampleRate, 8000)
        XCTAssertEqual(meta.asbd.mChannelsPerFrame, 1)
        XCTAssertEqual(meta.asbd.mBitsPerChannel, 16)
        let edited = try workspace.signingInput()
        XCTAssertNotEqual(edited, ipa)
        XCTAssertEqual(try Data(contentsOf: ipa), before)
        XCTAssertEqual(try Data(contentsOf: entry.original), originalBytes)
        workspace.reset(entry)
        XCTAssertNil(workspace.replacement(entry))
        XCTAssertFalse(FileManager.default.fileExists(atPath: converted.path))
    }
    func testRealContainerWinsOverFilenameSuffix() throws {
        let (root, ipa) = try fixture()
        let workspace = try SigningSoundWorkspace.open(ipa)
        let entry = try XCTUnwrap(workspace.entries.first)
        let replacement = root.appendingPathComponent("input.caf")
        // A valid WAV named .caf is detected by real bytes, not suffix.
        let wav = root.appendingPathComponent("input.wav")
        try audio(wav)
        try FileManager.default.moveItem(at: wav, to: replacement)
        XCTAssertEqual(try SigningSoundWorkspace.metadata(replacement).container, kAudioFileWAVEType)
        try workspace.replace(entry, with: replacement)
        XCTAssertEqual(try SigningSoundWorkspace.metadata(XCTUnwrap(workspace.replacement(entry))).container, kAudioFileWAVEType)
    }
    func testPreCancelledReplacementDoesNotPublish() async throws {
        let (root, ipa) = try fixture()
        let workspace = try SigningSoundWorkspace.open(ipa)
        let entry = try XCTUnwrap(workspace.entries.first)
        let input = root.appendingPathComponent("input.wav")
        try audio(input)
        let worker = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            try workspace.replace(entry, with: input)
        }
        do { try await worker.value; XCTFail("Expected cancellation") }
        catch is CancellationError { }
        catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertNil(workspace.replacement(entry))
    }
    func testWorkspaceCleanupAndFailedReplacementPreservesSelection() throws {
        let (root, ipa) = try fixture()
        var workspace: SigningSoundWorkspace? = try SigningSoundWorkspace.open(ipa)
        let owned = try XCTUnwrap(workspace?.root)
        let entry = try XCTUnwrap(workspace?.entries.first)
        let good = root.appendingPathComponent("good.wav")
        try audio(good)
        try workspace?.replace(entry, with: good)
        let selected = workspace?.replacement(entry)
        let fake = root.appendingPathComponent("fake.wav")
        try Data("bad".utf8).write(to: fake)
        XCTAssertThrowsError(try workspace?.replace(entry, with: fake))
        XCTAssertEqual(workspace?.replacement(entry), selected)
        workspace = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: owned.path))
    }
    func testDurableChoiceSurvivesEditorCleanupAndDetectsTampering() throws {
        let (root, ipa) = try fixture()
        let blobRoot = try directory()
        var workspace: SigningSoundWorkspace? = try SigningSoundWorkspace.open(ipa)
        let entry = try XCTUnwrap(workspace?.entries.first)
        let sound = root.appendingPathComponent("replacement.wav")
        try audio(sound, frames: 4000)
        try workspace?.replace(entry, with: sound)
        let converted = try XCTUnwrap(workspace?.replacement(entry))
        let recipe = try SigningSoundStore.save(converted, targetPath: entry.id, root: blobRoot)
        let encoded = try JSONEncoder().encode(recipe)
        workspace = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: converted.path))
        let decoded = try JSONDecoder().decode(SigningSoundReplacement.self, from: encoded)
        XCTAssertEqual(recipe, decoded)
        let durable = try SigningSoundStore.resource(decoded, root: blobRoot)
        XCTAssertEqual(try SigningSoundWorkspace.metadata(durable).frames, 8000)
        XCTAssertThrowsError(try SigningSoundStore.validate([recipe, recipe], root: blobRoot))
        try Data("tampered".utf8).write(to: durable)
        XCTAssertThrowsError(try SigningSoundStore.resource(recipe, root: blobRoot))
    }

    func testDurableResourceRejectsTraversalAndMissingBlob() throws {
        let root = try directory()
        let bad = SigningSoundReplacement(targetPath: "tone.wav", sha256: "../outside", fileExtension: "wav")
        XCTAssertThrowsError(try SigningSoundStore.resource(bad, root: root))
        let missing = SigningSoundReplacement(targetPath: "tone.wav", sha256: String(repeating: "a", count: 64), fileExtension: "wav")
        XCTAssertThrowsError(try SigningSoundStore.validate([missing], root: root))
    }

    func testRecipeApplyRejectsMissingTargetAndLeavesOriginalIPA() throws {
        let (root, ipa) = try fixture()
        let originalBytes = try Data(contentsOf: ipa)
        let sound = root.appendingPathComponent("replacement.wav")
        try audio(sound, frames: 4000)
        let choice = try SigningSoundStore.save(sound, targetPath: "tone.wav")
        let workspace = try SigningSoundWorkspace.open(ipa)
        try SigningSoundStore.apply([choice], to: workspace.app)
        XCTAssertEqual(try SigningSoundWorkspace.metadata(workspace.app.appendingPathComponent("tone.wav")).frames, 8000)
        let missing = SigningSoundReplacement(targetPath: "missing.wav", sha256: choice.sha256, fileExtension: choice.fileExtension)
        XCTAssertThrowsError(try SigningSoundStore.apply([missing], to: workspace.app))
        let unsafe = SigningSoundReplacement(targetPath: "../tone.wav", sha256: choice.sha256, fileExtension: choice.fileExtension)
        XCTAssertThrowsError(try SigningSoundStore.apply([unsafe], to: workspace.app))
        XCTAssertEqual(try Data(contentsOf: ipa), originalBytes)
    }

    func testEveryStringHasAllFiveLanguages() {
        for key in SigningSoundText.Key.allCases {
            XCTAssertEqual(SigningSoundText.values[key]?.count, 5)
            for language in [AppLanguage.english, .arabic, .german, .kurmanji, .sorani] {
                XCTAssertFalse(SigningSoundText.text(key, language: language).isEmpty)
            }
        }
    }
}
