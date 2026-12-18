import XCTest
import AVFoundation
import AudioToolbox
import CoreVideo
@testable import Mirsa

final class SigningSoundWorkspaceTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    private func audio(_ url: URL, frames: AVAudioFrameCount = 8000, rate: Double = 8000, channels: AVAudioChannelCount = 1) throws {
        let format: AVAudioFormat
        if channels == 6 {
            // The channel-count-only initializer supports mono/stereo, not surround.
            let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_MPEG_5_1_A))
            format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, interleaved: false, channelLayout: layout))
        } else {
            format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false))
        }
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for channel in 0..<Int(channels) {
            let samples = try XCTUnwrap(buffer.floatChannelData?[channel])
            for n in 0..<Int(frames) { samples[n] = Float(sin(Double(n) * 0.1) * 0.2) }
        }
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false], commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
    }
    /// Write exact PCM headers independently of the platform encoder's rate selection.
    /// This fixture tests the input rate policy, not the platform encoder's chosen rate.
    private func exactRateWAV(_ url: URL, rate: UInt32, frames: UInt32 = 800) throws {
        var bytes = Data()
        func text(_ value: String) { bytes.append(contentsOf: value.utf8) }
        func little<T: FixedWidthInteger>(_ value: T) {
            var encoded = value.littleEndian
            withUnsafeBytes(of: &encoded) { bytes.append(contentsOf: $0) }
        }
        let length = frames * 2
        text("RIFF"); little(UInt32(36) + length); text("WAVEfmt ")
        little(UInt32(16)); little(UInt16(1)); little(UInt16(1))
        little(rate); little(rate * 2); little(UInt16(2)); little(UInt16(16))
        text("data"); little(length)
        bytes.append(Data(repeating: 0, count: Int(length)))
        try bytes.write(to: url)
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
    private func drain(_ scanner: SigningSoundWorkspace.Scanner, limit: Int = 100, visitBudget: Int = 5000) throws -> (entries: [SigningSoundWorkspace.Entry], calls: Int) {
        var all: [SigningSoundWorkspace.Entry] = []
        var calls = 0
        while !scanner.finished { all += try scanner.next(limit: limit, visitBudget: visitBudget); calls += 1 }
        return (all, calls)
    }

    /// Benign locally generated CAF only. No archive, signing or replacement pipeline.
    func testShareOriginalCAFURLPreservesFilenameAndBytes() throws {
        let app = try directory()
        let sounds = app.appendingPathComponent("Sounds", isDirectory: true)
        try FileManager.default.createDirectory(at: sounds, withIntermediateDirectories: true)
        let source = sounds.appendingPathComponent("Local tone أصلي.caf")
        try audio(source, frames: 800)
        let before = try Data(contentsOf: source)
        let entry = try SigningSoundWorkspace.makeEntry("Sounds/Local tone أصلي.caf", inside: app)
        // The row passes exactly this URL to the native ShareLink.
        XCTAssertEqual(entry.original, source)
        XCTAssertEqual(entry.original.lastPathComponent, "Local tone أصلي.caf")
        XCTAssertEqual(try Data(contentsOf: entry.original), before)
        let filesDestination = try directory().appendingPathComponent(entry.original.lastPathComponent)
        try FileManager.default.copyItem(at: entry.original, to: filesDestination)
        XCTAssertEqual(filesDestination.lastPathComponent, source.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: filesDestination), before)
        XCTAssertEqual(try Data(contentsOf: source), before)
    }

    func testListingUsesCanonicalComponentsNotAliasPrefixLength() throws {
        let root = try directory()
        let app = root.appendingPathComponent("Alias.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try audio(app.appendingPathComponent("tone.wav"), frames: 800)
        for spelling in [app, app.resolvingSymlinksInPath()] {
            let result = try drain(try SigningSoundWorkspace.Scanner(app: spelling, executable: nil))
            XCTAssertEqual(result.entries.map(\.id), ["tone.wav"])
            XCTAssertEqual(result.entries.first?.original.resolvingSymlinksInPath(), app.appendingPathComponent("tone.wav").resolvingSymlinksInPath())
        }
        let link = root.appendingPathComponent("Link.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: app)
        XCTAssertThrowsError(try SigningSoundWorkspace.Scanner(app: link, executable: nil))
    }

    func testListingPagesPast250SoundsWithoutAnyCap() throws {
        let root = try directory()
        let app = root.appendingPathComponent("Big.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let template = app.appendingPathComponent("s0.wav")
        try audio(template, frames: 800)
        for n in 1..<300 { try FileManager.default.copyItem(at: template, to: app.appendingPathComponent("s\(n).wav")) }
        let result = try drain(try SigningSoundWorkspace.Scanner(app: app, executable: nil), limit: 100)
        XCTAssertEqual(result.entries.count, 300)
        XCTAssertGreaterThanOrEqual(result.calls, 3)
        XCTAssertEqual(Set(result.entries.map(\.id)).count, 300)
    }

    func testListingFindsAudioAfterMoreThan50000Resources() throws {
        let root = try directory()
        let app = root.appendingPathComponent("Huge.app")
        let junk = app.appendingPathComponent("a-junk")
        let late = app.appendingPathComponent("z-late")
        for dir in [junk, late] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        for n in 0..<50_100 { FileManager.default.createFile(atPath: junk.appendingPathComponent("r\(n).bin").path, contents: Data([1])) }
        try audio(late.appendingPathComponent("late.wav"), frames: 800)
        let result = try drain(try SigningSoundWorkspace.Scanner(app: app, executable: nil), limit: 100, visitBudget: 5000)
        XCTAssertEqual(result.entries.map(\.id), ["z-late/late.wav"])
        XCTAssertGreaterThan(result.calls, 10, "enumeration must continue across bounded calls")
    }

    func testListingKeepsOverLimitFilesNonEditableAndCountsUnreadable() throws {
        let root = try directory()
        let app = root.appendingPathComponent("Mixed.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try audio(app.appendingPathComponent("a.wav"), frames: 800)
        try audio(app.appendingPathComponent("long.wav"), frames: 8000 * 301)
        try audio(app.appendingPathComponent("z.wav"), frames: 800)
        try Data(repeating: 0, count: 1000).write(to: app.appendingPathComponent("broken.wav"))
        let scanner = try SigningSoundWorkspace.Scanner(app: app, executable: nil)
        let entries = try drain(scanner).entries
        XCTAssertEqual(entries.map(\.id), ["a.wav", "long.wav", "z.wav"])
        XCTAssertEqual(entries.first(where: { $0.id == "long.wav" })?.editable, false)
        XCTAssertEqual(entries.first(where: { $0.id == "a.wav" })?.editable, true)
        XCTAssertEqual(scanner.skipped, 1)
    }

    func testMissingRootThrowsButCancellationIsDistinct() async throws {
        XCTAssertThrowsError(try SigningSoundWorkspace.Scanner(app: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"), executable: nil))
        let root = try directory()
        let app = root.appendingPathComponent("C.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try audio(app.appendingPathComponent("a.wav"), frames: 800)
        let task = Task { () -> Int in
            withUnsafeCurrentTask { $0?.cancel() }
            return try SigningSoundWorkspace.Scanner(app: app, executable: nil).next(limit: 10, visitBudget: 100).count
        }
        do { _ = try await task.value; XCTFail("expected cancellation") } catch is CancellationError {}
    }

    func testFiveMinuteDurationBoundaryForMetadataAndListing() throws {
        let root = try directory()
        // Benign PCM fixtures, including the former limit and one frame around five minutes.
        let cases: [(frames: AVAudioFrameCount, accepted: Bool)] = [
            (8000 * 60, true), (8000 * 61, true),
            (8000 * 300 - 1, true), (8000 * 300, true),
            (8000 * 300 + 1, false)
        ]
        for item in cases {
            let name = "duration-\(item.frames).wav"
            let url = root.appendingPathComponent(name)
            try audio(url, frames: item.frames)
            let entry = try SigningSoundWorkspace.makeEntry(name, inside: root)
            XCTAssertEqual(entry.editable, item.accepted, name)
            if item.accepted {
                let meta = try SigningSoundWorkspace.metadata(url)
                XCTAssertEqual(meta.frames, AVAudioFramePosition(item.frames), name)
                XCTAssertEqual(meta.seconds, Double(item.frames) / 8000, accuracy: 0.000001)
            } else {
                var decodeCalls = 0
                XCTAssertThrowsError(try SigningSoundWorkspace.metadata(url, beforeDecode: { _, _ in
                    decodeCalls += 1
                }))
                XCTAssertEqual(decodeCalls, 0, "Over-duration input must fail before full decode")
            }
        }
    }

    func testFiveMinuteLimitKeepsOtherResourceCaps() throws {
        XCTAssertEqual(SigningSoundWorkspace.maximumSeconds, 300)
        XCTAssertEqual(SigningSoundWorkspace.maximumBytes, 32 * 1024 * 1024)
        XCTAssertEqual(SigningSoundWorkspace.maximumReplacementCount, 250)
        XCTAssertEqual(SigningSoundWorkspace.maximumReplacementBytes, 128 * 1024 * 1024)
        let root = try directory()
        for (name, rate, channels) in [
            ("low.wav", 7999.0, AVAudioChannelCount(1)),
            ("high.wav", 96001.0, AVAudioChannelCount(1)),
            ("surround.wav", 8000.0, AVAudioChannelCount(6))
        ] {
            let url = root.appendingPathComponent(name)
            if channels == 1 {
                try exactRateWAV(url, rate: UInt32(rate))
                let observed = try SigningSoundWorkspace.listingMetadata(url).meta
                XCTAssertEqual(observed.asbd.mSampleRate, rate, "Fixture must carry the requested out-of-range rate")
            } else {
                try audio(url, frames: 800, rate: rate, channels: channels)
            }
            XCTAssertThrowsError(try SigningSoundWorkspace.metadata(url), name)
            XCTAssertFalse(try SigningSoundWorkspace.makeEntry(name, inside: root).editable, name)
        }
        for rate: UInt32 in [8000, 96000] {
            let url = root.appendingPathComponent("boundary-\(rate).wav")
            try exactRateWAV(url, rate: rate)
            let observed = try SigningSoundWorkspace.metadata(url)
            XCTAssertEqual(observed.asbd.mSampleRate, Double(rate))
            XCTAssertTrue(try SigningSoundWorkspace.makeEntry(url.lastPathComponent, inside: root).editable)
        }
        let oversized = root.appendingPathComponent("oversized.wav")
        try audio(oversized, frames: 800)
        let handle = try FileHandle(forWritingTo: oversized)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(SigningSoundWorkspace.maximumBytes) + 1)
        XCTAssertThrowsError(try SigningSoundWorkspace.metadata(oversized))
    }

    func testFiveMinuteLimitCopyInEveryLanguage() {
        for language in [AppLanguage.english, .arabic, .german, .kurmanji, .sorani] {
            let copy = SigningSoundText.text(.limits, language: language)
            XCTAssertTrue(copy.contains("300"), copy)
            XCTAssertFalse(copy.contains("60 "), copy)
            for unchanged in ["32 MB", "96", "250", "128 MB"] {
                XCTAssertTrue(copy.contains(unchanged), copy)
            }
        }
    }

    func testReplacementCountLimitRejects251stSound() throws {
        let root = try directory()
        let stage = root.appendingPathComponent("archive")
        let app = stage.appendingPathComponent("Payload/Many.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": "com.mirsa.many", "CFBundleExecutable": "Many", "CFBundleVersion": "1"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: app.appendingPathComponent("Info.plist"))
        try Data([0xcf, 0xfa, 0xed, 0xfe]).write(to: app.appendingPathComponent("Many"))
        let template = app.appendingPathComponent("s0.wav")
        try audio(template, frames: 800)
        for n in 1...250 { try FileManager.default.copyItem(at: template, to: app.appendingPathComponent("s\(n).wav")) }
        let ipa = root.appendingPathComponent("many.ipa")
        try IPAEditorService.run("pack", input: stage, output: ipa)
        let workspace = try SigningSoundWorkspace.open(ipa)
        while workspace.hasMore { try workspace.loadMore() }
        XCTAssertEqual(workspace.entries.count, 251)
        let source = root.appendingPathComponent("new.wav")
        try audio(source, frames: 800)
        let ordered = workspace.entries
        for entry in ordered.prefix(250) { try workspace.replace(entry, with: source) }
        XCTAssertThrowsError(try workspace.replace(ordered[250], with: source))
        XCTAssertNoThrow(try workspace.replace(ordered[0], with: source), "re-replacing an already selected sound is not a new one")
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
    func testConverterEndsCleanlyAtSourceFrameBoundaries() throws {
        let (root, ipa) = try fixture()
        let workspace = try SigningSoundWorkspace.open(ipa)
        let entry = try XCTUnwrap(workspace.entries.first)
        for frames: AVAudioFrameCount in [1, 4096, 4097, 8000] {
            let input = root.appendingPathComponent("boundary-\(frames).wav")
            try audio(input, frames: frames)
            try workspace.replace(entry, with: input)
            let output = try XCTUnwrap(workspace.replacement(entry))
            XCTAssertEqual(try SigningSoundWorkspace.metadata(output).frames, 8000)
        }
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

    /// Real Apple encoders/decoders only. No fake AAC bytes or extension-only assertions.
    func testAACContainersRatesChannelsAndShortSamples() throws {
        let root = try directory()
        for suffix in ["aac", "m4a", "caf", "mp4"] {
            for rate in [22050.0, 48000.0] {
                for channels: AVAudioChannelCount in [1, 2] {
                    for frames: AVAudioFrameCount in [127, 12000] {
                        let original = root.appendingPathComponent(UUID().uuidString).appendingPathExtension(suffix)
                        try aac(original, frames: frames, rate: rate, channels: channels)
                        let target = try SigningSoundWorkspace.metadata(original)
                        XCTAssertTrue(target.writable)
                        XCTAssertEqual(target.asbd.mFormatID, kAudioFormatMPEG4AAC)
                        let bytes = try Data(contentsOf: original)
                        for sourceFrames: AVAudioFrameCount in [73, 24000] {
                            let source = root.appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
                            try audio(source, frames: sourceFrames, rate: 16000, channels: 2)
                            let output = try SigningSoundWorkspace.converted(source, matching: original, inside: root)
                            let result = try SigningSoundWorkspace.metadata(output)
                            XCTAssertEqual(result.container, target.container)
                            XCTAssertEqual(result.asbd.mFormatID, kAudioFormatMPEG4AAC)
                            XCTAssertEqual(result.asbd.mSampleRate, rate)
                            XCTAssertEqual(result.asbd.mChannelsPerFrame, channels)
                            XCTAssertLessThanOrEqual(abs(result.frames - target.frames), 4096)
                            XCTAssertEqual(try Data(contentsOf: original), bytes)
                        }
                    }
                }
            }
        }
    }

    private func aac(_ url: URL, frames: AVAudioFrameCount, rate: Double,
                     channels: AVAudioChannelCount) throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                                                channels: channels, interleaved: false))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for ch in 0..<Int(channels) {
            for n in 0..<Int(frames) { buffer.floatChannelData![ch][n] = Float(sin(Double(n) * 0.09) * 0.25) }
        }
        let types: [String: AudioFileTypeID] = ["aac": kAudioFileAAC_ADTSType,
            "m4a": kAudioFileM4AType, "caf": kAudioFileCAFType, "mp4": kAudioFileMPEG4Type]
        var description = AudioStreamBasicDescription()
        description.mSampleRate = rate
        description.mFormatID = kAudioFormatMPEG4AAC
        description.mChannelsPerFrame = channels
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        XCTAssertEqual(AudioFormatGetProperty(kAudioFormatProperty_FormatInfo, 0, nil, &size, &description), noErr)
        var handle: ExtAudioFileRef?
        XCTAssertEqual(ExtAudioFileCreateWithURL(url as CFURL, try XCTUnwrap(types[url.pathExtension]),
            &description, nil, 0, &handle), noErr)
        let file = try XCTUnwrap(handle)
        var closed = false
        defer { if !closed { ExtAudioFileDispose(file) } }
        var client = format.streamDescription.pointee
        XCTAssertEqual(ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &client), noErr)
        XCTAssertEqual(ExtAudioFileWrite(file, buffer.frameLength, buffer.audioBufferList), noErr)
        let status = ExtAudioFileDispose(file)
        closed = true
        XCTAssertEqual(status, noErr)
    }

    func testAACFailureAndCancellationLeaveOriginalAndNoPartialOutput() async throws {
        let root = try directory()
        let original = root.appendingPathComponent("tone.m4a")
        try aac(original, frames: 12000, rate: 48000, channels: 2)
        let bytes = try Data(contentsOf: original)
        let corrupt = root.appendingPathComponent("bad.aac")
        try Data("not an AAC stream".utf8).write(to: corrupt)
        let before = try Set(FileManager.default.contentsOfDirectory(atPath: root.path))
        XCTAssertThrowsError(try SigningSoundWorkspace.converted(corrupt, matching: original, inside: root))
        let source = root.appendingPathComponent("source.wav")
        try audio(source)
        let worker = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try SigningSoundWorkspace.converted(source, matching: original, inside: root)
        }
        do { _ = try await worker.value; XCTFail("Expected cancellation") }
        catch is CancellationError { }
        XCTAssertEqual(try Data(contentsOf: original), bytes)
        XCTAssertEqual(try Set(FileManager.default.contentsOfDirectory(atPath: root.path)), before.union(["source.wav"]))
    }

    private func samples(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                   frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: try XCTUnwrap(buffer.floatChannelData?[0]),
                                         count: Int(buffer.frameLength)))
    }

    func testAACDecodedPaddingTrimmingAndDurableReplay() throws {
        let root = try directory()
        let blobs = try directory()
        for suffix in ["aac", "m4a", "caf"] {
            let original = root.appendingPathComponent(UUID().uuidString).appendingPathExtension(suffix)
            try aac(original, frames: 48000, rate: 48000, channels: 1)
            let target = try SigningSoundWorkspace.metadata(original)
            let short = root.appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
            try audio(short, frames: 1600, rate: 16000)
            let padded = try SigningSoundWorkspace.converted(short, matching: original, inside: root)
            let decoded = try samples(padded)
            XCTAssertGreaterThan(decoded.map { abs($0) }.max() ?? 0, 0.05)
            // Ignore encoder edges. Most of the padded latter half must remain silent.
            let quiet = decoded.dropFirst(decoded.count / 2).dropLast(min(4096, decoded.count / 4))
            XCTAssertFalse(quiet.isEmpty)
            XCTAssertLessThan(quiet.map { abs($0) }.max() ?? 1, 0.01)
            let choice = try SigningSoundStore.save(padded, targetPath: "sound." + suffix, root: blobs)
            let durable = try SigningSoundStore.resource(choice, root: blobs)
            let replay = try SigningSoundWorkspace.converted(durable, matching: original, inside: root)
            XCTAssertLessThanOrEqual(abs(try SigningSoundWorkspace.metadata(replay).frames - target.frames), 4096)
            XCTAssertEqual(try SigningSoundWorkspace.metadata(replay).container, target.container)
            let long = root.appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
            try audio(long, frames: 32000, rate: 16000, channels: 2)
            let trimmed = try SigningSoundWorkspace.converted(long, matching: original, inside: root)
            let loud = try samples(trimmed)
            let middle = loud.dropFirst(loud.count / 3).prefix(loud.count / 3)
            XCTAssertGreaterThan(middle.map { abs($0) }.max() ?? 0, 0.05)
            XCTAssertLessThanOrEqual(abs(try SigningSoundWorkspace.metadata(trimmed).frames - target.frames), 4096)
        }
    }

    func testVideoBearingMP4IsNotEditableAudio() async throws {
        let root = try directory()
        let audioURL = root.appendingPathComponent("audio.mp4")
        try aac(audioURL, frames: 24000, rate: 48000, channels: 1)
        XCTAssertTrue(try SigningSoundWorkspace.metadata(audioURL).writable)
        let silentVideo = root.appendingPathComponent("video.mp4")
        let writer = try AVAssetWriter(outputURL: silentVideo, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 16, AVVideoHeightKey: 16])
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
                                         kCVPixelBufferWidthKey as String: 16, kCVPixelBufferHeightKey as String: 16])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        var pixel: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, 16, 16, kCVPixelFormatType_32ARGB,
                                          nil, &pixel), kCVReturnSuccess)
        let frame = try XCTUnwrap(pixel)
        // A bounded readiness wait, never a hanging fixture.
        for _ in 0..<100 {
            if input.isReadyForMoreMediaData { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(input.isReadyForMoreMediaData)
        XCTAssertTrue(adapter.append(frame, withPresentationTime: .zero))
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        let video = AVURLAsset(url: silentVideo)
        let sound = AVURLAsset(url: audioURL)
        let composition = AVMutableComposition()
        let v = try XCTUnwrap(composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
        let a = try XCTUnwrap(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
        try v.insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 30)),
                              of: XCTUnwrap(video.tracks(withMediaType: .video).first), at: .zero)
        try a.insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 30)),
                              of: XCTUnwrap(sound.tracks(withMediaType: .audio).first), at: .zero)
        let movieURL = root.appendingPathComponent("movie.mp4")
        let export = try XCTUnwrap(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        export.outputURL = movieURL
        export.outputFileType = .mp4
        await export.export()
        XCTAssertEqual(export.status, .completed)
        XCTAssertFalse(AVURLAsset(url: movieURL).tracks(withMediaType: .video).isEmpty)
        XCTAssertThrowsError(try SigningSoundWorkspace.metadata(movieURL))
    }

    func testNotificationCAFUsesPCM16AndSurvivesRecipePackWithExactPathAndHashes() throws {
        let root = try directory()
        let stage = root.appendingPathComponent("archive")
        let app = stage.appendingPathComponent("Payload/Fixture.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "Fixture"],
            format: .xml, options: 0).write(to: app.appendingPathComponent("Info.plist"))
        let target = app.appendingPathComponent("DM_call_ringtone.caf")
        try aac(target, frames: 192000, rate: 32000, channels: 2)
        let before = try Data(contentsOf: target)
        let original = try SigningSoundWorkspace.metadata(target)
        XCTAssertEqual(original.asbd.mFormatID, kAudioFormatMPEG4AAC)
        let policy = try SigningSoundWorkspace.replacementMetadata(matching: target)
        XCTAssertEqual(policy.container, kAudioFileCAFType)
        XCTAssertEqual(policy.asbd.mFormatID, kAudioFormatLinearPCM)
        XCTAssertEqual(policy.asbd.mBitsPerChannel, 16)
        XCTAssertEqual(policy.asbd.mSampleRate, 32000)
        XCTAssertEqual(policy.asbd.mChannelsPerFrame, 2)
        let input = root.appendingPathComponent("voice.wav")
        try audio(input, frames: 16000, rate: 16000)
        let replacement = try SigningSoundWorkspace.converted(input, matching: target, inside: root)
        try SigningSoundWorkspace.validatePlayback(replacement, matching: policy)
        XCTAssertGreaterThan(try samples(replacement).map { abs($0) }.max() ?? 0, 0.05)
        XCTAssertEqual(try Data(contentsOf: target), before)
        let choice = try SigningSoundStore.save(replacement, targetPath: "DM_call_ringtone.caf")
        try SigningSoundStore.apply([choice], to: app)
        XCTAssertEqual(try SigningSoundWorkspace.metadata(target).asbd.mFormatID, kAudioFormatLinearPCM)
        XCTAssertEqual(target.lastPathComponent, "DM_call_ringtone.caf")
        XCTAssertNotEqual(try Data(contentsOf: target), before)
        let hashes = try SigningSoundStore.appliedResources(in: app)
        XCTAssertEqual(Set(hashes.keys), ["DM_call_ringtone.caf"])
        let ipa = root.appendingPathComponent("edited.ipa")
        try IPAEditorService.run("pack", input: stage, output: ipa)
        let unpack = root.appendingPathComponent("unpacked")
        try IPAEditorService.run("extract", input: ipa, output: unpack)
        let packedApp = try IPAEditorService.app(in: unpack)
        XCTAssertEqual(try SigningSoundStore.appliedResources(in: packedApp), hashes)
        let packedSound = packedApp.appendingPathComponent("DM_call_ringtone.caf")
        XCTAssertEqual(try Data(contentsOf: packedSound), try Data(contentsOf: target))
        try SigningSoundWorkspace.validatePlayback(packedSound, matching: policy)
        try Data("tampered".utf8).write(to: packedSound)
        XCTAssertThrowsError(try SigningSoundStore.appliedResources(in: packedApp))
    }

    func testNotificationCAFRejectsThirtySecondAndLongerResources() throws {
        let root = try directory()
        for frames: AVAudioFrameCount in [240000, 248000] {
            let target = root.appendingPathComponent("notification-\(frames).caf")
            try audio(target, frames: frames, rate: 8000)
            XCTAssertThrowsError(try SigningSoundWorkspace.replacementMetadata(matching: target))
        }
        let short = root.appendingPathComponent("notification-short.caf")
        try audio(short, frames: 239999, rate: 8000)
        XCTAssertEqual(try SigningSoundWorkspace.replacementMetadata(matching: short).asbd.mFormatID,
                       kAudioFormatLinearPCM)
    }

    func testAppliedSoundManifestRejectsUnsafePathsAndModification() throws {
        let (root, ipa) = try fixture()
        let workspace = try SigningSoundWorkspace.open(ipa)
        XCTAssertTrue(try SigningSoundStore.appliedResources(in: workspace.app).isEmpty)
        try SigningSoundStore.recordApplied(paths: ["tone.wav"], in: workspace.app)
        XCTAssertEqual(try SigningSoundStore.appliedResources(in: workspace.app).count, 1)
        let manifest = workspace.app.appendingPathComponent(SigningSoundStore.appliedManifestName)
        try JSONEncoder().encode(["../outside.wav": String(repeating: "0", count: 64)]).write(to: manifest)
        XCTAssertThrowsError(try SigningSoundStore.appliedResources(in: workspace.app))
        try FileManager.default.removeItem(at: manifest)
        let outside = root.appendingPathComponent("outside.json")
        try Data("{}".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: manifest, withDestinationURL: outside)
        XCTAssertThrowsError(try SigningSoundStore.appliedResources(in: workspace.app))
    }

    func testSequentialWorkspaceEditsPreserveBothSoundHashesInPackedArchive() throws {
        let (root, ipa) = try fixture()
        let first = try SigningSoundWorkspace.open(ipa)
        let additional = first.app.appendingPathComponent("second.wav")
        try audio(additional)
        let input = root.appendingPathComponent("replacement.wav")
        try audio(input, frames: 4000)
        let tone = try XCTUnwrap(first.entries.first { $0.id == "tone.wav" })
        try first.replace(tone, with: input)
        let firstIPA = try first.signingInput()
        let second = try SigningSoundWorkspace.open(firstIPA)
        let firstHashes = try SigningSoundStore.appliedResources(in: second.app)
        XCTAssertEqual(Set(firstHashes.keys), ["tone.wav"])
        let next = try XCTUnwrap(second.entries.first { $0.id == "second.wav" })
        try second.replace(next, with: input)
        let secondIPA = try second.signingInput()
        let final = try SigningSoundWorkspace.open(secondIPA)
        let hashes = try SigningSoundStore.appliedResources(in: final.app)
        XCTAssertEqual(Set(hashes.keys), ["tone.wav", "second.wav"])
        XCTAssertEqual(hashes["tone.wav"], firstHashes["tone.wav"])
    }

    func testMP3ReplacementUsesRealMP3ThroughWorkspaceRecipeAndPacking() throws {
        for channels: UInt32 in [1, 2] {
            let root = try directory()
            let stage = root.appendingPathComponent("archive")
            let app = stage.appendingPathComponent("Payload/Fixture.app")
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "Fixture"],
                format: .xml, options: 0).write(to: app.appendingPathComponent("Info.plist"))
            let name = "OriginalSound.MP3"
            let original = app.appendingPathComponent(name)
            let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32,
                sampleRate: 48000, channels: channels, interleaved: false))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000))
            buffer.frameLength = 48000
            for channel in 0..<Int(channels) {
                for index in 0..<48000 { buffer.floatChannelData![channel][index] = Float(sin(Double(index) * 0.1) * 0.2) }
            }
            let writer = try SigningSoundMP3(url: original, rate: 48000, channels: channels)
            try writer.write(from: buffer)
            try writer.finish()
            let ipa = root.appendingPathComponent("original.ipa")
            try IPAEditorService.run("pack", input: stage, output: ipa)
            let originalBytes = try Data(contentsOf: ipa)
            let workspace = try SigningSoundWorkspace.open(ipa)
            let entry = try XCTUnwrap(workspace.entries.first { $0.id == name })
            XCTAssertTrue(entry.editable)
            let source = root.appendingPathComponent("voice.wav")
            try audio(source, frames: 2000, rate: 8000)
            try workspace.replace(entry, with: source)
            let selected = try XCTUnwrap(workspace.replacement(entry))
            let target = try SigningSoundWorkspace.metadata(entry.original)
            let output = try SigningSoundWorkspace.metadata(selected)
            XCTAssertEqual(output.container, kAudioFileMP3Type)
            XCTAssertEqual(output.asbd.mFormatID, kAudioFormatMPEGLayer3)
            XCTAssertEqual(output.asbd.mSampleRate, 48000)
            XCTAssertEqual(output.asbd.mChannelsPerFrame, channels)
            XCTAssertLessThanOrEqual(abs(output.frames - target.frames), target.frameTolerance)
            let decoded = try samples(selected)
            XCTAssertGreaterThan(decoded.map { abs($0) }.max() ?? 0, 0.05)
            XCTAssertLessThan(decoded.suffix(4000).map { abs($0) }.max() ?? 1, 0.005)
            let edited = try workspace.signingInput()
            let packed = try SigningSoundWorkspace.open(edited)
            XCTAssertEqual(Set(try SigningSoundStore.appliedResources(in: packed.app).keys), [name])
            try SigningSoundWorkspace.validatePlayback(packed.app.appendingPathComponent(name), matching: target)
            let recipe = try workspace.recipe()
            try SigningSoundStore.apply(recipe, to: app)
            XCTAssertEqual(Set(try SigningSoundStore.appliedResources(in: app).keys), [name])
            XCTAssertEqual(try SigningSoundWorkspace.metadata(original).asbd.mFormatID, kAudioFormatMPEGLayer3)
            XCTAssertEqual(try Data(contentsOf: ipa), originalBytes)
        }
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
