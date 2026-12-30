import Foundation
import SwiftUI
import Security

// MARK: - #63: Remote WebDAV (add a server, browse it, pull files)
//
// PROPFIND lists a folder (Depth 1); GET downloads a file into the bundle
// through the caller's onFile closure. Servers live in UserDefaults JSON;
// the password lives in the Keychain (service com.alaa.mirsa.webdav).

struct MirsaWebDAVServer: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var url: String
    var username: String

    static let storeKey = "mirsa.webdav.servers"

    static func loadAll() -> [MirsaWebDAVServer] {
        guard let data = UserDefaults.standard.data(forKey: storeKey),
              let decoded = try? JSONDecoder().decode([MirsaWebDAVServer].self, from: data) else { return [] }
        return decoded
    }

    static func saveAll(_ servers: [MirsaWebDAVServer]) {
        guard let data = try? JSONEncoder().encode(servers) else { return }
        UserDefaults.standard.set(data, forKey: storeKey)
    }

    var baseURL: URL? {
        guard let url = URL(string: url.trimmingCharacters(in: .whitespaces)),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url
    }

    func password() -> String? {
        guard let data = try? MirsaWebDAVKeychain.read("webdav.\(id.uuidString)") else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func setPassword(_ password: String?) {
        if let password, !password.isEmpty {
            try? MirsaWebDAVKeychain.write(Data(password.utf8), key: "webdav.\(id.uuidString)")
        } else {
            try? MirsaWebDAVKeychain.remove("webdav.\(id.uuidString)")
        }
    }

    func deletePassword() {
        try? MirsaWebDAVKeychain.remove("webdav.\(id.uuidString)")
    }
}

private enum MirsaWebDAVKeychain {
    private static let service = "com.alaa.mirsa.webdav"

    static func read(_ key: String) throws -> Data? {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecAttrSynchronizable as String: false,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw NSError(domain: "MirsaWebDAV", code: Int(status)) }
        return data
    }

    static func write(_ data: Data, key: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecAttrSynchronizable as String: false,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            attributes.forEach { add[$0.key] = $0.value }
            let added = SecItemAdd(add as CFDictionary, nil)
            guard added == errSecSuccess else { throw NSError(domain: "MirsaWebDAV", code: Int(added)) }
        } else if status != errSecSuccess {
            throw NSError(domain: "MirsaWebDAV", code: Int(status))
        }
    }

    static func remove(_ key: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecAttrSynchronizable as String: false,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(domain: "MirsaWebDAV", code: Int(status))
        }
    }
}

struct MirsaWebDAVEntry: Identifiable {
    let url: URL
    let name: String
    let isDirectory: Bool
    let size: Int64
    var id: String { url.absoluteString }
}

/// Minimal WebDAV client: PROPFIND (Depth 1) + GET. Basic auth only.
@MainActor
final class MirsaWebDAVClient {
    static let shared = MirsaWebDAVClient()

