import Foundation
import AVFoundation
import NaturalLanguage

/// Only system-installed voices, never a remote service or a cloned voice.
@MainActor final class SigningSoundSpeech {
    private let synthesizer = AVSpeechSynthesizer()
    private var sink: Sink?
    private var generationID: UUID?
    private let previewSynthesizer = AVSpeechSynthesizer()

    static var uiLanguage: String {
        switch AppLanguageStore.snapshot {
        case .arabic: return "ar"
        case .english: return "en"
        case .german: return "de"
        case .kurmanji: return "kmr"
        case .sorani: return "ckb"
        }
    }
    static func textLanguage(_ text: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(500)))
        let hypotheses = Dictionary(uniqueKeysWithValues: recognizer.languageHypotheses(withMaximum: 5).map { ($0.key.rawValue, $0.value) })
        return SigningSoundVoicePolicy.textLanguage(text, fallback: uiLanguage, hypotheses: hypotheses)
    }
    static func availableVoices() -> [SigningSoundVoicePolicy.Voice] {
        AVSpeechSynthesisVoice.speechVoices().map { voice in
            let quality: Int
            if #available(iOS 16.0, macOS 13.0, *), voice.quality == .premium { quality = 2 }
            else { quality = voice.quality == .enhanced ? 1 : 0 }
            return SigningSoundVoicePolicy.Voice(id: voice.identifier, name: SigningSoundVoicePolicy.systemDisplayName(voice.name, identifier: voice.identifier, fallback: SigningSoundText.text(.systemVoice)), language: voice.language, quality: quality)
        }
    }
    static func validatedVoice(identifier: String, text: String) -> AVSpeechSynthesisVoice? {
        let language = textLanguage(text)
        guard availableVoices().contains(where: { $0.id == identifier && SigningSoundVoicePolicy.language($0.language) == language }),
              let voice = AVSpeechSynthesisVoice(identifier: identifier),
              SigningSoundVoicePolicy.language(voice.language) == language else { return nil }
        return voice
    }
    func stopPreview() { previewSynthesizer.stopSpeaking(at: .immediate) }
    func preview(_ text: String, identifier: String) throws {
        stopPreview()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.unicodeScalars.count <= 500 else { throw SigningSoundWorkspace.fail(.textLimit) }
        guard let voice = Self.validatedVoice(identifier: identifier, text: text) else { throw SigningSoundWorkspace.fail(.voiceUnavailable) }
        try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try AVAudioSession.sharedInstance().setActive(true)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        previewSynthesizer.speak(utterance)
    }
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
        generationID = nil
        stopPreview()
        synthesizer.stopSpeaking(at: .immediate)
        sink?.finish(CancellationError()); sink = nil
    }
    func generate(_ text: String, voiceIdentifier: String, inside root: URL) async throws -> URL {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.unicodeScalars.count <= 500 else { throw SigningSoundWorkspace.fail(.textLimit) }
        guard let voice = Self.validatedVoice(identifier: voiceIdentifier, text: text) else { throw SigningSoundWorkspace.fail(.voiceUnavailable) }
        cancel()
        let operationID = UUID()
        generationID = operationID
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
                    guard let self, let sink, self.sink === sink, self.generationID == operationID else { return }
                    sink.finish(SigningSoundWorkspace.fail(.voiceUnavailable))
                    self.synthesizer.stopSpeaking(at: .immediate)
                    self.sink = nil
                }
            }
        }, onCancel: { Task { @MainActor in
            guard self.generationID == operationID else { return }
            self.cancel()
        } })
    }
}
