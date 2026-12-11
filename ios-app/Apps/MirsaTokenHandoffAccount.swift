import Foundation

extension AppsStore {
    /// Pure mapping only; AppsStore owns all generation checks and publication.
    static func validatedTokenAccount(_ object: [String: Any]) -> AccountState {
        var state = AccountState()
        state.email = object["email"] as? String ?? ""
        state.teamName = object["team_name"] as? String ?? ""
        state.teamID = object["team_id"] as? String ?? ""
        state.certSerial = object["cert_serial"] as? String ?? ""
        if let expires = object["cert_expires"] as? Double { state.certExpires = Date(timeIntervalSince1970: expires) }
        state.appIDsAvailable = object["app_ids_available"] as? Int
        state.appIDsMax = object["app_ids_max"] as? Int
        // Read-only account activation. No CSR, revocation, install, or automatic resign.
        return state
    }
}
