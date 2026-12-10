import Foundation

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
    var sourceProvenance: SourceAppProvenance? = nil
    var filename: String { id.uuidString + ".ipa" }
}

