import Foundation

// MARK: - Outbound relay transport (no listening port)

enum MirsaAIConnectionState: Equatable, Sendable {
    case disabled
    case idle
    case connecting
    case connected
    case reconnecting
    case failed(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var title: String {
        switch self {
        case .disabled:
            return tr5("Disabled", "موقّف", de: "Deaktiviert", ckb: "ناچالاک", kmr: "Neçalak")
        case .idle:
            return tr5("Ready", "جاهز", de: "Bereit", ckb: "ئامادە", kmr: "Amade")
        case .connecting:
            return tr5("Connecting…", "عم يتصل…", de: "Verbinde…", ckb: "پەیوەندی دەکات…", kmr: "Tê girêdan…")
        case .connected:
            return tr5("Connected", "متصل", de: "Verbunden", ckb: "پەیوەستە", kmr: "Girêdayî ye")
        case .reconnecting:
            return tr5("Reconnecting…", "عم يعيد الاتصال…", de: "Verbinde neu…", ckb: "دووبارە پەیوەندیدەکات…", kmr: "Ji nû ve tê girêdan…")
        case .failed:
            return tr5("Connection failed", "فشل الاتصال", de: "Verbindung fehlgeschlagen", ckb: "پەیوەندی شکست خوارد", kmr: "Girêdan têk çû")
        }
    }
}

@MainActor
protocol MirsaAITransport: AnyObject {
    var onOpen: (() -> Void)? { get set }
    var onClose: ((String?) -> Void)? { get set }
    var onMessage: ((Data) -> Void)? { get set }
    var isConnected: Bool { get }
    func connect(to url: URL)
    func send(_ data: Data)
    func disconnect()
}

/// URLsSession WebSocket client. Mirsa only dials out; nothing listens.
/// TLS is enforced by URLSession for wss/https with the system trust evaluation
/// left intact (no custom trust override). Plain ws/http is refused here too,
/// except loopback (used only by local tests).
@MainActor
final class MirsaAIWebSocketTransport: NSObject, MirsaAITransport {
    var onOpen: (() -> Void)?
    var onClose: ((String?) -> Void)?
    var onMessage: ((Data) -> Void)?

    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private(set) var isConnected = false

    func connect(to url: URL) {
        disconnect()
        let scheme = url.scheme?.lowercased() ?? ""
        let tls = scheme == "wss" || scheme == "https"
        guard tls || MirsaAIRelayURL.isLoopback(url.host ?? "") else {
            onClose?("TLS is required for the relay connection.")
            return
        }
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 15
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config)
        self.session = session
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = MirsaAIProtocol.maxFrameBytes
        self.task = task
        task.resume()
        // A ping completes only after the TLS WebSocket handshake is open.
        task.sendPing { [weak self] error in
            Task { @MainActor in
                guard let self, self.task === task else { return }
                if let error {
                    self.fail(error.localizedDescription)
                } else {
                    self.isConnected = true
                    self.onOpen?()
                    self.receiveLoop(task)
                }
            }
        }
    }

    func send(_ data: Data) {
        guard let task, data.count <= MirsaAIProtocol.maxFrameBytes,
              let text = String(data: data, encoding: .utf8) else { return }
        task.send(.string(text)) { [weak self] error in
            guard let error else { return }
            Task { @MainActor in self?.fail(error.localizedDescription) }
        }
    }

    func disconnect() {
        receiveTask?.cancel()
        receiveTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
        isConnected = false
    }

    private func receiveLoop(_ task: URLSessionWebSocketTask) {
        receiveTask?.cancel()
        receiveTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.task === task else { return }
                do {
                    let message = try await task.receive()
                    switch message {
                    case .string(let text):
                        if text.utf8.count <= MirsaAIProtocol.maxFrameBytes {
                            self.onMessage?(Data(text.utf8))
                        }
                    case .data(let data):
                        if data.count <= MirsaAIProtocol.maxFrameBytes {
                            self.onMessage?(data)
                        }
                    @unknown default:
                        break
                    }
                } catch {
                    if self.task === task { self.fail(error.localizedDescription) }
                    return
                }
            }
        }
    }

    private func fail(_ reason: String) {
        guard task != nil || isConnected else { return }
        disconnect()
        onClose?(reason)
    }
}