    func list(server: MirsaWebDAVServer, path: URL) async throws -> [MirsaWebDAVEntry] {
        guard let base = server.baseURL else { throw URLError(.badURL) }
        var request = URLRequest(url: path)
        request.httpMethod = "PROPFIND"
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(propfindBody.utf8)
        addAuth(to: &request, server: server)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) || http.statusCode == 207 else {
            throw URLError(.badServerResponse)
        }
        let entries = try parseMultistatus(data, base: base)
        // The first response is the folder itself — drop it.
        let selfPath = path.path
        return entries.filter { entry in
            let p = entry.url.path
            return p != selfPath && p != selfPath + "/"
        }
    }

    func download(server: MirsaWebDAVServer, entry: MirsaWebDAVEntry) async throws -> URL {
        var request = URLRequest(url: entry.url)
        addAuth(to: &request, server: server)
        let (tmpURL, response) = try await URLSession.shared.download(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            try? FileManager.default.removeItem(at: tmpURL)
            throw URLError(.badServerResponse)
        }
        return tmpURL
    }

    private func addAuth(to request: inout URLRequest, server: MirsaWebDAVServer) {
        guard !server.username.isEmpty, let password = server.password() else { return }
        let credentials = Data("\(server.username):\(password)".utf8).base64EncodedString()
        request.setValue("Basic \(credentials)", forHTTPHeaderField: "Authorization")
    }

    private let propfindBody = """
        <?xml version="1.0" encoding="utf-8" ?>
        <d:propfind xmlns:d="DAV:"><d:prop><d:displayname/><d:resourcetype/><d:getcontentlength/><d:getlastmodified/></d:prop></d:propfind>
        """

    private func parseMultistatus(_ data: Data, base: URL) throws -> [MirsaWebDAVEntry] {
        let parser = XMLParser(data: data)
        let delegate = MultistatusParser(base: base)
        parser.delegate = delegate
        guard parser.parse() else { throw URLError(.cannotParseResponse) }
        return delegate.entries
    }

    /// XMLParser delegate: collects one entry per <response>. Element names
    /// carry their namespace prefix (d:href) — compare the local name only.
    private final class MultistatusParser: NSObject, XMLParserDelegate {
        let base: URL
        var entries: [MirsaWebDAVEntry] = []
        private var currentHref: String?
        private var currentName: String?
        private var currentSize: Int64 = 0
        private var currentIsDir = false
        private var inResponse = false
        private var inResourceType = false
        private var text = ""

        init(base: URL) { self.base = base }

        private func local(_ name: String) -> String {
            name.split(separator: ":").last.map(String.init) ?? name
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?,
                    attributes attributeDict: [String: String] = [:]) {
            let name = local(elementName)
            text = ""
            if name == "response" {
                inResponse = true
                currentHref = nil; currentName = nil; currentSize = 0; currentIsDir = false
            } else if name == "resourcetype" {
                inResourceType = true
            } else if name == "collection", inResourceType {
                currentIsDir = true
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?) {
            guard inResponse else { return }
            let name = local(elementName)
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "href": currentHref = value
            case "displayname": currentName = value
            case "getcontentlength": currentSize = Int64(value) ?? 0
            case "resourcetype": inResourceType = false
            case "response":
                inResponse = false
                guard let href = currentHref, !href.isEmpty else { return }
                let decoded = href.removingPercentEncoding ?? href
                let url: URL
                if let absolute = URL(string: decoded), absolute.scheme != nil {
                    url = absolute
                } else {
                    url = URL(string: decoded, relativeTo: base)?.absoluteURL ?? base.appendingPathComponent(decoded)
                }
                let display = (currentName?.isEmpty == false ? currentName : nil)
                    ?? url.lastPathComponent
                entries.append(MirsaWebDAVEntry(url: url, name: display, isDirectory: currentIsDir, size: currentSize))
            default: break
            }
            text = ""
        }
    }
}

// MARK: - Server list + add form

struct MirsaWebDAVView: View {
    var onFile: (URL) -> Void
    @State private var servers = MirsaWebDAVServer.loadAll()
    @State private var showAdd = false

    var body: some View {
        // Patch #85: a plain page now (pushed from Settings); no nested
        // NavigationStack, or the back button would disappear.
        List {
            if servers.isEmpty {
                Section {
                    Text(MirsaTr.ft("No servers"))
                        .foregroundStyle(MirsaPalette.textSecondary)
                }
            } else {
                Section {
                    ForEach(servers) { server in
                        NavigationLink {
                            MirsaWebDAVBrowserView(server: server, path: server.baseURL ?? URL(string: "https://localhost")!, onFile: onFile)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(server.name).lineLimit(2).mirsaNaturalDirection(server.name)
                                Text(MirsaBidi.isolateLTR(server.url)).font(.caption).foregroundStyle(MirsaPalette.textSecondary).lineLimit(1)
                                    .mirsaLTRIdentifier()
                            }
                        }
                    }
                    .onDelete(perform: deleteServers)
                }
            }
            Section {
                Button { showAdd = true } label: {
                    Label(MirsaTr.ft("Add server"), systemImage: "plus.circle")
                }
            }
        }
        .navigationTitle(MirsaTr.ft("WebDAV"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showAdd) {
            MirsaWebDAVAddServerView { server, password in
                var updated = servers
                updated.append(server)
                servers = updated
                MirsaWebDAVServer.saveAll(updated)
                server.setPassword(password)
            }
        }
    }

