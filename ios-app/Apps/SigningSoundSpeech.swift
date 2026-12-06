import Foundation
import AVFoundation

/// Only system-installed voices, never a remote service or a cloned voice.
@MainActor final class SigningSoundSpeech {
    private let synthesizer = AVSpeechSynthesizer()
    private var sink: Sink?
    private final class Sink: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<URL, Error>?
        private var file: AVAudioFile?
        private let url: URL
        private var seconds = 0.0
        init(url: URL, continuation: CheckedContinuation<URL, Error>) { self.url = url; self.continuation = continuation }
        func finish(_ error: Error? = nil) {
            lock.lock(); defer { lock.unlock() }
            complete(error)
        }
        private func complete(_ error: Error?) {
            guard let continuation else { return }
            self.continuation = nil; file = nil
            if let error { try? FileManager.default.removeItem(at: url); continuation.resume(throwing: error) }
            else { continuation.resume(returning: url) }
        }
        func receive(_ buffer: AVAudioBuffer) {
            lock.lock(); defer { lock.unlock() }
            guard continuation != nil else { return }
            do {
                guard let pcm = buffer as? AVAudioPCMBuffer else { throw SigningSoundWorkspace.fail(.voiceUnavailable) }
                if pcm.frameLength == 0 {
                    guard seconds > 0 else { throw SigningSoundWorkspace.fail(.voiceUnavailable) }
                    complete(nil); return
                }
                seconds += Double(pcm.frameLength) / pcm.format.sampleRate
                guard seconds <= SigningSoundWorkspace.maximumSeconds else { throw SigningSoundWorkspace.fail(.limits) }
                if file == nil { file = try AVAudioFile(forWriting: url, settings: pcm.format.settings, commonFormat: pcm.format.commonFormat, interleaved: pcm.format.isInterleaved) }
                try file?.write(from: pcm)
            } catch { complete(error) }
        }
    }
    func cancel() {
        synthesizer.stopSpeaking(at: .immediate)
        sink?.finish(CancellationError()); sink = nil
    }
    func generate(_ text: String, inside root: URL) async throws -> URL {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= 500 else { throw SigningSoundWorkspace.fail(.textLimit) }
        let prefix: String
        switch AppLanguageStore.snapshot {
        case .arabic: prefix = "ar"
        case .english: prefix = "en"
        case .german: prefix = "de"
        case .kurmanji: prefix = "ku"
        case .sorani: prefix = "ckb"
        }
        guard let voice = AVSpeechSynthesisVoice.speechVoices().first(where: { $0.language == prefix || $0.language.hasPrefix(prefix + "-") }) else { throw SigningSoundWorkspace.fail(.voiceUnavailable) }
        let url = root.appendingPathComponent("speech-\(UUID().uuidString).caf")
        return try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let sink = Sink(url: url, continuation: continuation)
                self.sink = sink
                let utterance = AVSpeechUtterance(string: text)
                utterance.voice = voice
                synthesizer.write(utterance) { buffer in sink.receive(buffer) }
                // Bound unavailable/broken system voices that never finish their callback stream.
                DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self, weak sink] in
                    guard let self, let sink, self.sink === sink else { return }
                    sink.finish(SigningSoundWorkspace.fail(.voiceUnavailable))
                    self.synthesizer.stopSpeaking(at: .immediate)
                    self.sink = nil
                }
            }
        }, onCancel: { Task { @MainActor in self.cancel() } })
    }
}
