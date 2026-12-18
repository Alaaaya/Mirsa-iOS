import Foundation

/// Separate from private/PIN hiding and version history.
struct PersonalProjectPolicy: Equatable, Sendable {
    var isLocked: Bool = false
    var isArchived: Bool = false
    var allowsMutation: Bool { !isLocked && !isArchived }
}

struct PersonalLibraryApp: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    var bundleID: String
    var version: String
    let signed: Bool
    let date: Date
    /// Last successful signing of this project in Mirsa (nil = never signed
    /// here). The projects sort (newest/oldest) uses it, falling back to
    /// the import date. Old library.json files decode it as nil.
    var lastSignedAt: Date? = nil
    /// File name the user imported (nil for projects imported before this field existed; never guessed).
    var originalFileName: String? = nil
    /// Independent from PIN/private hiding and version history. Optional backing
    /// fields preserve synthesized decoding of indexes created before .62.
    var projectLocked: Bool? = nil
    var projectArchived: Bool? = nil
    var projectPolicy: PersonalProjectPolicy {
        get { PersonalProjectPolicy(isLocked: projectLocked == true, isArchived: projectArchived == true) }
        set { projectLocked = newValue.isLocked; projectArchived = newValue.isArchived }
    }
    var filename: String { id.uuidString + ".ipa" }
}