    private func deleteServers(at offsets: IndexSet) {
        var updated = servers
        for i in offsets { updated[i].deletePassword() }
        updated.remove(atOffsets: offsets)
        servers = updated
        MirsaWebDAVServer.saveAll(updated)
    }
}

struct MirsaWebDAVAddServerView: View {
    var onSave: (MirsaWebDAVServer, String) -> Void
    @State private var name = ""
    @State private var url = ""
    @State private var username = ""
    @State private var password = ""
    @State private var invalid = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(MirsaTr.ft("Name"), text: $name)
                    TextField(MirsaTr.ft("URL"), text: $url)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField(MirsaTr.ft("Username"), text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField(MirsaTr.ft("Password"), text: $password)
                }
                if invalid {
                    Section {
                        Text(MirsaTr.ft("Invalid link")).foregroundStyle(.red).font(.footnote)
                    }
                }
            }
            .navigationTitle(MirsaTr.ft("Add server"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(MirsaTr.ft("Save")) { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty
                                  || url.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button(MirsaTr.ft("Cancel")) { dismiss() }
                }
            }
        }
    }

    private func save() {
        let server = MirsaWebDAVServer(
            id: UUID(),
            name: name.trimmingCharacters(in: .whitespaces),
            url: url.trimmingCharacters(in: .whitespaces),
            username: username.trimmingCharacters(in: .whitespaces))
        guard server.baseURL != nil else { invalid = true; return }
        onSave(server, password)
        dismiss()
    }
}

// MARK: - Remote browser

struct MirsaWebDAVBrowserView: View {
    let server: MirsaWebDAVServer
    let path: URL
    var onFile: (URL) -> Void
    @State private var entries: [MirsaWebDAVEntry] = []
    @State private var loading = false
    @State private var error: String?
    @State private var downloading: Set<String> = []
    @State private var notice: String?

    var body: some View {
        List {
            if loading {
                Section { HStack { ProgressView(); Text(MirsaTr.ft("Working…")).font(.footnote).foregroundStyle(MirsaPalette.textSecondary) } }
            }
            if let notice {
                Section { Text(notice).font(.footnote).foregroundStyle(.green) }
            }
            Section {
                ForEach(entries) { entry in
                    if entry.isDirectory {
                        NavigationLink {
                            MirsaWebDAVBrowserView(server: server, path: entry.url, onFile: onFile)
                        } label: {
                            Label(entry.name, systemImage: "folder.fill").foregroundStyle(.blue)
                        }
                    } else {
                        HStack {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.name).lineLimit(1)
                                    Text(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
                                        .font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                                }
                            } icon: {
                                Image(systemName: "doc").foregroundStyle(MirsaPalette.textSecondary)
                            }
                            Spacer()
                            if downloading.contains(entry.id) {
                                ProgressView()
                            } else {
                                Button { download(entry) } label: {
                                    Image(systemName: "square.and.arrow.down")
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            if let error {
                Section { Text(error).foregroundStyle(.red).font(.footnote) }
            }
        }
        .navigationTitle(path.lastPathComponent.isEmpty ? server.name : path.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
    }

    private func reload() async {
        loading = true; error = nil
        do {
            entries = try await MirsaWebDAVClient.shared.list(server: server, path: path)
        } catch {
            self.error = String(describing: error)
        }
        loading = false
    }

    private func download(_ entry: MirsaWebDAVEntry) {
        downloading.insert(entry.id)
        Task {
            do {
                let tmp = try await MirsaWebDAVClient.shared.download(server: server, entry: entry)
                onFile(tmp)
                notice = MirsaTr.ft("Saved %@", entry.name)
            } catch {
                self.error = String(describing: error)
            }
            downloading.remove(entry.id)
        }
    }
}
