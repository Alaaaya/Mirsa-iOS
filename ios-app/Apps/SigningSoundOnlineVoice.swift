import Foundation
import CryptoKit

/// Uses the existing authenticated Mirsa endpoint. No provider key, external URL or fallback voice.
/// Backend activation is independent of installing a test build.
@MainActor enum SigningSoundOnlineVoice {
    enum Failure: LocalizedError {
        case invalidInput, unavailable, rateLimited, timedOut, invalidResult
        var errorDescription: String? {
            switch self {
            case .invalidInput: return SigningSoundText.text(.textLimit)
            case .invalidResult: return SigningSoundText.text(.invalid)
            default: return SigningSoundText.text(.onlineUnavailable)
            }
        }
    }
    // Cover the complete 600-second server job lifetime, including renewable
    // generation leases, plus a bounded response/download allowance. Individual
    // network requests remain short; the two-minute label describes normal waiting.
    static let pollingTimeout: TimeInterval = 660
    static let maximumBytes = 8 * 1024 * 1024
    static let formats: Set<String> = ["aac", "m4a", "caf", "wav", "aif", "aiff", "mp3"]

    /// Result is an owned, verified temporary m4a. Caller converts with the existing workspace,
    /// preserving the original container/rate/channels, then removes this temporary file.
    static func generate(text: String, targetDuration: Double = 60, format: String = "m4a",
                         requestID: UUID = UUID(), progress: @MainActor (Double) -> Void = { _ in }) async throws -> URL {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.unicodeScalars.count <= 500, targetDuration.isFinite,
              targetDuration > 0, targetDuration <= 60, formats.contains(format) else { throw Failure.invalidInput }
        let credentials: ForgeFixCredentials
        do { credentials = try await ForgeClient.fixToken() }
        catch { try Task.checkCancellation(); throw Failure.unavailable }
        let id = requestID.uuidString.lowercased()
        let deadline = Date().addingTimeInterval(pollingTimeout)
        var submitted = false
        do {
            try Task.checkCancellation()
            submitted = true
            var state = try await json(["action": "sound-voice-create", "id": id,
                "text": text, "targetDurationMS": Int(targetDuration * 1000), "format": format], credentials)
            while true {
                try Task.checkCancellation()
                guard Date() < deadline else { throw Failure.timedOut }
                guard state["id"] as? String == id, let status = state["status"] as? String else { throw Failure.invalidResult }
                switch status {
                case "ready":
                    guard let hash = state["sha256"] as? String,
                          hash.count == 64, hash.allSatisfy({ "0123456789abcdef".contains($0) }),
                          let size = state["size"] as? Int, size > 0, size <= maximumBytes,
                          let duration = state["durationMS"] as? Int, duration > 0,
                          duration <= 60_000, duration <= Int(targetDuration * 1000),
                          state["mime"] as? String == "audio/mp4" else { throw Failure.invalidResult }
                    let data = try await request(["action": "sound-voice-download", "id": id], credentials, maximum: maximumBytes)
                    guard data.count == size,
                          SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == hash else { throw Failure.invalidResult }
                    try Task.checkCancellation()
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent("mirsa-sound-" + UUID().uuidString + ".m4a")
                    try data.write(to: url, options: [.atomic, .completeFileProtection])
                    progress(1)
                    return url
                case "queued": progress(0.1)
                case "generating": progress(0.5)
                case "failed", "cancelled", "expired": throw Failure.unavailable
                default: throw Failure.invalidResult
                }
                try await Task.sleep(nanoseconds: 2_000_000_000)
                state = try await json(["action": "sound-voice-status", "id": id], credentials)
            }
        } catch {
            if submitted {
                // Cancellation cannot prolong the UI operation; the server also enforces job expiry.
                Task { _ = try? await request(["action": "sound-voice-cancel", "id": id], credentials, maximum: 16_384, timeout: 5) }
            }
            throw error
        }
    }
    private static func json(_ body: [String: Any], _ credentials: ForgeFixCredentials) async throws -> [String: Any] {
        let data = try await request(body, credentials, maximum: 16_384)
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.invalidResult }
        return value
    }
    private static func request(_ body: [String: Any], _ credentials: ForgeFixCredentials,
                                maximum: Int, timeout: TimeInterval = 20) async throws -> Data {
        guard let action = body["action"] as? String,
              var components = URLComponents(url: ForgeClient.endpoint, resolvingAgainstBaseURL: false) else { throw Failure.invalidInput }
        components.queryItems = [URLQueryItem(name: "action", value: action)]
        guard let endpoint = components.url else { throw Failure.invalidInput }
        var request = URLRequest(url: endpoint, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("Bearer " + credentials.accessToken, forHTTPHeaderField: "Authorization")
        request.setValue(credentials.deviceID, forHTTPHeaderField: "x-mirsa-device")
        request.setValue(credentials.deviceToken, forHTTPHeaderField: "x-mirsa-device-token")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil; configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: configuration, delegate: OTANoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, response.url == endpoint else { throw Failure.unavailable }
        if http.statusCode == 429 { throw Failure.rateLimited }
        guard [200, 202].contains(http.statusCode) else { throw Failure.unavailable }
        guard response.expectedContentLength <= Int64(maximum) else { throw Failure.invalidResult }
        if body["action"] as? String == "sound-voice-download", http.mimeType != "audio/mp4" { throw Failure.invalidResult }
        var data = Data()
        for try await byte in stream {
            try Task.checkCancellation()
            guard data.count < maximum else { throw Failure.invalidResult }
            data.append(byte)
        }
        return data
    }
}
