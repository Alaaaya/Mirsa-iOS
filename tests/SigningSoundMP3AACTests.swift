import XCTest
import AVFoundation
@testable import Mirsa

final class SigningSoundMP3AACTests: XCTestCase {
    func testRealMP3AtAllSupportedRatesAndChannels() throws {
        for rate in [8000.0, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000] {
            for channels: UInt32 in [1, 2] {
                try verify(rate: rate, channels: channels, frames: Int(rate / 3))
            }
        }
    }

    func testShortAndUnalignedTail() throws {
        for channels: UInt32 in [1, 2] {
            for count in [1, 37, 1153, 5003] {
                try verify(rate: 48000, channels: channels, frames: count)
            }
        }
    }

    func testAbortRemovesPartialOutput() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp3")
        let writer = try SigningSoundMP3(url: url, rate: 48000, channels: 1)
        writer.abort()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testRejectsUnsupportedFormat() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp3")
        XCTAssertThrowsError(try SigningSoundMP3(url: url, rate: 96000, channels: 1))
        XCTAssertThrowsError(try SigningSoundMP3(url: url, rate: 48000, channels: 6))
    }

    private func verify(rate: Double, channels: UInt32, frames: Int) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp3")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try SigningSoundMP3(url: url, rate: rate, channels: channels)
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32,
            sampleRate: rate, channels: channels, interleaved: false))
        var offset = 0
        while offset < frames {
            let count = min(997, frames - offset)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(count)))
            buffer.frameLength = UInt32(count)
            for channel in 0..<Int(channels) {
                for index in 0..<count {
                    // Nonzero starting phase also exercises audible sub-frame inputs.
                    buffer.floatChannelData![channel][index] =
                        Float(0.6 * cos(2 * Double.pi * 440 * Double(offset + index) / rate))
                }
            }
            try writer.write(from: buffer)
            offset += count
        }
        try writer.finish()
        try writer.finish()
        writer.abort()
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let bytes = try Data(contentsOf: url)
        XCTAssertGreaterThan(bytes.count, 100)
        XCTAssertEqual(bytes[0], 0xff)
        XCTAssertEqual(bytes[1] & 0xe0, 0xe0)
        let audio = try AVAudioFile(forReading: url)
        XCTAssertEqual(audio.fileFormat.sampleRate, rate)
        XCTAssertEqual(audio.fileFormat.channelCount, channels)
        XCTAssertLessThanOrEqual(abs(Double(audio.length) - Double(frames)), 4096,
            "rate \(rate), channels \(channels), frames \(frames)")
        let player = try AVAudioPlayer(contentsOf: url)
        XCTAssertGreaterThan(player.duration, 0)
        XCTAssertLessThanOrEqual(abs(player.duration * rate - Double(frames)), 4096)
        let decoded = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: audio.processingFormat,
            frameCapacity: AVAudioFrameCount(max(8192, audio.length))))
        try audio.read(into: decoded)
        XCTAssertGreaterThan(decoded.frameLength, 0)
        if frames > 4096 {
            let pcm = try XCTUnwrap(decoded.floatChannelData)
            var sum = 0.0
            for index in 0..<Int(decoded.frameLength) { sum += Double(pcm[0][index] * pcm[0][index]) }
            XCTAssertGreaterThan(sqrt(sum / Double(decoded.frameLength)), 0.05)
        }
    }
}
