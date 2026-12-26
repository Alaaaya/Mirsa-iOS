import ActivityKit
import Foundation

/// Live Activity for renewal and install progress, inside the EXISTING
/// MirsaLiveActivity extension. Never contains paths, tokens or container data.
struct MirsaRenewalAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var step: String
        var progress: Double?
        var completed: Int
        var total: Int
        var done: Bool
    }

    let operationID: String
}
