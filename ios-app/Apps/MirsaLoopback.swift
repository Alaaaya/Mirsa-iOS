import Foundation
import CryptoKit
import Security
import Combine
import UIKit

@_silgen_name("al_loopback_start")
private func loopbackStart(_ server: UnsafePointer<UInt8>, _ peer: UnsafePointer<UInt8>, _ port: UInt16) -> Int32
@_silgen_name("al_loopback_stop")
private func loopbackStop()
@_silgen_name("al_loopback_status")
private func loopbackStatus() -> Int32

enum MirsaLoopbackProvider: String, CaseIterable, Identifiable {
    case clashMi, wireGuard, localDevVPN
    var id: String { rawValue }
    var title: String {
        switch self { case .clashMi: return "Clash Mi"; case .wireGuard: return "WireGuard"; case .localDevVPN: return "LocalDevVPN" }
    }
}

/// Credentials never leave this device except the explicit local VPN file export.
@MainActor final class MirsaLoopback: ObservableObject {
    static let shared = MirsaLoopback()
    static let providerKey = "mirsa.loopback.provider"
    @Published private(set) var status: Int32 = 0
    @Published private(set) var error: String?
    private var foreground = false
    private var record: Keys?
    private static let service = "mirsa.local-loopback.v1"
    struct Keys: Codable {
        let server: Data
        let client: Data
        let port: UInt16
    }
    var provider: MirsaLoopbackProvider {
        MirsaLoopbackProvider(rawValue: UserDefaults.standard.string(forKey: Self.providerKey) ?? "") ?? .localDevVPN
    }
    func scene(active: Bool) {
        foreground = active
        reconcile()
    }
    func reconcile() {
        guard provider == .wireGuard else {
            loopbackStop(); status = 0
            return
        }
        guard foreground else { return }
        do {
            let keys = try loadKeys()
            let client = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: keys.client)
            let publicKey = client.publicKey.rawRepresentation
            let result = keys.server.withUnsafeBytes { server in
                publicKey.withUnsafeBytes { peer in
                    loopbackStart(server.bindMemory(to: UInt8.self).baseAddress!,
                                  peer.bindMemory(to: UInt8.self).baseAddress!, keys.port)
                }
            }
            guard result == 0 else { throw Failure.listener }
            error = nil
            status = loopbackStatus()
        } catch {
            self.error = error.localizedDescription
            status = 0
        }
    }
    func refreshStatus() { status = loopbackStatus() }
    private func loadKeys() throws -> Keys {
        if let record { return record }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: "device",
            kSecAttrSynchronizable as String: false
        ]
        var read = query
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let result = SecItemCopyMatching(read as CFDictionary, &value)
        if result == errSecSuccess {
            guard let data = value as? Data else { throw Failure.storage }
            let keys = try JSONDecoder().decode(Keys.self, from: data)
            guard keys.server.count == 32, keys.client.count == 32, keys.port >= 1024 else { throw Failure.storage }
            record = keys
            return keys
        }
        guard result == errSecItemNotFound else { throw Failure.storage }
        let keys = Keys(server: Curve25519.KeyAgreement.PrivateKey().rawRepresentation,
                        client: Curve25519.KeyAgreement.PrivateKey().rawRepresentation,
                        port: UInt16.random(in: 40000...60000))
        var add = query
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecValueData as String] = try JSONEncoder().encode(keys)
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { throw Failure.storage }
        record = keys
        return keys
    }
    func configuration() throws -> String {
        let keys = try loadKeys()
        let server = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: keys.server)
        return """
        [Interface]
        PrivateKey = \(keys.client.base64EncodedString())
        Address = 10.7.0.10/32
        MTU = 1280

        [Peer]
        PublicKey = \(server.publicKey.rawRepresentation.base64EncodedString())
        AllowedIPs = 10.7.0.1/32
        Endpoint = 127.0.0.1:\(keys.port)
        PersistentKeepalive = 15

        """
    }
    /// This explicit export is excluded from backup and retained only for the share sheet.
    func exportConfiguration() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MirsaLocalLoopback", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.protectionKey: FileProtectionType.complete])
        var url = directory.appendingPathComponent("Loopback.conf")
        try Data(configuration().utf8).write(to: url, options: [.atomic, .completeFileProtection])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        return url
    }
    static func clearExport() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("MirsaLocalLoopback/Loopback.conf")
        try? FileManager.default.removeItem(at: file)
    }
    enum Failure: LocalizedError {
        case storage, listener
        var errorDescription: String? {
            switch self {
            case .storage: return tr("The device's local VPN keys could not be opened. No keys were replaced.", "ما قدرنا نفتح مفاتيح النفق المحلي. ما تبدّل أي مفتاح.")
            case .listener: return tr("The local VPN listener could not start. Close other local VPN responder apps and retry.", "ما اشتغل المستجيب المحلي. سكّر التطبيقات التانية يلي بتستجيب للنفق وجرّب.")
            }
        }
    }
}
