import Foundation

/// A signing operation is not evidence of an install or an in-place update.
/// Only a caller with an explicit install decision may opt into device lookup.
enum PersonalSigningInstallIntent43: String, Codable, CaseIterable {
    case signOnly
    case freshInstall
    case updateInstall

    func applying(to request: [String: Any]) -> [String: Any] {
        var request = request
        request["install_intent"] = rawValue
        return request
    }
}
