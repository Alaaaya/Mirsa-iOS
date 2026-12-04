import Foundation

/// Pairing receipt only. The pairing file is delivered by the iSH installer; Setup never creates one.
enum Pairing {
    static var docs: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static var filePath: String { SecureTransfer.pairingPath }
    static var hasFile: Bool { SecureTransfer.hasImport }

}

enum SetupError: LocalizedError {
    case msg(String)
    var errorDescription: String? { if case .msg(let m) = self { return m }; return nil }
}
