import Foundation
import Network

/// The only LAN listener. HTTP browser and WebDAV requests share storage, token and lifecycle.
final class LocalFileServer43Transport {
    private let queue = DispatchQueue(label: "local.files.session")
    private let session: LocalFileServer43Session
    private var listener: NWListener?
    private var connections: [UUID: LocalFileServer43Connection] = [:]
    private var reserved = 0
    private var stopped = false
    private let root: URL
    private let securityScoped: Bool
    var ready: ((UInt16) -> Void)?
    var failed: (() -> Void)?
    var imported: ((URL, @escaping () -> Void) -> Void)?

    init(root: URL, token: String) throws {
        self.root = root
        securityScoped = root.startAccessingSecurityScopedResource()
        do { session = try LocalFileServer43Session(root: root, token: token) }
        catch {
            if securityScoped { root.stopAccessingSecurityScopedResource() }
            throw error
        }
    }
    deinit { if securityScoped { root.stopAccessingSecurityScopedResource() } }

    // Internal injection permits real loopback socket tests on macOS without Wi-Fi.
    // All app callers retain the Wi-Fi-only default.
    func start(host: String, requiredInterfaceType: NWInterface.InterfaceType? = .wifi) throws {
        let parameters = NWParameters.tcp
        if let requiredInterfaceType {
            parameters.requiredInterfaceType = requiredInterfaceType
        }
        if requiredInterfaceType == nil {
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        }
        let listener = try NWListener(using: parameters, on: .any)
        self.listener = listener
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, !self.stopped else { return }
            switch state {
            case .ready:
                guard let port = listener?.port?.rawValue else { self.stop(); return }
                self.session.authority = "\(host):\(port)"
                self.ready?(port)
            case .failed:
                self.stop(); self.failed?()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self, !self.stopped, self.connections.count < 2 else { connection.cancel(); return }
            let id = UUID()
            let client = LocalFileServer43Connection(connection, queue: self.queue, session: self.session)
            client.reserve = { [weak self] size in
                guard let self, self.reserved + size <= LocalFileServer43Request.maximumBody else { return false }
                self.reserved += size; return true
            }
            client.finished = { [weak self] size in
                guard let self else { return }
                self.reserved -= size; self.connections[id] = nil
            }
            client.imported = self.imported
            self.connections[id] = client
            client.start()
        }
        listener.start(queue: queue)
    }
    func stop() {
        session.invalidate()
        queue.async { [self] in
            guard !stopped else { return }
            stopped = true; session.invalidate()
            listener?.cancel(); listener = nil
            let clients = Array(connections.values)
            clients.forEach { $0.cancel() }
            connections.removeAll()
        }
    }
}

private final class LocalFileServer43Connection {
    let connection: NWConnection
    let queue: DispatchQueue
    let session: LocalFileServer43Session
    var reserve: ((Int) -> Bool)?
    var finished: ((Int) -> Void)?
    var imported: ((URL, @escaping () -> Void) -> Void)?
    private var header = Data()
    private var request: LocalFileServer43Request?
    private var bodyURL: URL?
    private var body: FileHandle?
    private var remaining = 0
    private var reservation = 0
    private var complete = false
    private var timeout: DispatchWorkItem?
    private var responseFile: FileHandle?

    init(_ connection: NWConnection, queue: DispatchQueue, session: LocalFileServer43Session) {
        self.connection = connection; self.queue = queue; self.session = session
    }
    func start() {
        connection.start(queue: queue)
        receive()
    }
    func cancel() {
        guard !complete else { return }
        complete = true; timeout?.cancel(); timeout = nil
        try? body?.close(); body = nil
        try? responseFile?.close(); responseFile = nil
        if let bodyURL { try? FileManager.default.removeItem(at: bodyURL) }
        bodyURL = nil; connection.cancel()
        finished?(reservation); finished = nil
    }
    private func armTimeout() {
        timeout?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.cancel() }
        timeout = item
        queue.asyncAfter(deadline: .now() + 60, execute: item)
    }
    private func receive() {
        armTimeout()
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, done, error in
            guard !complete, session.active else { cancel(); return }
            do {
                if let data, !data.isEmpty {
                    if request == nil {
                        header.append(data)
                        if let boundary = header.range(of: Data("\r\n\r\n".utf8)) {
                            let parsed = try LocalFileServer43Request.parse(Data(header[..<boundary.lowerBound]))
                            _ = try session.authorize(parsed)
                            guard reserve?(parsed.length) == true else { throw LocalFileServer43Failure(507) }
                            reservation = parsed.length; request = parsed; remaining = parsed.length
                            let url = FileManager.default.temporaryDirectory.appendingPathComponent("local-transfer-" + UUID().uuidString + ".ipa")
                            guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                                throw LocalFileServer43Failure(507)
                            }
                            bodyURL = url; body = try FileHandle(forWritingTo: url)
                            let first = Data(header[boundary.upperBound...]); header.removeAll()
                            try consume(first)
                        } else if header.count > 16_384 { throw LocalFileServer43Failure(431) }
                    } else { try consume(data) }
                }
                if complete { return }
                if let request, remaining == 0 {
                    try body?.close(); body = nil
                    guard let bodyURL else { throw LocalFileServer43Failure(500) }
                    let response = session.respond(request, body: bodyURL)
                    if response.importIPA {
                        guard let imported else { throw LocalFileServer43Failure(503) }
                        self.bodyURL = nil
                        imported(bodyURL) { try? FileManager.default.removeItem(at: bodyURL) }
                    }
                    send(response, head: request.method == "HEAD")
                } else if done || error != nil { cancel() }
                else { receive() }
            } catch let failure as LocalFileServer43Failure {
                send(LocalFileServer43Response(failure.status, "Request rejected."))
            } catch { send(LocalFileServer43Response(500, "Transfer failed.")) }
        }
    }
    private func consume(_ data: Data) throws {
        guard data.count <= remaining else { throw LocalFileServer43Failure(400) }
        try body?.write(contentsOf: data)
        remaining -= data.count
    }
    private func send(_ response: LocalFileServer43Response, head: Bool = false) {
        timeout?.cancel()
        let size = response.size ?? Int64(response.data.count)
        var text = "HTTP/1.1 \(response.status) \(response.status == 207 ? "Multi-Status" : response.status < 300 ? "OK" : "Error")\r\n"
        var headers = response.headers
        headers["Content-Type"] = response.type
        headers["Content-Length"] = String(size)
        headers["Connection"] = "close"
        headers["Cache-Control"] = "no-store"
        headers["Referrer-Policy"] = "no-referrer"
        headers["X-Content-Type-Options"] = "nosniff"
        headers["Content-Security-Policy"] = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'"
        for (name, value) in headers { text += "\(name): \(value)\r\n" }
        text += "\r\n"
        responseFile = response.file
        let payload = Data(text.utf8) + (head || response.file != nil ? Data() : response.data)
        armTimeout()
        connection.send(content: payload, completion: .contentProcessed { [self] error in
            guard error == nil, !complete else { cancel(); return }
            if !head, responseFile != nil { sendFile() } else { cancel() }
        })
    }
    private func sendFile() {
        guard !complete, session.active else { cancel(); return }
        do {
            guard let data = try responseFile?.read(upToCount: 65_536), !data.isEmpty else { cancel(); return }
            armTimeout()
            connection.send(content: data, completion: .contentProcessed { [self] error in
                if error == nil { sendFile() } else { cancel() }
            })
        } catch { cancel() }
    }
}
