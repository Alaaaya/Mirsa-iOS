import Foundation
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif
func tr(_ en: String, _ ar: String) -> String { en }
enum AppLocation { case real, container }
struct ManagedApp: Sendable { var id: String; var location: AppLocation; var installedBundleID: String? }
enum SideloadError: Error { case message(String) }
enum SideloadService { static func devTool(_ kind: String, arg: String = "", outPath: String = "") throws -> Any? { ["complete": true] } }
@MainActor final class AppsStore {
    var busy: String?; var error: String?
    static func dataDir(_ id: String) -> URL { URL(fileURLWithPath: "/tmp/unique-backups-swift/" + id) }
}
class NSFileCoordinator {
    struct ReadingOptions { static let forUploading = ReadingOptions() }
    func coordinate(readingItemAt: URL, options: ReadingOptions, error: inout NSError?, byAccessor: (URL) -> Void) { byAccessor(readingItemAt) }
}
