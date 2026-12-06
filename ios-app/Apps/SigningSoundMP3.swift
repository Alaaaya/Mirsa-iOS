import Foundation
import AVFoundation
import SigningMP3Codec

/// Streaming encoder. Input must be Float32 PCM at the declared rate/channels.
/// Each instance belongs to one serial caller. No whole-file PCM allocation.
final class SigningSoundMP3 {
    static func supports(rate: Double, channels: UInt32) -> Bool {
        [8000.0, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000].contains(rate)
            && (channels == 1 || channels == 2)
    }

    enum Failure: Error { case invalidFormat, encoder(Int32), closed, emptyInput }
    private var encoder: OpaquePointer?
    private var file: FileHandle?
    private let url: URL
    private let rate: Double
    private let channels: UInt32
    private var frames: UInt64 = 0
    private var completed = false
    private var output = [UInt8](repeating: 0, count: 24576)

    init(url: URL, rate: Double, channels: UInt32) throws {
        self.url = url
        self.rate = rate
        self.channels = channels
        guard Self.supports(rate: rate, channels: channels) else { throw Failure.invalidFormat }
        guard let state = lame_init() else { throw Failure.encoder(-100) }
        encoder = state
        do {
            guard lame_set_in_samplerate(state, Int32(rate)) == 0,
                  lame_set_out_samplerate(state, Int32(rate)) == 0,
                  lame_set_num_channels(state, Int32(channels)) == 0,
                  lame_set_mode(state, channels == 1 ? MONO : JOINT_STEREO) == 0,
                  lame_set_quality(state, 2) == 0,
                  lame_set_brate(state, rate < 16000 ? 32 : (rate < 32000 ? 64 : 128)) == 0,
                  lame_set_bWriteVbrTag(state, 1) == 0 else { throw Failure.invalidFormat }
            // No ID3 prefix: the reserved first MP3 frame is at byte zero.
            lame_set_write_id3tag_automatic(state, 0)
            let result = lame_init_params(state)
            guard result == 0 else { throw Failure.encoder(result) }
            // Never truncate an existing file.
            try Data().write(to: url, options: .withoutOverwriting)
            do { file = try FileHandle(forWritingTo: url) }
            catch { try? FileManager.default.removeItem(at: url); throw error }
        } catch {
            lame_close(state)
            encoder = nil
            throw error
        }
    }

    func write(from buffer: AVAudioPCMBuffer) throws {
        guard let state = encoder, let file else { throw Failure.closed }
        guard buffer.format.commonFormat == .pcmFormatFloat32,
              buffer.format.sampleRate == rate, buffer.format.channelCount == channels,
              let pcm = buffer.floatChannelData else { throw Failure.invalidFormat }
        var offset = 0
        let count = Int(buffer.frameLength)
        while offset < count {
            let n = min(8192, count - offset)
            let result: Int32 = output.withUnsafeMutableBufferPointer { out in
                if buffer.format.isInterleaved {
                    return lame_encode_buffer_interleaved_ieee_float(state,
                        pcm[0].advanced(by: offset * Int(channels)), Int32(n),
                        out.baseAddress, Int32(out.count))
                }
                return lame_encode_buffer_ieee_float(state, pcm[0].advanced(by: offset),
                    pcm[channels == 1 ? 0 : 1].advanced(by: offset), Int32(n),
                    out.baseAddress, Int32(out.count))
            }
            guard result >= 0 else { throw Failure.encoder(result) }
            if result > 0 { try file.write(contentsOf: Data(output.prefix(Int(result)))) }
            frames += UInt64(n)
            offset += n
        }
    }

    func finish() throws {
        if completed { return }
        guard let state = encoder, let file else { throw Failure.closed }
        guard frames > 0 else { throw Failure.emptyInput }
        do {
            let result = output.withUnsafeMutableBufferPointer {
                lame_encode_flush(state, $0.baseAddress, Int32($0.count))
            }
            guard result >= 0 else { throw Failure.encoder(result) }
            try file.write(contentsOf: Data(output.prefix(Int(result))))
            // Rewrite Info/LAME frame with encoder delay and end padding for gapless decode.
            let tagCount = output.withUnsafeMutableBufferPointer {
                lame_get_lametag_frame(state, $0.baseAddress, $0.count)
            }
            guard tagCount > 0, tagCount <= output.count else { throw Failure.encoder(-101) }
            try file.seek(toOffset: 0)
            try file.write(contentsOf: Data(output.prefix(tagCount)))
            try file.synchronize()
            try file.close()
            self.file = nil
            lame_close(state)
            encoder = nil
            completed = true
        } catch {
            abort()
            throw error
        }
    }

    func abort() {
        try? file?.close()
        file = nil
        if let state = encoder { lame_close(state) }
        encoder = nil
        if !completed { try? FileManager.default.removeItem(at: url) }
    }

    deinit { if !completed { abort() } }
}
