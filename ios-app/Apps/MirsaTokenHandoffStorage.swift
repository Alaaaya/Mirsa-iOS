import Foundation
import Security
import Darwin

/// All secret material is one checked, device-only Keychain item. File store is PUBLIC bootstrap/request and CIPHERTEXT only.
struct MirsaTokenHandoffState: Codable, Equatable {
    struct Pending: Codable, Equatable {
        let request: MirsaTokenHandoffWire.Request
        let recipientKey: Data
    }
    struct Active: Codable, Equatable {
        let stateJSON: Data
        let tokenExpiry: UInt64
        let identity: MirsaTokenHandoffWire.Identity
    }
    var version = 3
    var pending: Pending?
    var lastConsumedID: String?
    var active: Active?
}

protocol MirsaTokenHandoffStateStore {
    func load() throws -> MirsaTokenHandoffState
    func save(_ state: MirsaTokenHandoffState) throws
}

struct MirsaTokenHandoffKeychain: MirsaTokenHandoffStateStore {
    let group: String
    private let service: String

    init(group: String) {
        self.group = group
        self.service = "com.alaa.mirsa.token-handoff.v3"
    }

    #if DEBUG && MIRSA_SESSION_PROCESS_TESTS && targetEnvironment(simulator)
    private init(group: String, processResetService: String) {
        self.group = group
        self.service = processResetService
    }

    static func processResetFixture(group: String, runID: UUID) -> MirsaTokenHandoffKeychain {
        MirsaTokenHandoffKeychain(group: group,
            processResetService: "com.alaa.mirsa.qa.session-reset46." + runID.uuidString)
    }
    #endif

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "state", kSecAttrAccessGroup as String: group,
         kSecAttrSynchronizable as String: false]
    }
    func load() throws -> MirsaTokenHandoffState {
        var q = query; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &value)
        if status == errSecItemNotFound { return MirsaTokenHandoffState() }
        guard status == errSecSuccess, let data = value as? Data, data.count <= 1048576 else { throw MirsaTokenHandoffWire.Failure.storage }
        let state = try JSONDecoder().decode(MirsaTokenHandoffState.self, from: data)
        guard state.version == 3 else { throw MirsaTokenHandoffWire.Failure.storage }
        let migration = SecItemUpdate(query as CFDictionary,
            [kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly] as CFDictionary)
        guard migration == errSecSuccess else { throw MirsaTokenHandoffWire.Failure.storage }
        return state
    }
    func save(_ state: MirsaTokenHandoffState) throws {
        let data = try JSONEncoder().encode(state)
        guard data.count <= 1048576 else { throw MirsaTokenHandoffWire.Failure.storage }
        let attrs: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw MirsaTokenHandoffWire.Failure.storage }
        var add = query; attrs.forEach { add[$0.key] = $0.value }
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { throw MirsaTokenHandoffWire.Failure.storage }
    }
}

protocol MirsaTokenHandoffFileStore {
    func read(_ name: String, limit: Int) throws -> Data?
    func writeRequest(_ data: Data) throws
    func removeInbox(ifUnchanged expected: Data) throws
}

final class MirsaTokenHandoffFiles: MirsaTokenHandoffFileStore {
    private let descriptor: Int32
    init(create: Bool) throws {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let root = support.appendingPathComponent("MirsaTokenHandoff", isDirectory: true)
        if create {
            try fm.createDirectory(at: root, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700, .protectionKey: FileProtectionType.complete])
            var url = root; var resources = URLResourceValues(); resources.isExcludedFromBackup = true
            try url.setResourceValues(resources)
        }
        // Refuse symbolic links in any component beneath the application home.
        let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path
        guard root.path.hasPrefix(home + "/") else { throw MirsaTokenHandoffWire.Failure.storage }
        var path = home
        for part in root.path.dropFirst(home.count).split(separator: "/") {
            path += "/" + part; var st = stat()
            guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { throw MirsaTokenHandoffWire.Failure.storage }
        }
        descriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw MirsaTokenHandoffWire.Failure.storage }
        if fchmod(descriptor, 0o700) != 0 { close(descriptor); throw MirsaTokenHandoffWire.Failure.storage }
    }
    deinit { close(descriptor) }
    func read(_ name: String, limit: Int) throws -> Data? {
        guard ["bootstrap.json", "request.json", "inbox.json"].contains(name) else { throw MirsaTokenHandoffWire.Failure.invalid }
        let fd = openat(descriptor, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if fd < 0, errno == ENOENT { return nil }
        guard fd >= 0 else { throw MirsaTokenHandoffWire.Failure.storage }
        defer { close(fd) }; var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1,
              st.st_size > 0, st.st_size <= off_t(limit) else { throw MirsaTokenHandoffWire.Failure.invalid }
        var data = Data(count: Int(st.st_size))
        let count = data.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, $0.count) }
        guard count == data.count else { throw MirsaTokenHandoffWire.Failure.storage }
        var extra: UInt8 = 0
        guard Darwin.read(fd, &extra, 1) == 0 else { throw MirsaTokenHandoffWire.Failure.changed }
        return data
    }
    func writeRequest(_ data: Data) throws {
        guard data.count <= MirsaTokenHandoffWire.requestLimit else { throw MirsaTokenHandoffWire.Failure.invalid }
        let temporary = ".request-" + UUID().uuidString
        let fd = openat(descriptor, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw MirsaTokenHandoffWire.Failure.storage }
        defer { close(fd); unlinkat(descriptor, temporary, 0) }
        let count = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) }
        guard count == data.count, fsync(fd) == 0,
              renameat(descriptor, temporary, descriptor, "request.json") == 0 else { throw MirsaTokenHandoffWire.Failure.storage }
    }
    /// Cleanup is never authority to commit. Do not remove a producer's replacement.
    func removeInbox(ifUnchanged expected: Data) throws {
        guard try read("inbox.json", limit: MirsaTokenHandoffWire.inboxLimit) == expected else { return }
        guard unlinkat(descriptor, "inbox.json", 0) == 0 || errno == ENOENT else { throw MirsaTokenHandoffWire.Failure.storage }
    }
}
