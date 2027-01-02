import Foundation
import Darwin
import MachO
import Security
import SwiftUI
import UIKit
import BackgroundTasks
import UserNotifications

/// Where an app lives.
enum AppLocation: String, Codable { case container, real }

/// One app managed by the Apps tab.
struct ManagedApp: Codable, Identifiable, Hashable {
    var id: String                 // original CFBundleIdentifier
    var name: String
    var version: String
    var sizeBytes: Int64
    var location: AppLocation
    var installedBundleID: String? // real apps: id with the team suffix
    var expires: Date?             // real apps: provisioning profile expiry
    var signedSerial: String?      // container apps: cert serial they were signed with
    var wantsNotifications: Bool
    var hasExtensions: Bool
    var addedAt: Date

    /// Whole days until the profile expires. One formula for every surface:
    /// the tile badge, search/sort, the signing-expiry dashboard and Mirsa's own
    /// profile (`AppsSearchSort.daysLeft`).
    var daysLeft: Int? { AppsSearchSort.daysLeft(until: expires) }
}

struct ContainerDataIdentity: Equatable {
    let device: dev_t
    let inode: ino_t
    let parentDevice: dev_t
    let parentInode: ino_t
}

/// An imported IPA waiting for the user to pick Container or Real App.
struct PendingImport: Identifiable {
    let id: UUID
    let originalIPA: URL
    let extractedApp: URL
    let workDir: URL
    let bundleID: String
    let name: String
    let version: String
    let icon: UIImage?
    let wantsNotifications: Bool
    let hasExtensions: Bool
    let sizeBytes: Int64
    var editOptions: IPAEditOptions? = nil
    var sourceBundleID: String? = nil
    var replacingContainerID: String? = nil
    var replacementDataIdentity: ContainerDataIdentity? = nil
}

/// Read-only ownership plan, revalidated after backup and before each explicit deletion.
/// The trusted parent is the host application-support directory, never guest metadata.
enum GuestDeletionSafety {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    struct Identity: Equatable {
        let device: UInt64
        let inode: UInt64
        let type: UInt32
        let links: UInt64
    }
    struct Plan: Equatable {
        let root: URL
        let anchor: URL
        let sandbox: URL
        let ids: [String]
        let target: String
        let targets: [URL]
        let identities: [String: Identity]
    }
    static func validID(_ id: String) -> Bool {
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        return id.utf8.count <= 255 && parts.count >= 2 && parts.allSatisfy { part in
            !part.isEmpty && part.utf8.allSatisfy { byte in
                (65...90).contains(byte) || (97...122).contains(byte) ||
                (48...57).contains(byte) || byte == 45 || byte == 95
            }
        }
    }
    static func identity(_ url: URL) throws -> Identity? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            if errno == ENOENT { return nil }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return Identity(device: UInt64(st.st_dev), inode: UInt64(st.st_ino),
                        type: UInt32(st.st_mode & mode_t(S_IFMT)),
                        links: (st.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) ? 1 : UInt64(st.st_nlink))
    }
    static func plan(root: URL, trustedParent: URL, trustedSandboxRoot: URL, ids: [String], target: String) throws -> Plan {
        guard validID(target), ids.allSatisfy(validID), Set(ids).count == ids.count,
              ids.filter({ $0 == target }).count == 1 else {
            throw Failure(message: "Deletion blocked: invalid or duplicate application identity.")
        }
        // Only the OS-level aliases ABOVE the sandbox home may resolve. Every
        // descendant (Library, Application Support and storage roots) must be real.
        let sandbox = trustedSandboxRoot.resolvingSymlinksInPath().standardizedFileURL
        let library = sandbox.appendingPathComponent("Library", isDirectory: true)
        let anchor = library.appendingPathComponent("Application Support", isDirectory: true)
        let canonicalRoot = anchor.appendingPathComponent("AirCardApps", isDirectory: true)
        guard trustedParent.resolvingSymlinksInPath().standardizedFileURL.path == anchor.path,
              root.standardizedFileURL.path == trustedParent.standardizedFileURL.appendingPathComponent("AirCardApps").path,
              root.resolvingSymlinksInPath().path == canonicalRoot.path,
              let homeID = try identity(sandbox), homeID.type == UInt32(S_IFDIR) else {
            throw Failure(message: "Deletion blocked: application storage root is not owned by this host.")
        }
        var snapshots: [String: Identity] = [sandbox.path: homeID]
        for directory in [library, anchor] {
            guard let value = try identity(directory), value.type == UInt32(S_IFDIR),
                  directory.resolvingSymlinksInPath().path == directory.path else {
                throw Failure(message: "Deletion blocked: host storage ancestry is aliased.")
            }
            snapshots[directory.path] = value
        }
        var owners: [String: String] = [:]
        func inspect(_ url: URL, directory: Bool, owner: String? = nil) throws {
            guard url.path.hasPrefix(anchor.path + "/") else {
                throw Failure(message: "Deletion blocked: path escaped application storage.")
            }
            if let value = try identity(url) {
                guard value.type == UInt32(directory ? S_IFDIR : S_IFREG),
                      url.resolvingSymlinksInPath().path == url.path,
                      directory || value.links == 1 else {
                    throw Failure(message: "Deletion blocked: symlink, shared inode or unexpected storage type.")
                }
                snapshots[url.path] = value
                if let owner {
                    let key = "\(value.device):\(value.inode)"
                    guard owners[key] == nil else {
                        throw Failure(message: "Deletion blocked: application paths share an inode.")
                    }
                    owners[key] = owner
                }
            }
        }
        try inspect(canonicalRoot, directory: true)
        let containers = canonicalRoot.appendingPathComponent("Container")
        let applications = containers.appendingPathComponent("Applications")
        let data = containers.appendingPathComponent("Data")
        let originals = canonicalRoot.appendingPathComponent("Originals")
        let icons = canonicalRoot.appendingPathComponent("Icons")
        for directory in [containers, applications, data, originals, icons] {
            try inspect(directory, directory: true)
        }
        func paths(_ id: String) -> [URL] {
            [applications.appendingPathComponent(id + ".app", isDirectory: true), data.appendingPathComponent(id, isDirectory: true),
             originals.appendingPathComponent(id + ".ipa", isDirectory: false), icons.appendingPathComponent(id + ".png", isDirectory: false)]
        }
        for id in ids {
            for (index, path) in paths(id).enumerated() {
                try inspect(path, directory: index < 2, owner: id)
            }
        }
        return Plan(root: root, anchor: trustedParent, sandbox: trustedSandboxRoot, ids: ids, target: target,
                    targets: paths(target), identities: snapshots)
    }
    static func revalidate(_ expected: Plan) throws {
        guard try plan(root: expected.root, trustedParent: expected.anchor,
                       trustedSandboxRoot: expected.sandbox, ids: expected.ids, target: expected.target) == expected else {
            throw Failure(message: "Deletion blocked: application storage changed during backup or deletion.")
        }
    }
    private static func checked(_ result: Int32) throws {
        guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }
    private static func matches(_ st: stat, _ expected: Identity) -> Bool {
        UInt64(st.st_dev) == expected.device && UInt64(st.st_ino) == expected.inode &&
        UInt32(st.st_mode & mode_t(S_IFMT)) == expected.type
    }
    /// All traversal and removals are relative to pinned, no-follow directory FDs.
    /// This confines traversal, not a claim of immunity to every concurrent rename.
    private static func pinnedRemove(_ path: URL, plan: Plan) throws {
        let anchor = plan.sandbox.resolvingSymlinksInPath().standardizedFileURL
        var descriptor = open(anchor.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { close(descriptor) }
        var current = anchor
        var status = stat()
        try checked(fstat(descriptor, &status))
        guard let expectedAnchor = plan.identities[anchor.path], matches(status, expectedAnchor) else {
            throw Failure(message: "Deletion blocked: host storage identity changed.")
        }
        let relative = path.path.dropFirst(anchor.path.count + 1).split(separator: "/").map(String.init)
        for component in relative.dropLast() {
            current.appendPathComponent(component)
            let next = openat(descriptor, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard next >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            do {
                try checked(fstat(next, &status))
                guard let expected = plan.identities[current.path], matches(status, expected) else {
                    throw Failure(message: "Deletion blocked: pinned parent identity changed.")
                }
            } catch { close(next); throw error }
            close(descriptor)
            descriptor = next
        }
        guard let name = relative.last, let expected = plan.identities[path.path] else {
            throw Failure(message: "Deletion blocked: path was not in the approved ownership plan.")
        }
        try removeEntry(parent: descriptor, name: name, expected: expected, device: expected.device)
    }
    private static func removeEntry(parent: Int32, name: String, expected: Identity? = nil, device: UInt64) throws {
        var before = stat()
        try checked(fstatat(parent, name, &before, AT_SYMLINK_NOFOLLOW))
        guard UInt64(before.st_dev) == device else {
            throw Failure(message: "Deletion blocked: nested path crossed a filesystem boundary.")
        }
        if let expected, !matches(before, expected) {
            throw Failure(message: "Deletion blocked: target identity changed.")
        }
        if (before.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) {
            let child = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard child >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            defer { close(child) }
            var opened = stat()
            try checked(fstat(child, &opened))
            guard opened.st_dev == before.st_dev, opened.st_ino == before.st_ino else {
                throw Failure(message: "Deletion blocked: directory was replaced while opening.")
            }
            let listingFD = dup(child)
            guard listingFD >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            guard let listing = fdopendir(listingFD) else {
                close(listingFD)
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            defer { closedir(listing) }
            while true {
                errno = 0
                guard let entry = readdir(listing) else {
                    if errno != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
                    break
                }
                let entryName = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) {
                        String(cString: $0)
                    }
                }
                if entryName != ".", entryName != ".." {
                    try removeEntry(parent: child, name: entryName, device: device)
                }
            }
            var remaining = stat()
            try checked(fstatat(parent, name, &remaining, AT_SYMLINK_NOFOLLOW))
            guard remaining.st_dev == opened.st_dev, remaining.st_ino == opened.st_ino else {
                throw Failure(message: "Deletion blocked: directory entry changed during removal.")
            }
            try checked(unlinkat(parent, name, AT_REMOVEDIR))
        } else {
            // Symlinks encountered INSIDE an owned tree are unlinked, never followed.
            var remaining = stat()
            try checked(fstatat(parent, name, &remaining, AT_SYMLINK_NOFOLLOW))
            guard remaining.st_dev == before.st_dev, remaining.st_ino == before.st_ino else {
                throw Failure(message: "Deletion blocked: file entry changed during removal.")
            }
            try checked(unlinkat(parent, name, 0))
        }
    }
    static func backupDirectory(sandbox: URL, id: String) throws -> URL {
        guard validID(id) else { throw Failure(message: "Backup blocked: invalid application identity.") }
        let home = sandbox.resolvingSymlinksInPath().standardizedFileURL
        let documents = home.appendingPathComponent("Documents", isDirectory: true)
        let backups = documents.appendingPathComponent("Backups", isDirectory: true)
        let directory = backups.appendingPathComponent(id, isDirectory: true)
        guard let homeID = try identity(home), homeID.type == UInt32(S_IFDIR) else {
            throw Failure(message: "Backup blocked: sandbox home is unavailable.")
        }
        for folder in [documents, backups, directory] {
            if let value = try identity(folder) {
                guard value.type == UInt32(S_IFDIR), folder.resolvingSymlinksInPath().path == folder.path else {
                    throw Failure(message: "Backup blocked: aliased backup ancestry.")
                }
            } else if folder == documents {
                throw Failure(message: "Backup blocked: Documents is unavailable.")
            } else {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            }
        }
        return directory
    }
    @MainActor
    static func requireBackup(_ expected: Plan, backup: () async throws -> Void) async throws {
        try revalidate(expected)
        try await backup()
        try revalidate(expected)
    }
    static func removeAndCommit(_ expected: Plan,
                                remover: ((URL) throws -> Void)? = nil,
                                commit: () throws -> Void) throws {
        try remove(expected, remover: remover)
        try commit()
    }
    static func remove(_ expected: Plan, remover: ((URL) throws -> Void)? = nil) throws {
        try revalidate(expected)
        // Keep all surviving inode expectations, including other guests and every parent.
        var remaining = expected
        for path in expected.targets {
            try revalidate(remaining)
            guard remaining.identities[path.path] != nil else { continue }
            if let remover { try remover(path) }
            else { try pinnedRemove(path, plan: remaining) }
            guard try identity(path) == nil else {
                throw Failure(message: "Deletion failed: a requested path still exists. The application record was retained.")
            }
            var identities = remaining.identities
            identities.removeValue(forKey: path.path)
            remaining = Plan(root: remaining.root, anchor: remaining.anchor, sandbox: remaining.sandbox, ids: remaining.ids,
                             target: remaining.target, targets: remaining.targets, identities: identities)
        }
    }
}

enum ContainerInstallConflictChoice { case replaceKeepingData, newIsolated, cancel }

struct ContainerInstallConflict: Identifiable {
    let id: UUID
    let existingID: String
    let incomingName: String
    let canReplaceKeepingData: Bool
    let dataIdentity: ContainerDataIdentity?
}

struct AccountState: Equatable {
    var email: String = ""
    var teamName: String = ""
    var teamID: String = ""
    var certSerial: String = ""
    var certStatus: String = ""
    var certExpires: Date?
    var appIDsAvailable: Int?
    var appIDsMax: Int?
}

@MainActor
final class AppsStore: ObservableObject {
    static let shared = AppsStore()
    nonisolated static let bgTaskID = "com.alaa.mirsa.apps.refresh"

    @Published var apps: [ManagedApp] = []
    @Published private(set) var legacyInstallDiagnostics: [String] = []
    @Published var account: AccountState? = nil
    /// Presentation only. Never use this identity to authorize signing or renewal.
    @Published private(set) var savedDeveloperEmail: String?
    private var accountGeneration = UUID()

    private var importedTokenGeneration: UUID?

    /// Invalidate suspended manual login BEFORE token validation. Display email is never authority.
    func beginTokenValidation(restoring: Bool) -> UUID? {
        guard account == nil, !SideloadService.isLoggedIn else { return nil }
        // Restoring keeps ensureSession's captured generation. New explicit imports replace pending logins.
        if !restoring {
            if let owner = loginBusyOwner { releaseLoginBusy(owner) }
            accountGeneration = UUID()
        }
        importedTokenGeneration = accountGeneration
        return accountGeneration
    }

    func ownsTokenValidation(_ lease: UUID) -> Bool {
        lease == accountGeneration && importedTokenGeneration == lease &&
        account == nil && !SideloadService.isLoggedIn
    }

    func publishValidatedTokenAccount(_ object: [String: Any], lease: UUID) {
        // Called synchronously after Rust commit: Rust now owns the active session.
        guard lease == accountGeneration, importedTokenGeneration == lease else { return }
        guard object["session_validated"] as? Bool == true,
              object["certificate_loaded"] as? Bool == false else { return }
        account = Self.validatedTokenAccount(object)
    }

    /// Read-only refresh of an already activated token session, guarded across await by caller.
    func applyValidatedDeveloperSession(_ object: [String: Any], generation: UUID) {
        guard generation == accountGeneration, importedTokenGeneration == generation,
              object["session_validated"] as? Bool == true,
              object["certificate_loaded"] as? Bool == false else { return }
        account = Self.validatedTokenAccount(object)
    }

    private var loginBusyOwner: UUID?

    private func releaseLoginBusy(_ owner: UUID) {
        guard loginBusyOwner == owner else { return }
        busy = nil
    }

    private static func canonicalDeveloperEmail(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func restoreSavedDeveloperIdentity() {
        let start = Date()
        savedDeveloperEmail = (try? Keychain.readLogin())?.email
        NSLog("[mirsa-session] stage=local-identity milliseconds=%.0f",
              Date().timeIntervalSince(start) * 1000)
    }

    private func ownsAccountRequest(_ generation: UUID, email: String) -> Bool {
        guard generation == accountGeneration,
              let saved = (try? Keychain.readLogin())?.email else { return false }
        return Self.canonicalDeveloperEmail(saved) == Self.canonicalDeveloperEmail(email)
    }
    // Every write transfers ownership away from the suspended login, even
    // when another operation happens to use the same display text.
    @Published var busy: String? = nil {
        didSet { loginBusyOwner = nil }
    }
    @Published var progress: Double = 0
    @Published var isDownloading = false
    @Published var downloadHasKnownSize = false
    /// Exact requested URL, not an unverified bundle ID from a source feed.
    @Published var sourceDownloadURL: URL?
    /// Token of the InstallTracker request that owns the current download/import, if any.
    var installToken: UUID?
    var downloadTask: Task<URL, Error>?
    var downloadID: UUID?
    var downloadOperationID: UUID?
    @Published var pending: PendingImport? = nil
    @Published private(set) var containerInstallConflict: ContainerInstallConflict?
    @Published private(set) var pendingInstallInProgress = false
    @Published private(set) var pendingInstallMessage: String?
    @Published private(set) var lastPendingInstallSucceeded: Bool?
    @Published var prompt: SideloadPrompt? = nil
    @Published var errorOffersReimport = false
    @Published var errorOffersSettings = false
    @Published var errorOffersLocalDevVPN = false
    // Sanitize at the write boundary, never by assigning an observed property
    // from its own didSet. @Published re-enters that observer on normalization.
    @Published private var sanitizedError: String? = nil
    var error: String? {
        get { sanitizedError }
        set {
            if newValue == nil {
                errorOffersLocalDevVPN = false
                errorOffersSettings = false
                errorOffersReimport = false
            }
            sanitizedError = newValue.map {
                InstallErrorText.sanitize($0, arabic: L.isArabic, languageCode: L.lang.rawValue)
            }
        }
    }
    private var renewals: [String: Task<Bool, Never>] = [:]
    /// Expiry taken from the profile Mirsa signed for the last successful
    /// install of each app (al_sl_install's `expires`). Cleared before every
    /// attempt, so a stale date is never used as renewal evidence.
    private var signedExpiries: [String: Date] = [:]
    private var deletingApps: Set<String> = []
    @Published var toast: String? = nil
    /// Per-app bulk-renew outcomes. Success is recorded only after the installed
    /// embedded.mobileprovision expiry has been read.
    @Published var bulkRenewItems: [BulkRenewItem] = []
    @Published var bulkRenewRunning = false
    /// "App name: reason" for every failed row of the last bulk-renew run.
    /// Kept separately from the summary so the specific reason is never lost.
    @Published var bulkRenewFailureDetails: [String] = []
    var installedProvisionReader: InstalledProvisionReading = DeviceInstalledProvisionReader()
    var bulkRenewSucceededCount: Int {
        bulkRenewItems.reduce(0) { if case .succeeded = $1.state { return $0 + 1 }; return $0 }
    }
    var bulkRenewFailedCount: Int {
        bulkRenewItems.reduce(0) { if case .failed = $1.state { return $0 + 1 }; return $0 }
    }
    /// Bundle id of the Mirsa that installSelf just installed (to open it).
    @Published var installedSelfBundleID: String? = nil
    /// This Mirsa was signed with an older certificate: offer a one-tap repair.
    @Published var needsRepair = false

    /// Built as "Mirsa Setup": a small installer that installs Mirsa with the
    /// user's Apple ID and hands over the login, signing key and pairing.
    nonisolated static var isSetupMode: Bool {
        Bundle.main.object(forInfoDictionaryKey: "MirsaSetupMode") as? Bool ?? false
    }
    nonisolated static let handoffName = "MirsaHandoff.json"
    nonisolated static let handoffPairingName = "MirsaHandoff-pairing.plist"

    /// First launch of a Mirsa installed by Mirsa Setup: take over its
    /// Keychain items (same signing key = same certificate) and pairing file.
    nonisolated static func importHandoffIfNeeded() {
        guard !isSetupMode else { return }
        let ud = UserDefaults.standard
        guard !ud.bool(forKey: "mirsa.handoff.done") else { return }
        let b = Bundle.main.bundleURL
        let fm = FileManager.default
        let j = b.appendingPathComponent(handoffName)
        if let d = try? Data(contentsOf: j),
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: String] {
            do { try Keychain.importAll(o) }
            catch { return } // Retry the handoff on next launch; never mark a failed credential commit complete.
        }
        let pf = b.appendingPathComponent(handoffPairingName)
        if fm.fileExists(atPath: pf.path) {
            let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let dest = docs.appendingPathComponent("aircard_pairing.plist")
            if !fm.fileExists(atPath: dest.path) { try? fm.copyItem(at: pf, to: dest) }
        }
        ud.set(true, forKey: "mirsa.handoff.done")
    }
    @Published var launchCandidate: ManagedApp? = nil

    @Published var realLimit: Int = {
        let v = UserDefaults.standard.integer(forKey: "apps.realLimit"); return v > 0 ? v : 3
    }() { didSet { UserDefaults.standard.set(realLimit, forKey: "apps.realLimit") } }
    @Published var autoRefresh: Bool = UserDefaults.standard.object(forKey: "apps.autoRefresh") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoRefresh, forKey: "apps.autoRefresh") }
    }
    @Published var anisetteURL: String = UserDefaults.standard.string(forKey: "apps.anisetteURL") ?? "" {
        didSet { UserDefaults.standard.set(anisetteURL, forKey: "apps.anisetteURL") }
    }

    // MARK: Paths

    static let hostSandboxRoot = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).resolvingSymlinksInPath().standardizedFileURL

    static let root: URL = {
        _ = hostSandboxRoot
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AirCardApps", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        var u = base
        var rv = URLResourceValues(); rv.isExcludedFromBackup = true
        try? u.setResourceValues(rv)
        return base
    }()
    static var originals: URL { dir("Originals") }
    static var containerApps: URL { dir("Container/Applications") }
    static var containerData: URL { dir("Container/Data") }
    static var icons: URL { dir("Icons") }
    private static func dir(_ p: String) -> URL {
        let u = root.appendingPathComponent(p, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    private var dbURL: URL { Self.root.appendingPathComponent("apps.json") }

    /// iOS caches a file's code signature by inode, so a binary re-signed in
    /// place can keep failing with "code signature invalid". Copying the bundle
    /// gives every file a new inode.
    static func freshInodes(_ dir: URL) {
        let fm = FileManager.default
        let tmp = dir.deletingLastPathComponent().appendingPathComponent(".fresh-\(UUID().uuidString)", isDirectory: true)
        guard (try? fm.copyItem(at: dir, to: tmp)) != nil else { return }
        try? fm.removeItem(at: dir)
        if (try? fm.moveItem(at: tmp, to: dir)) == nil { try? fm.removeItem(at: tmp) }
    }

    /// Removes folders a failed launch nested inside a guest's data folder.
    static func cleanNestedLeftovers() {
        // Deliberately disabled. A nested folder may be user data or an aliased
        // host/guest tree. Startup must never automatically delete either.
    }

    static func appDir(_ id: String) -> URL { containerApps.appendingPathComponent("\(id).app", isDirectory: true) }
    static func dataDir(_ id: String) -> URL { containerData.appendingPathComponent(id, isDirectory: true) }
    static func originalIPA(_ id: String) -> URL { originals.appendingPathComponent("\(id).ipa") }
    static func iconURL(_ id: String) -> URL { icons.appendingPathComponent("\(id).png") }

    // MARK: Lifecycle

    private init() {
        restoreSavedDeveloperIdentity()
        var recoveredPublications: [(URL, ManagedApp)] = []
        var recoveryRecords: [ManagedApp]?
        do {
            let journals = try Self.publicationJournals()
            // A journal must never turn a missing/unreadable/corrupt database into
            // a new database containing only the recovered guest.
            if !journals.isEmpty {
                recoveryRecords = try JSONDecoder().decode([ManagedApp].self, from: Data(contentsOf: dbURL))
            }
            for journal in journals {
                recoveredPublications.append((journal, try Self.recoverPublication(journal)))
            }
        } catch {
            containerRecoveryFailure = error.localizedDescription
        }
        var stageStart = Date()
        if containerRecoveryFailure == nil { Self.cleanNestedLeftovers() }
        NSLog("[mirsa-session] stage=init-cleanup milliseconds=%.0f",
              Date().timeIntervalSince(stageStart) * 1000)
        stageStart = Date()
        SideloadService.configure()
        NSLog("[mirsa-session] stage=init-storage milliseconds=%.0f",
              Date().timeIntervalSince(stageStart) * 1000)
        PromptBridge.shared.present = { [weak self] p in self?.prompt = p }
        stageStart = Date()
        load()
        if let recoveryRecords { apps = recoveryRecords }
        for (journal, previous) in recoveredPublications {
            do {
                try persistPublicationRecord(previous)
                try Self.removePublicationJournal(journal)
                Self.cleanupPublicationStages(journal: journal, appID: previous.id)
            } catch { containerRecoveryFailure = error.localizedDescription }
        }
        NSLog("[mirsa-session] stage=init-load milliseconds=%.0f",
              Date().timeIntervalSince(stageStart) * 1000)
        // Signing scheme v2: guests are signed under Mirsa's own bundle id.
        if containerRecoveryFailure == nil,
           UserDefaults.standard.integer(forKey: "container.signRev") < 2 {
            for var a in apps where a.location == .container { a.signedSerial = nil; upsert(a) }
            UserDefaults.standard.set(2, forKey: "container.signRev")
        }
        NotificationCenter.default.addObserver(forName: Notification.Name("MirsaStorageDeletedContainers"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reloadAppsFromDisk() }
        }
    }

    private func reloadAppsFromDisk() {
        guard let d = try? Data(contentsOf: dbURL),
              let a = try? JSONDecoder().decode([ManagedApp].self, from: d) else { return }
        apps = a
    }

    private func load() {
        let ud = UserDefaults.standard
        let hadInterruptedInstall = ud.string(forKey: "mirsa.install.stage") != nil
        let completedUpdate = InstallErrorText.completedSelfUpdate(
            expected: ud.string(forKey: "mirsa.install.selfTargetBuild"),
            previous: ud.string(forKey: "mirsa.install.selfPreviousBuild"),
            current: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")
        ud.removeObject(forKey: "mirsa.install.selfTargetBuild")
        ud.removeObject(forKey: "mirsa.install.selfPreviousBuild")
        // Disarm removed temporary Notes probe UI flag using host prefs.
        ud.removeObject(forKey: "mirsa.notesProbe.nextGuestID")
        legacyInstallDiagnostics = MirsaDiagnosticPrivacy.migrateInstallBreadcrumbs(ud)
        // Self-renewal keeps the same build number, so its receipt is the
        // installed profile (new UUID, later expiry), checked once here.
        let renewal = MirsaSelfRenewReceipt.consume(currentExpiry: ownExpiry)
        var renewed = false
        switch renewal {
        case .renewed(let until):
            renewed = true
            toast = tr5("Mirsa renewed until ", "مرسى تجدّد لحد ", de: "Mirsa erneuert bis ",
                        ckb: "میرسا نوێکرایەوە تا ", kmr: "Mirsa hat nûkirin heta ")
                + until.formatted(date: .abbreviated, time: .omitted)
        case .notRenewed:
            error = tr5("Mirsa renewal did not complete. Mirsa still runs on its old signature; renew again with your local VPN tunnel on.",
                        "تجديد مرسى ما كمل. مرسى لسا شغال بالتوقيع القديم؛ جدّد مرة تانية ونفق VPN المحلي شغّال.",
                        de: "Die Erneuerung von Mirsa wurde nicht abgeschlossen. Mirsa läuft weiter mit der alten Signatur; mit aktivem lokalem VPN-Tunnel erneut erneuern.",
                        ckb: "نوێکردنەوەی میرسا تەواو نەبوو. میرسا هێشتا بە واژۆی کۆن کار دەکات؛ بە تونێلی VPNی ناوخۆیی چالاک دووبارە نوێی بکەرەوە.",
                        kmr: "Nûkirina Mirsa temam nebû. Mirsa hîn bi îmzeya kevn dixebite; bi tunela VPN ya herêmî vekirî dîsa nû bike.")
        case .none: break
        }
        if hadInterruptedInstall && !completedUpdate && !renewed {
            // Status is useful to everyone; old technical install logs are owner-only.
            error = InstallErrorText.interrupted(arabic: L.isArabic)
        }
        guard let d = try? Data(contentsOf: dbURL),
              let a = try? JSONDecoder().decode([ManagedApp].self, from: d) else { return }
        apps = a
    }

    private func save() {
        if let d = try? JSONEncoder().encode(apps) { try? d.write(to: dbURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
    }

    var containerApps: [ManagedApp] { apps.filter { $0.location == .container }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending } }
    var realApps: [ManagedApp] { apps.filter { $0.location == .real }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending } }

    /// Real-app slots used, counting AirCard itself.
    var slotsUsed: Int { 1 + realApps.count }
    var slotsLeft: Int { max(0, realLimit - slotsUsed) }

    var hasSavedLogin: Bool {
        (try? Keychain.readLogin()) != nil ||
        (MirsaTokenHandoff.enabled && MirsaTokenHandoff.shared.hasCheckedPersistedSession)
    }

    // MARK: Network precondition (reuses the Pairing tab's VPN check)

    func networkReady(_ vm: AppViewModel?) -> Bool {
        let ip = vm?.deviceIP ?? "10.7.0.1"
        let s = NetworkStatus.summarize(deviceIP: ip)
        let hasPairing = FileManager.default.fileExists(atPath: PairingController.pairingFilePath())
        vm?.syncTargetHostsToRust()
        return DeviceConnectionPolicy.mayAttempt(tunnelRoute: s.vpn, hasPairing: hasPairing)
    }

    /// Full Apple ID installs need Wi-Fi; installed-self profile renewal does not.
    /// Route/pairing is only a prerequisite. Rust still authenticates the tunnel
    /// and validates the identity and profiles before any misagent operation.
    /// Import, editing, library and certificate OTA never call this.
    func realAppNetworkReady(_ vm: AppViewModel?, selfUpdate: Bool = false,
                             profileOnlySelfRenewal: Bool = false) async -> Bool {
        vpnRetry = nil
        if !profileOnlySelfRenewal {
            let path = await WiFiPathMonitor.shared.resolve()
            switch WiFiPathPolicy.verdict(path: path) {
            case .allow: break
            case .needWiFi:
                fail(selfUpdate
                     ? tr5("Updating needs Wi-Fi, not mobile data. Connect to Wi-Fi, keep your local VPN tunnel on, then try again.",
                           "التحديث بدو واي فاي مو بيانات الموبايل. وصّل على الواي فاي وخلّي نفق VPN المحلي شغّال وجرّب مرة تانية.",
                           de: "Updates benötigen WLAN statt Mobilfunk. Mit WLAN verbinden, den lokalen VPN-Tunnel eingeschaltet lassen und erneut versuchen.",
                           ckb: "نوێکردنەوە پێویستی بە وایفایە، نە داتای مۆبایل. بە وایفای پەیوەست بە و تونێلی VPNی ناوخۆیی چالاک بهێڵەوە و دووبارە هەوڵ بدە.",
                           kmr: "Ji bo nûkirinê Wi-Fi pêwîst e, ne daneyên mobîl. Bi Wi-Fi ve girê bide, tunela VPN ya herêmî vekirî bihêle û dîsa biceribîne.")
                     : tr5("Real app installation needs Wi-Fi, not mobile data. Connect to Wi-Fi, keep your local VPN tunnel on, then try again.",
                           "التثبيت الحقيقي بدو واي فاي مو بيانات الموبايل. وصّل على الواي فاي وخلّي نفق VPN المحلي شغّال وجرّب مرة تانية.",
                           de: "Die App-Installation benötigt WLAN statt Mobilfunk. Mit WLAN verbinden, den lokalen VPN-Tunnel eingeschaltet lassen und erneut versuchen.",
                           ckb: "دامەزراندنی ڕاستەقینەی ئەپ پێویستی بە وایفایە، نە داتای مۆبایل. بە وایفای پەیوەست بە و تونێلی VPNی ناوخۆیی چالاک بهێڵەوە و دووبارە هەوڵ بدە.",
                           kmr: "Ji bo sazkirina rastîn a sepanê Wi-Fi pêwîst e, ne daneyên mobîl. Bi Wi-Fi ve girê bide, tunela VPN ya herêmî vekirî bihêle û dîsa biceribîne."),
                     offersSettings: true)
                return false
            case .undetermined:
                fail(tr5("Could not confirm your connection yet. Wait a moment and try again.",
                         "ما قدرت أتأكد من الاتصال هلأ. استنى شوي وجرّب مرة تانية.",
                         de: "Die Verbindung konnte noch nicht bestätigt werden. Kurz warten und erneut versuchen.",
                         ckb: "هێشتا نەکرا پەیوەندییەکەت پشتڕاست بکرێتەوە. کەمێک چاوەڕێ بکە و دووبارە هەوڵ بدە.",
                         kmr: "Girêdana te hîn nehat piştrastkirin. Hinekî bisekine û dîsa biceribîne."), offersSettings: false)
                return false
            }
        }
        guard networkReady(vm) else {
            fail(profileOnlySelfRenewal
                 ? tr5("Renewal needs an active local VPN tunnel and a pairing file. Enable the tunnel and check pairing, then try again.",
                       "التجديد بدو نفق VPN محلي شغّال وملف اقتران. فعّل النفق وتأكد من الاقتران وجرّب مرة تانية.",
                       de: "Die Erneuerung benötigt einen aktiven lokalen VPN-Tunnel und eine Kopplungsdatei. Tunnel aktivieren, Kopplung prüfen und erneut versuchen.",
                       ckb: "نوێکردنەوە پێویستی بە تونێلی VPNی ناوخۆیی چالاک و فایلی هاوتاکردن هەیە. تونێلەکە چالاک بکە و هاوتاکردن بپشکنە و دووبارە هەوڵ بدە.",
                       kmr: "Ji bo nûkirinê tunela VPN ya herêmî ya çalak û pelê cotkirinê pêwîst in. Tunelê çalak bike, cotkirinê kontrol bike û dîsa biceribîne.")
                 : tr5("Installation needs an active local VPN tunnel and a pairing file. Enable the tunnel and check pairing, then try again.",
                       "التثبيت بدو نفق VPN محلي شغّال وملف اقتران. فعّل النفق وتأكد من الاقتران وجرّب مرة تانية.",
                       de: "Die Installation benötigt einen aktiven lokalen VPN-Tunnel und eine Kopplungsdatei. Tunnel aktivieren, Kopplung prüfen und erneut versuchen.",
                       ckb: "دامەزراندن پێویستی بە تونێلی VPNی ناوخۆیی چالاک و فایلی هاوتاکردن هەیە. تونێلەکە چالاک بکە و هاوتاکردن بپشکنە و دووبارە هەوڵ بدە.",
                       kmr: "Ji bo sazkirinê tunela VPN ya herêmî ya çalak û pelê cotkirinê pêwîst in. Tunelê çalak bike, cotkirinê kontrol bike û dîsa biceribîne."),
                 offersSettings: false)
            // Keep the existing app-specific recovery callback and URL scheme.
            errorOffersLocalDevVPN = true
            return false
        }
        return true
    }

    static func busyMessage() -> String {
        tr("Another install is still running. Wait for it to finish, then try again.",
           "في عملية تثبيت لسا شغّالة. استنى تخلص وجرّب مرة تانية.")
    }

    /// Apple ID install failures end with what to do next, in the app language.
    static func withNextStep(_ message: String) -> String {
        let step = InstallErrorText.nextStep(for: message, arabic: L.isArabic, languageCode: L.lang.rawValue)
        return message.contains(step) ? message : message + "\n\n" + step
    }

    private func fail(_ message: String, offersSettings: Bool) {
        errorOffersSettings = offersSettings
        error = message
    }

    /// Registered by LocalDevVPN's upstream CFBundleURLSchemes.
    /// https://github.com/jkcoxson/LocalDevVPN/blob/main/LocalDevVPN/Info.plist
    private final class VPNRetrySource {
        let directory: URL
        let app: URL
        init(source: URL) throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("vpn-retry-" + UUID().uuidString)
            app = directory.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            do { try FileManager.default.copyItem(at: source, to: app) }
            catch { try? FileManager.default.removeItem(at: directory); throw error }
        }
        deinit { try? FileManager.default.removeItem(at: directory) }
    }
    private var vpnRetry: (() async -> Void)?
    private var awaitingVPNReturn = false
    private var resumingVPN = false

    func resumeAfterLocalDevVPN(vm: AppViewModel) async {
        guard awaitingVPNReturn, !resumingVPN else { return }
        resumingVPN = true
        defer { resumingVPN = false; awaitingVPNReturn = false }
        for _ in 0..<12 {
            if Task.isCancelled { return }
            if networkReady(vm), busy == nil {
                let retry = vpnRetry
                vpnRetry = nil
                error = nil
                await retry?()
                return
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        // Keep the recoverable alert and retry action if the VPN or pairing is still unavailable.
        errorOffersLocalDevVPN = true
        error = tr5("LocalDevVPN or pairing is still unavailable. Check both and try again.", "لسا LocalDevVPN أو ملف الاقتران مو جاهز. تأكد من الاتنين وجرّب مرة تانية.", de: "LocalDevVPN oder die Kopplung ist noch nicht bereit. Prüfe beides und versuche es erneut.", ckb: "LocalDevVPN یان پەیوەستکردن هێشتا ئامادە نییە. هەردووکیان بپشکنە و دووبارە هەوڵ بدە.", kmr: "LocalDevVPN an cotkirin hîn ne amade ye. Her duyan kontrol bike û dîsa biceribîne.")
    }

    static func openLocalDevVPN() {
        shared.awaitingVPNReturn = true
        // Never send a main-app retry to the shared legacy scheme: iOS may
        // launch Setup instead, losing the in-memory pending update closure.
        let appURL = LocalDevVPNRoute.enableURL(isSetup: isSetupMode,
            mainInstalled: isSetupMode && UIApplication.shared.canOpenURL(LocalDevVPNRoute.mainURL))
        guard let storeURL = URL(string: "https://apps.apple.com/us/app/localdevvpn/id6755608044") else { return }
        guard UIApplication.shared.canOpenURL(appURL) else {
            UIApplication.shared.open(storeURL)
            return
        }
        UIApplication.shared.open(appURL, options: [:]) { opened in
            if !opened {
                DispatchQueue.main.async { UIApplication.shared.open(storeURL) }
            }
        }
    }

    static func openWiFiSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    // MARK: Account

    func signIn(email: String, password: String) async {
        guard containerOperationsAllowed(), !pendingInstallInProgress,
              containerReplacementInFlight == nil, pending?.replacingContainerID == nil,
              deletingApps.isEmpty else {
            if error == nil { error = "Finish container recovery or the active editor/install/delete operation first." }
            return
        }
        accountGeneration = UUID()
        importedTokenGeneration = nil
        MirsaTokenHandoff.shared.backgrounded()
        let generation = accountGeneration
        account = nil
        savedDeveloperEmail = nil
        if busy == nil || loginBusyOwner != nil {
            busy = L.t("login.button")
            loginBusyOwner = generation
        }
        defer { releaseLoginBusy(generation) }
        do {
            let activationLease = try SideloadService.beginAccountOperation()
            let tokenJSON = try await Task.detached {
                _ = try SideloadService.login(email: email, password: password, activationLease: activationLease)
                return try SideloadService.exportDeveloperSession(activationLease: activationLease)
            }.value
            guard generation == accountGeneration else { return }
            // No new lease, no await, and no diagnostic exposure of the secret export.
            do {
                try MirsaTokenHandoff.shared.persistOwnDeveloperSession(tokenJSON)
            } catch {
                throw SideloadError.message("Developer session save failed [MSX20]")
            }
            do {
                try Keychain.writeLogin(email: email, password: password)
            } catch {
                throw SideloadError.message("Developer session save failed [MSX21]")
            }
            restoreSavedDeveloperIdentity()
            await refreshAccount()
            scheduleBackgroundRefresh()
        } catch {
            guard generation == accountGeneration else { return }
            restoreSavedDeveloperIdentity()
            self.error = error.localizedDescription
        }
    }

    /// Re-establish the session from Keychain without UI (launch / background).
    @discardableResult
    func ensureSession() async -> Bool {
        let generation = accountGeneration
        // Status checks must not invalidate a restore already validating remotely.
        let statusStart = Date()
        let loggedIn = await Task.detached { SideloadService.isLoggedIn }.value
        NSLog("[mirsa-session] stage=session-lock milliseconds=%.0f",
              Date().timeIntervalSince(statusStart) * 1000)
        guard generation == accountGeneration else { return false }
        if loggedIn { return true }
        if MirsaTokenHandoff.shared.hasPersistedTokenState {
            if await MirsaTokenHandoff.shared.restoreForEnsureSession() {
                return generation == accountGeneration
            }
            guard generation == accountGeneration else { return false }
            error = MirsaTokenHandoff.shared.restoreError ??
                MirsaTokenHandoff.shared.text("تعذّر التحقق من الجلسة المحفوظة. حاول مجددًا.",
                                              "Could not verify the saved session. Try again.")
            return false
        }
        // Legacy credentials remain untouched, but a status/renewal check never replays a password.
        // Pre-snapshot installations need one explicit user-initiated native sign-in.
        error = L.t("err.notSignedIn")
        return false
    }

    func refreshAccount() async {
        let generation = accountGeneration
        if MirsaTokenHandoff.enabled, MirsaTokenHandoff.shared.hasPersistedTokenState,
           (importedTokenGeneration == generation || !SideloadService.isLoggedIn) {
            guard await ensureSession(), generation == accountGeneration else { return }
            do {
                let object = try await Task.detached { try SideloadService.accountInfo() }.value
                guard generation == accountGeneration else { return }
                applyValidatedDeveloperSession(object, generation: generation)
            } catch {
                guard generation == accountGeneration else { return }
                self.error = error.localizedDescription
            }
            return
        }
        guard let email = (try? Keychain.readLogin())?.email else { return }
        guard await ensureSession(), ownsAccountRequest(generation, email: email) else { return }
        do {
            let start = Date()
            let o = try await Task.detached { try SideloadService.accountInfo() }.value
            NSLog("[mirsa-session] stage=account-info milliseconds=%.0f",
                  Date().timeIntervalSince(start) * 1000)
            guard ownsAccountRequest(generation, email: email),
                  let remoteEmail = o["email"] as? String,
                  Self.canonicalDeveloperEmail(remoteEmail) == Self.canonicalDeveloperEmail(email) else { return }
            var a = AccountState()
            a.email = o["email"] as? String ?? ""
            a.teamName = o["team_name"] as? String ?? ""
            a.teamID = o["team_id"] as? String ?? ""
            a.certSerial = o["cert_serial"] as? String ?? ""
            if let cs = o["cert_status"] as? [String: Any] {
                if let e = cs["error"] as? String { a.certStatus = "unknown (\(e))" }
                else {
                    let active = cs["active"] as? Bool ?? false
                    let list = (cs["on_account"] as? [String] ?? []).joined(separator: ", ")
                    a.certStatus = (active ? "ACTIVE" : "REVOKED / not on account") + " · on account: " + (list.isEmpty ? "none" : list)
                }
            }
            if let t = o["cert_expires"] as? Double { a.certExpires = Date(timeIntervalSince1970: t) }
            a.appIDsAvailable = o["app_ids_available"] as? Int
            a.appIDsMax = o["app_ids_max"] as? Int
            account = a
            savedDeveloperEmail = email
            if o["certificate_loaded"] as? Bool != false {
                needsRepair = !Self.isSetupMode && containerCertMismatch
            }
        } catch {
            guard ownsAccountRequest(generation, email: email) else { return }
            self.error = error.localizedDescription
        }
    }

    func signOut() {
        guard containerOperationsAllowed(), !pendingInstallInProgress,
              containerReplacementInFlight == nil, pending?.replacingContainerID == nil,
              deletingApps.isEmpty else {
            if error == nil { error = "Finish container recovery or the active editor/install/delete operation first." }
            return
        }
        let activationLease: UInt64
        do { activationLease = try SideloadService.beginAccountOperation() }
        catch { self.error = error.localizedDescription; return }
        accountGeneration = UUID()
        importedTokenGeneration = nil
        MirsaTokenHandoff.shared.backgrounded()
        // A checked failure must not leave an imported session ready to silently sign back in.
        if MirsaTokenHandoff.enabled {
            do { try MirsaTokenHandoff.shared.clearImportedSession() }
            catch { self.error = L.t("err.notSignedIn"); return }
        }
        if let owner = loginBusyOwner { releaseLoginBusy(owner) }
        accountGeneration = UUID()
        savedDeveloperEmail = nil
        account = nil
        do { try SideloadService.logout(activationLease: activationLease) }
        catch { self.error = error.localizedDescription; return }
        Keychain.wipe()
    }

    /// Team ID of the certificate this copy of Mirsa is signed with (from its
    /// embedded provisioning profile). nil when there is no profile.
    lazy var ownTeamID: String? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let s = String(data: data, encoding: .isoLatin1),
              let a = s.range(of: "<?xml"), let b = s.range(of: "</plist>") else { return nil }
        let xml = String(s[a.lowerBound..<b.upperBound])
        guard let d = xml.data(using: .isoLatin1),
              let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any] else { return nil }
        return (p["TeamIdentifier"] as? [String])?.first
    }()

    /// Serial numbers (uppercase hex, no leading zeros) of the certificates the
    /// embedded provisioning profile allows.
    lazy var ownProfileCertSerials: [String] = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let s = String(data: data, encoding: .isoLatin1),
              let a = s.range(of: "<?xml"), let b = s.range(of: "</plist>") else { return [] }
        let xml = String(s[a.lowerBound..<b.upperBound])
        guard let d = xml.data(using: .isoLatin1),
              let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any],
              let certs = p["DeveloperCertificates"] as? [Data] else { return [] }
        return certs.compactMap { der in
            guard let c = SecCertificateCreateWithData(nil, der as CFData),
                  let sn = SecCertificateCopySerialNumberData(c, nil) as Data? else { return nil }
            let hex = sn.map { String(format: "%02X", $0) }.joined()
            let t = hex.drop(while: { $0 == "0" })
            return String(t)
        }
    }()

    /// Same team, but this Mirsa was signed with an older certificate than the
    /// one now used for Container apps (e.g. a new certificate was created after
    /// signing in on this copy). iOS then rejects the guest's signature.
    var containerCertMismatch: Bool {
        guard !containerTeamMismatch, let serial = account?.certSerial, !serial.isEmpty else { return false }
        let own = ownProfileCertSerials
        guard !own.isEmpty else { return false }
        let want = String(serial.uppercased().drop(while: { $0 == "0" }))
        return !own.contains(want)
    }

    /// Container apps can only load when this Mirsa is signed by the same team
    /// as the Apple ID that signs them (not an ESign/Feather certificate).
    var containerTeamMismatch: Bool {
        guard let own = ownTeamID, let acct = account?.teamID, !acct.isEmpty else { return false }
        return own != acct
    }

    /// Expiry of AirCard's own provisioning profile, when it has one.
    lazy var ownExpiry: Date? = {
        let embedded: Date? = {
            guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
                  let data = try? Data(contentsOf: url),
                  let s = String(data: data, encoding: .isoLatin1),
                  let a = s.range(of: "<?xml"), let b = s.range(of: "</plist>") else { return nil }
            let xml = String(s[a.lowerBound..<b.upperBound])
            guard let d = xml.data(using: .isoLatin1),
                  let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any] else { return nil }
            return p["ExpirationDate"] as? Date
        }()
        // misagent renewal leaves embedded.mobileprovision untouched. Keep only
        // a successful profile-install receipt scoped to this exact app build.
        if let receipt = UserDefaults.standard.dictionary(forKey: "mirsa.selfRenew.profileReceipt"),
           receipt["build"] as? String == Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
           receipt["bundle"] as? String == Bundle.main.bundleIdentifier,
           let expiry = receipt["expiry"] as? Double, expiry.isFinite, expiry > 0 {
            return max(embedded ?? .distantPast, Date(timeIntervalSince1970: expiry))
        }
        return embedded
    }()

    /// The date shown on the hero ring: soonest real-app expiry, else AirCard's own.
    var nextRenewal: Date? {
        let dates = apps.compactMap(\.expires) + [ownExpiry].compactMap { $0 }
        return dates.min()
    }

    // MARK: Import

    @Published var explicitIncomingInstall = false
    /// Tweaks a Mirsa AI «Inject» choice wants pre-checked in the next IPA editor. Consumed once.
    @Published var injectTweakIDs: Set<UUID>?

    /// Explicit Open-in Apple ID never consults the default installation mode.
    /// Suppress the generic pending-choice sheet while committing this choice.
    func installIncomingWithAppleID(from url: URL, vm: AppViewModel) async throws {
        guard busy == nil, pending == nil, !explicitIncomingInstall else {
            throw SideloadError.message(tr("Finish the current import first.", "خلّص الاستيراد الحالي أولاً."))
        }
        explicitIncomingInstall = true
        defer { explicitIncomingInstall = false }
        error = nil
        await importIPA(from: url)
        if pending != nil { await commitPending(to: .real, vm: vm) }
        if let message = error { error = nil; throw SideloadError.message(message) }
    }

    func importIPA(from url: URL) async {
        guard busy == nil, pending == nil, !pendingInstallInProgress else {
            error = "Finish the current import or installation first."
            return
        }
        let feedbackID = UUID()
        busy = L.t("busy.importing")
        MirsaInstallActivity.shared.setPhase(.preparing, title: url.deletingPathExtension().lastPathComponent)
        var prepared = false
        defer {
            busy = nil
            if !prepared { MirsaInstallActivity.shared.finish(success: false) }
        }
        let fm = FileManager.default

        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let work = try MirsaManagedTmp.begin("import")
            defer { if !prepared { MirsaManagedTmp.end(work) } }
            let ipa = work.appendingPathComponent("original.ipa")
            try fm.copyItem(at: url, to: ipa)
            let extractDir = work.appendingPathComponent("x", isDirectory: true)
            let app = try await Task.detached {
                try IPAEditorService.run("extract", input: ipa, output: extractDir)
                return try IPAEditorService.app(in: extractDir)
            }.value
            var info = try IPAEditorService.info(in: app)
            guard let bid = info["CFBundleIdentifier"] as? String, !bid.isEmpty else {
                throw SideloadError.message("The app is missing a valid bundle identifier.")
            }
            let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? bid
            let version = (info["CFBundleShortVersionString"] as? String) ?? "1.0"
            // Optional "translate to Arabic": inspects the downloaded contents; fail-open, original IPA kept for Downloads.
            let pristineIPA = work.appendingPathComponent("pristine.ipa")
            try? fm.copyItem(at: ipa, to: pristineIPA)
            // Import stays pristine. Translation is applied by the shared runtime signing/export pipeline, never static-only here.
            info = (try? IPAEditorService.info(in: app)) ?? info
            let modes = info["UIBackgroundModes"] as? [String] ?? []
            let plugins = app.appendingPathComponent("PlugIns")
            let hasExt = ((try? fm.contentsOfDirectory(atPath: plugins.path)) ?? []).contains { $0.hasSuffix(".appex") }
            let size = (try fm.attributesOfItem(atPath: ipa.path)[.size] as? NSNumber)?.int64Value ?? 0
            pending = PendingImport(id: UUID(), originalIPA: ipa, extractedApp: app, workDir: work, bundleID: bid,
                                    name: name, version: version, icon: Self.findIcon(in: app, info: info),
                                    wantsNotifications: modes.contains("remote-notification"),
                                    hasExtensions: hasExt, sizeBytes: size)
            // An «Inject» from Mirsa AI works on a temporary copy of an installed app's
            // saved IPA: it is never added to Downloads, and the work dir is removed
            // after install or cancel like any pending import.
            if injectTweakIDs == nil, !url.standardizedFileURL.path.hasPrefix(DownloadsLibrary.root.standardizedFileURL.path + "/") {
                DownloadsLibrary.shared.add(ipa: fm.fileExists(atPath: pristineIPA.path) ? pristineIPA : ipa, bundleID: bid, name: name, version: version, size: size, icon: pending?.icon)
            }
            prepared = true
            MirsaInstallActivity.shared.setPhase(.ready, title: name)
        } catch {
            self.error = error.localizedDescription
            MirsaCompletionFeedback.shared.finish(operationID: feedbackID, outcome: MirsaCompletionFeedback.outcome(for: error))
        }
    }

    private var containerReplacementInFlight: String?

    private static func containerIsLoadedOrLaunching(_ id: String) -> Bool {
        let app = appDir(id).standardizedFileURL.resolvingSymlinksInPath().path
        if let requested = UserDefaults.standard.string(forKey: "aircard.guest.bundlePath"),
           URL(fileURLWithPath: requested).standardizedFileURL.resolvingSymlinksInPath().path == app {
            return true
        }
        // Container guests are loaded in this process, not an independent app process.
        for index in 0..<_dyld_image_count() {
            guard let name = _dyld_get_image_name(index) else { continue }
            let path = URL(fileURLWithPath: String(cString: name)).standardizedFileURL.resolvingSymlinksInPath().path
            if path.hasPrefix(app + "/") { return true }
        }
        return false
    }

    /// Opens a private copy of the saved source, never the live app or guest data.
    func openContainerResignEditor(_ app: ManagedApp) async {
        guard containerOperationsAllowed() else { return }
        guard busy == nil, pending == nil,
              apps.contains(where: { $0.id == app.id && $0.location == .container }) else { return }
        guard !Self.containerIsLoadedOrLaunching(app.id) else {
            error = "Close the guest app before editing its container."
            return
        }
        containerReplacementInFlight = app.id
        busy = L.t("busy.importing")
        defer { busy = nil; containerReplacementInFlight = nil }
        var prepared = false
        do {
            let dataIdentity = try Self.containerDataIdentity(app.id)
            let work = try MirsaManagedTmp.begin("container-editor")
            defer { if !prepared { MirsaManagedTmp.end(work) } }
            let ipa = work.appendingPathComponent("original.ipa")
            try FileManager.default.copyItem(at: Self.originalIPA(app.id), to: ipa)
            let extract = work.appendingPathComponent("x", isDirectory: true)
            let extracted = try await Task.detached {
                try IPAEditorService.run("extract", input: ipa, output: extract)
                return try IPAEditorService.app(in: extract)
            }.value
            let info = try IPAEditorService.info(in: extracted)
            guard info["CFBundleIdentifier"] as? String == app.id else {
                throw SideloadError.message("The saved IPA does not match this container.")
            }
            guard try Self.containerDataIdentity(app.id) == dataIdentity else {
                throw SideloadError.message("The guest data directory changed while opening the editor.")
            }
            pending = PendingImport(id: UUID(), originalIPA: ipa, extractedApp: extracted,
                workDir: work, bundleID: app.id, name: app.name, version: app.version,
                icon: Self.findIcon(in: extracted, info: info),
                wantsNotifications: app.wantsNotifications, hasExtensions: app.hasExtensions,
                sizeBytes: app.sizeBytes, sourceBundleID: app.id, replacingContainerID: app.id,
                replacementDataIdentity: dataIdentity)
            prepared = true
            MirsaInstallActivity.shared.setPhase(.ready, title: app.name)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Transactional editor. PendingImport is replaced only after the changed
    /// Payload *and* the saved refresh IPA are ready.
    func editPending(_ options: IPAEditOptions, libraries: [URL]) async throws {
        guard let p = pending, busy == nil else { throw SideloadError.message("No editable IPA is ready.") }
        if let replacement = p.replacingContainerID,
           options.bundleID.trimmingCharacters(in: .whitespacesAndNewlines) != replacement {
            throw SideloadError.message("Keep the existing bundle identifier to preserve this container.")
        }
        busy = tr("Preparing edits", "عم نجهز التعديلات")
        MirsaInstallActivity.shared.setPhase(.preparing, title: p.name)
        defer { busy = nil }
        do {
            let edited = try await Task.detached { try IPAEditorService.prepare(p, options: options, libraries: libraries) }.value
            guard pending?.id == p.id else {
                try? FileManager.default.removeItem(at: edited.stage)
                try? FileManager.default.removeItem(at: edited.ipa)
                throw SideloadError.message("The import was cancelled.")
            }
            pending = PendingImport(id: p.id, originalIPA: edited.ipa, extractedApp: edited.app,
                                    workDir: p.workDir, bundleID: options.bundleID.trimmingCharacters(in: .whitespacesAndNewlines),
                                    name: options.displayName.trimmingCharacters(in: .whitespacesAndNewlines),
                                    version: options.version.trimmingCharacters(in: .whitespacesAndNewlines),
                                    icon: Self.findIcon(in: edited.app, info: edited.info),
                                    wantsNotifications: p.wantsNotifications, hasExtensions: p.hasExtensions,
                                    sizeBytes: edited.size, editOptions: options, sourceBundleID: p.sourceBundleID ?? p.bundleID,
                                    replacingContainerID: p.replacingContainerID,
                                    replacementDataIdentity: p.replacementDataIdentity)
            // x/ remains the immutable baseline for future editor sessions.
            if p.extractedApp.deletingLastPathComponent().lastPathComponent == "Payload" {
                let oldStage = p.extractedApp.deletingLastPathComponent().deletingLastPathComponent()
                if oldStage.lastPathComponent.hasPrefix("edit-") { try? FileManager.default.removeItem(at: oldStage) }
            }
            if p.originalIPA.lastPathComponent.hasPrefix("edited-") { try? FileManager.default.removeItem(at: p.originalIPA) }
            MirsaInstallActivity.shared.setPhase(.ready, title: options.displayName)
        } catch {
            MirsaInstallActivity.shared.setPhase(.ready, title: p.name)
            throw error
        }
    }

    static func findIcon(in app: URL, info: [String: Any]) -> UIImage? {
        var names: [String] = []
        if let icons = info["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any] {
            names += primary["CFBundleIconFiles"] as? [String] ?? []
            if let n = primary["CFBundleIconName"] as? String { names.append(n) }
        }
        names += info["CFBundleIconFiles"] as? [String] ?? []
        if let n = info["CFBundleIconFile"] as? String { names.append(n) }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: app.path)) ?? []
        var best: (UIImage, CGFloat)?
        for base in names.reversed() + ["AppIcon"] {
            for f in files where f.hasPrefix(base) && f.hasSuffix(".png") {
                // iOS decodes Xcode's CgBI-optimised PNGs natively.
                if let img = UIImage(contentsOfFile: app.appendingPathComponent(f).path) {
                    let w = img.size.width * img.scale
                    if best == nil || w > best!.1 { best = (img, w) }
                }
            }
        }
        return best?.0
    }

    func cancelPending() {
        guard busy == nil else { return }
        injectTweakIDs = nil
        containerInstallConflict = nil
        guard let p = pending else { return }
        AutoUpdateSoundHandoff.discard(pendingID: p.id)
        MirsaInstallActivity.shared.cancel()
        MirsaManagedTmp.end(p.workDir)
        pending = nil
    }

    /// This is the only conflict-choice entry point. Merely detecting a conflict
    /// does not publish an IPA, sign anything, or alter an existing guest.
    @discardableResult
    func resolveContainerInstallConflict(_ choice: ContainerInstallConflictChoice, vm: AppViewModel?) async -> Bool {
        guard !pendingInstallInProgress, busy == nil else {
            error = "An installation is already in progress."
            return false
        }
        guard let conflict = containerInstallConflict, let p = pending,
              p.id == conflict.id, p.bundleID == conflict.existingID else {
            error = "The installation choice expired. Open the IPA again."
            return false
        }
        if case .cancel = choice {
            containerInstallConflict = nil
            pendingInstallMessage = "Installation cancelled. No existing app or data was changed."
            lastPendingInstallSucceeded = nil
            return false
        }
        do {
            switch choice {
            case .replaceKeepingData:
                guard conflict.canReplaceKeepingData, let baseline = conflict.dataIdentity,
                      try Self.containerDataIdentity(conflict.existingID) == baseline else {
                    throw SideloadError.message("The original guest data directory changed. Open the installation choice again.")
                }
                var replacement = p
                replacement.replacingContainerID = conflict.existingID
                replacement.replacementDataIdentity = baseline
                pending = replacement
            case .newIsolated:
                // Reuse the editor's tested identity rewrite on private staging only.
                var options = p.editOptions ?? IPAEditOptions(displayName: p.name, version: p.version, bundleID: p.bundleID)
                var newID: String
                repeat {
                    newID = p.bundleID + ".copy" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
                } while apps.contains(where: { $0.id == newID }) ||
                    FileManager.default.fileExists(atPath: Self.appDir(newID).path) ||
                    FileManager.default.fileExists(atPath: Self.dataDir(newID).path) ||
                    FileManager.default.fileExists(atPath: Self.originalIPA(newID).path)
                options.bundleID = newID
                let libraries = try IPATweakLibrary.shared.urls(for: options.tweakIDs)
                try await editPending(options, libraries: libraries)
            case .cancel: return false
            }
            containerInstallConflict = nil
            return await commitPending(to: .container, vm: vm)
        } catch {
            self.error = error.localizedDescription
            pendingInstallMessage = self.error
            lastPendingInstallSucceeded = false
            return false
        }
    }

    /// Finish the import into the chosen location.
    @discardableResult
    func commitPending(to location: AppLocation, vm: AppViewModel?) async -> Bool {
        guard !pendingInstallInProgress, busy == nil else {
            error = "An installation is already in progress. Wait for it to finish."
            return false
        }
        guard let p = pending else {
            error = "No IPA is ready to install. Open the signed file again."
            pendingInstallMessage = error
            lastPendingInstallSucceeded = false
            return false
        }
        guard FileManager.default.fileExists(atPath: p.originalIPA.path),
              FileManager.default.fileExists(atPath: p.extractedApp.path) else {
            errorOffersReimport = true
            error = "The prepared IPA or extracted app is missing. Open the signed file again."
            pendingInstallMessage = error
            lastPendingInstallSucceeded = false
            return false
        }
        if location == .container, p.replacingContainerID == nil {
            let existing = apps.first(where: { $0.id == p.bundleID && $0.location == .container })
            let fm = FileManager.default
            if existing != nil || fm.fileExists(atPath: Self.appDir(p.bundleID).path) ||
                fm.fileExists(atPath: Self.dataDir(p.bundleID).path) {
                let baseline = try? Self.containerDataIdentity(p.bundleID)
                containerInstallConflict = ContainerInstallConflict(id: p.id, existingID: p.bundleID,
                    incomingName: p.name,
                    canReplaceKeepingData: existing != nil && baseline != nil &&
                        fm.fileExists(atPath: Self.appDir(p.bundleID).path),
                    dataIdentity: baseline)
                pendingInstallMessage = "Choose whether to keep the existing guest data or create a separate copy."
                lastPendingInstallSucceeded = nil
                return false
            }
        }
        if location == .container || p.replacingContainerID != nil {
            guard containerOperationsAllowed() else { return false }
        }
        // Reject a mismatched caller before consuming the pending editor or its files.
        if p.replacingContainerID != nil, location != .container {
            error = "An existing container must remain in its current location."
            return false
        }
        error = nil
        pendingInstallInProgress = true
        pendingInstallMessage = "Preparing installation of " + p.name
        lastPendingInstallSucceeded = nil
        var completed = false
        defer {
            pendingInstallInProgress = false
            lastPendingInstallSucceeded = completed
            if completed { pendingInstallMessage = "Installation completed: " + p.name }
            else {
                if error == nil { error = "Installation did not complete. Try again." }
                pendingInstallMessage = error
            }
        }
        containerInstallConflict = nil
        let sounds = AutoUpdateSoundHandoff.take(pendingID: p.id)
        pending = nil
        let fm = FileManager.default
        defer { MirsaManagedTmp.end(p.workDir) }

        if p.replacingContainerID != nil {
            let success = await commitContainerReplacement(p)
            completed = success
            if success {
                _ = AutoUpdateRecipeCapture.capture(originalBundleID: p.sourceBundleID ?? p.bundleID,
                    installedBundleID: p.bundleID, options: p.editOptions,
                    version: p.version, sounds: sounds, location: .container)
            }
            return success
        }

        // Keep the original IPA: needed for refresh and for moving between locations.
        let orig = Self.originalIPA(p.bundleID)
        let publication = orig.deletingLastPathComponent().appendingPathComponent(".original-\(UUID().uuidString).ipa")
        defer { try? fm.removeItem(at: publication) }
        do {
            guard fm.fileExists(atPath: p.originalIPA.path) else {
                errorOffersReimport = true
                throw SideloadError.message("MIRSA_SOURCE_IPA_MISSING")
            }
            try fm.copyItem(at: p.originalIPA, to: publication)
            // Same-directory POSIX rename is atomic and preserves open readers.
            guard rename(publication.path, orig.path) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        } catch {
            self.error = error.localizedDescription
            MirsaInstallActivity.shared.finish(success: false)
            MirsaCompletionFeedback.shared.finish(operationID: p.id, outcome: MirsaCompletionFeedback.outcome(for: error))
            return false
        }
        if let icon = p.icon, let png = icon.pngData() { try? png.write(to: Self.iconURL(p.bundleID)) }

        var app = apps.first(where: { $0.id == p.bundleID }) ?? ManagedApp(
            id: p.bundleID, name: p.name, version: p.version, sizeBytes: p.sizeBytes,
            location: location, installedBundleID: nil, expires: nil, signedSerial: nil,
            wantsNotifications: p.wantsNotifications, hasExtensions: p.hasExtensions, addedAt: Date())
        if location == .container, apps.contains(where: { $0.id == p.bundleID && $0.location == .container }) {
            await backupData(app, quiet: true)
        }
        app.name = p.name; app.version = p.version; app.sizeBytes = p.sizeBytes
        app.wantsNotifications = p.wantsNotifications; app.hasExtensions = p.hasExtensions

        let success: Bool
        switch location {
        case .container:
            success = await installToContainer(&app, extracted: p.extractedApp)
        case .real:
            success = await installAsReal(&app, vm: vm)
        }
        completed = success
        if success {
            upsert(app)
            _ = AutoUpdateRecipeCapture.capture(originalBundleID: p.sourceBundleID ?? p.bundleID,
                installedBundleID: app.installedBundleID ?? app.id, options: p.editOptions,
                version: p.version, sounds: sounds, location: location)
        }
        return success
    }

    /// lstat rejects symlink leaves and symlink Data roots. Reads metadata only.
    private static func containerDataIdentity(_ id: String) throws -> ContainerDataIdentity {
        let data = dataDir(id)
        let parent = data.deletingLastPathComponent()
        var leafStat = stat()
        var parentStat = stat()
        guard lstat(data.path, &leafStat) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard lstat(parent.path, &parentStat) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard (leafStat.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              (parentStat.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              data.resolvingSymlinksInPath().path ==
                parent.resolvingSymlinksInPath().appendingPathComponent(id).path else {
            throw SideloadError.message("The guest data path must be its original directory, not a symlink.")
        }
        return ContainerDataIdentity(device: leafStat.st_dev, inode: leafStat.st_ino,
            parentDevice: parentStat.st_dev, parentInode: parentStat.st_ino)
    }

    private struct PublicationIdentity: Codable, Equatable {
        let device: UInt64
        let inode: UInt64
        let type: UInt32
    }

    private struct ContainerPublicationJournal: Codable {
        let token: String
        let previous: ManagedApp
        let oldApp: PublicationIdentity
        let newApp: PublicationIdentity
        let oldIPA: PublicationIdentity?
        let newIPA: PublicationIdentity?
    }

    // Synchronous owner token held across the recovery preview/confirmation sheet.
    private var igQuarantineLease55: UUID?
    private var igQuarantineLeaseBusy55: String?
    private var backupActivities55: Set<UUID> = []

    // MainActor reservations, acquired synchronously before any backup suspension.
    // Nested quiet backups are intentional; only quarantine excludes these leases.
    func beginBackupActivity55() -> UUID? {
        guard igQuarantineOperationsAllowed55() else { return nil }
        let token = UUID()
        backupActivities55.insert(token)
        return token
    }

    func endBackupActivity55(_ token: UUID) {
        backupActivities55.remove(token)
    }

    private func igQuarantineOperationsAllowed55() -> Bool {
        guard igQuarantineLease55 == nil else {
            error = "Close Instagram recovery before starting another operation."
            return false
        }
        return true
    }

    func beginIGQuarantineLease55() -> UUID? {
        guard igQuarantineLease55 == nil, backupActivities55.isEmpty, containerOperationsAllowed(), busy == nil,
              pending == nil, !pendingInstallInProgress, containerReplacementInFlight == nil,
              deletingApps.isEmpty, guestLaunchSigningToken == nil,
              guestLaunchReservationToken == nil,
              !Self.containerIsLoadedOrLaunching("com.burbn.instagram") else { return nil }
        let token = UUID()
        let message = tr5("Reviewing Instagram recovery", "مراجعة استعادة إنستغرام",
                          de: "Instagram-Wiederherstellung prüfen",
                          ckb: "پێداچوونەوەی گەڕاندنەوەی ئینستاگرام",
                          kmr: "Vekolîna vegerandina Instagram")
        igQuarantineLease55 = token
        igQuarantineLeaseBusy55 = message
        busy = message
        return token
    }

    func endIGQuarantineLease55(_ token: UUID) {
        guard igQuarantineLease55 == token else { return }
        if busy == igQuarantineLeaseBusy55 { busy = nil }
        igQuarantineLease55 = nil
        igQuarantineLeaseBusy55 = nil
    }

    private var containerRecoveryFailure: String?

    private func containerOperationsAllowed() -> Bool {
        guard guestLaunchJITToken == nil else {
            error = "Wait for the JIT helper to finish before starting another operation."
            return false
        }
        guard igQuarantineOperationsAllowed55() else { return false }
        guard let failure = containerRecoveryFailure else { return true }
        error = "Container recovery is required before continuing. " + failure
        return false
    }

    private static func publicationIdentity(_ url: URL) throws -> PublicationIdentity {
        var metadata = stat()
        guard lstat(url.path, &metadata) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        let type = metadata.st_mode & mode_t(S_IFMT)
        guard type == mode_t(S_IFDIR) || type == mode_t(S_IFREG) else {
            throw SideloadError.message("A publication path is not a regular file or directory.")
        }
        return PublicationIdentity(device: UInt64(metadata.st_dev), inode: UInt64(metadata.st_ino),
                                   type: UInt32(type))
    }

    private static func syncPublicationPath(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { close(fd) }
        if fsync(fd) != 0, errno != EINVAL, errno != ENOTSUP {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    private static func syncPublicationTree(_ root: URL) throws {
        // Flush staged regular files and directory entries before recording intent.
        if let enumerator = FileManager.default.enumerator(at: root,
                includingPropertiesForKeys: [.isSymbolicLinkKey]) {
            var directories: [URL] = []
            for case let url as URL in enumerator {
                if try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true { continue }
                let identity = try publicationIdentity(url)
                if identity.type == UInt32(S_IFDIR) { directories.append(url) }
                else { try syncPublicationPath(url) }
            }
            for directory in directories.reversed() { try syncPublicationPath(directory) }
        }
        try syncPublicationPath(root)
    }

    private static func writePublicationJournal(_ journal: ContainerPublicationJournal, to url: URL) throws {
        try JSONEncoder().encode(journal).write(to: url, options: .atomic)
        try syncPublicationPath(url)
        try syncPublicationPath(url.deletingLastPathComponent())
    }

    private static func removePublicationJournal(_ url: URL) throws {
        try FileManager.default.removeItem(at: url)
        try syncPublicationPath(url.deletingLastPathComponent())
    }

    /// Always roll back an interrupted journal, regardless of the last recorded phase.
    /// Inode pairs detect a swap even if the process died before writing any phase.
    private static func recoverPublication(_ url: URL) throws -> ManagedApp {
        let journal = try JSONDecoder().decode(ContainerPublicationJournal.self, from: Data(contentsOf: url))
        let id = journal.previous.id
        guard journal.previous.location == .container, !id.isEmpty,
              !id.contains("/"), id != ".", id != "..", UUID(uuidString: journal.token) != nil,
              url.lastPathComponent == ".container-transaction-" + journal.token + ".json" else {
            throw SideloadError.message("Invalid container recovery journal.")
        }
        let app = appDir(id), ipa = originalIPA(id)
        let stagedApp = app.deletingLastPathComponent().appendingPathComponent(".resign-" + journal.token + ".app")
        let stagedIPA = ipa.deletingLastPathComponent().appendingPathComponent(".resign-" + journal.token + ".ipa")
        func restore(_ live: URL, _ staged: URL, _ old: PublicationIdentity, _ new: PublicationIdentity) throws {
            let current = try publicationIdentity(live)
            let backup = try publicationIdentity(staged)
            if current == old, backup == new { return }
            guard current == new, backup == old else {
                throw SideloadError.message("Recovery inode mismatch; retained all transaction files.")
            }
            guard renamex_np(staged.path, live.path, UInt32(RENAME_SWAP)) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            try syncPublicationPath(live.deletingLastPathComponent())
            guard try publicationIdentity(live) == old else {
                throw SideloadError.message("Recovery did not restore the original inode.")
            }
        }
        // Each restoration is idempotent. A second interruption resumes safely.
        if let newIPA = journal.newIPA {
            if let oldIPA = journal.oldIPA {
                try restore(ipa, stagedIPA, oldIPA, newIPA)
            } else {
                // The pre-transaction archive was absent. Undo only our own
                // publication, never delete or replace an unrelated new archive.
                var liveStat = stat()
                if lstat(ipa.path, &liveStat) == 0 {
                    guard try publicationIdentity(ipa) == newIPA else {
                        throw SideloadError.message("Recovery archive identity changed; retained transaction files.")
                    }
                    guard renamex_np(ipa.path, stagedIPA.path, UInt32(RENAME_EXCL)) == 0 else {
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    }
                    try syncPublicationPath(ipa.deletingLastPathComponent())
                } else {
                    guard errno == ENOENT, try publicationIdentity(stagedIPA) == newIPA else {
                        throw SideloadError.message("Recovery archive is unavailable; retained transaction files.")
                    }
                }
            }
        }
        try restore(app, stagedApp, journal.oldApp, journal.newApp)
        return journal.previous
    }

    private func persistPublicationRecord(_ app: ManagedApp) throws {
        var records = apps
        if let index = records.firstIndex(where: { $0.id == app.id }) { records[index] = app }
        else { records.append(app) }
        try JSONEncoder().encode(records).write(to: dbURL, options: .atomic)
        try Self.syncPublicationPath(dbURL)
        try Self.syncPublicationPath(dbURL.deletingLastPathComponent())
        apps = records
    }

    private static func cleanupPublicationStages(journal: URL, appID: String) {
        let prefix = ".container-transaction-"
        let token = String(journal.deletingPathExtension().lastPathComponent.dropFirst(prefix.count))
        guard UUID(uuidString: token) != nil else { return }
        try? FileManager.default.removeItem(at: appDir(appID).deletingLastPathComponent()
            .appendingPathComponent(".resign-" + token + ".app"))
        try? FileManager.default.removeItem(at: originalIPA(appID).deletingLastPathComponent()
            .appendingPathComponent(".resign-" + token + ".ipa"))
    }

    private static func publicationJournals() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: originals, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(".container-transaction-") && $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Both publications exchange names on their destination volume. No data-directory
    /// operation belongs in this path. A failed second exchange restores the first.
    private func commitContainerReplacement(_ p: PendingImport) async -> Bool {
        guard containerOperationsAllowed() else { return false }
        guard let id = p.replacingContainerID, p.bundleID == id,
              var app = apps.first(where: { $0.id == id && $0.location == .container }) else {
            error = "The original container is no longer available."
            return false
        }
        guard !Self.containerIsLoadedOrLaunching(id) else {
            error = "Close the guest app before replacing its container."
            return false
        }
        containerReplacementInFlight = id
        busy = L.t("busy.signing")
        var succeeded = false
        defer {
            busy = nil
            containerReplacementInFlight = nil
            MirsaInstallActivity.shared.finish(success: succeeded)
            MirsaCompletionFeedback.shared.finish(operationID: p.id, outcome: succeeded ? .success : .failure)
        }
        let generation = accountGeneration
        let fm = FileManager.default
        let liveApp = Self.appDir(id)
        let liveIPA = Self.originalIPA(id)
        let token = UUID().uuidString
        let stagedApp = liveApp.deletingLastPathComponent().appendingPathComponent(".resign-\(token).app")
        let stagedIPA = liveIPA.deletingLastPathComponent().appendingPathComponent(".resign-\(token).ipa")
        let journalURL = Self.originals.appendingPathComponent(".container-transaction-" + token + ".json")
        var journalMayExist = false
        var retainRecoveryApp = false
        var retainRecoveryIPA = false
        defer {
            if !retainRecoveryApp { try? fm.removeItem(at: stagedApp) }
            if !retainRecoveryIPA { try? fm.removeItem(at: stagedIPA) }
        }
        do {
            guard let dataIdentity = p.replacementDataIdentity,
                  try Self.containerDataIdentity(id) == dataIdentity else {
                throw SideloadError.message("The original editor data directory is no longer present.")
            }
            guard await ensureSession(), generation == accountGeneration else {
                throw SideloadError.message("The signing account changed or is no longer available.")
            }
            guard let signingAccount = account, let hostTeam = ownTeamID,
                  !hostTeam.isEmpty, signingAccount.teamID == hostTeam else {
                throw SideloadError.message("The selected signing team must match the host application team.")
            }
            guard try Self.containerDataIdentity(id) == dataIdentity else {
                throw SideloadError.message("The guest data directory changed before signing.")
            }
            guard !Self.containerIsLoadedOrLaunching(id),
                  apps.contains(where: { $0.id == id && $0.location == .container }),
                  fm.fileExists(atPath: liveApp.path),
                  try IPAEditorService.info(in: p.extractedApp)["CFBundleIdentifier"] as? String == id else {
                throw SideloadError.message("The existing container or source identity changed.")
            }
            try fm.copyItem(at: p.extractedApp, to: stagedApp)
            try fm.copyItem(at: p.originalIPA, to: stagedIPA)
            MirsaInstallActivity.shared.setPhase(.signing, title: p.name)
            let path = stagedApp.path
            let result = try await Task.detached {
                try SideloadService.containerSign(appDir: path)
            }.value
            guard generation == accountGeneration,
                  account?.email == signingAccount.email,
                  account?.teamID == signingAccount.teamID,
                  signingAccount.teamID == hostTeam, ownTeamID == hostTeam,
                  result["team_id"] as? String == hostTeam else {
                throw SideloadError.message("The signing account changed during signing; the original container was retained.")
            }
            guard try Self.containerDataIdentity(id) == dataIdentity else {
                throw SideloadError.message("The guest data directory changed during signing.")
            }
            guard !Self.containerIsLoadedOrLaunching(id) else {
                throw SideloadError.message("Close the guest app before replacing its container.")
            }
            try Self.syncPublicationTree(stagedApp)
            try Self.syncPublicationPath(stagedIPA)
            try Self.syncPublicationPath(stagedApp.deletingLastPathComponent())
            try Self.syncPublicationPath(stagedIPA.deletingLastPathComponent())
            let journal = ContainerPublicationJournal(token: token, previous: app,
                oldApp: try Self.publicationIdentity(liveApp), newApp: try Self.publicationIdentity(stagedApp),
                oldIPA: fm.fileExists(atPath: liveIPA.path) ? try Self.publicationIdentity(liveIPA) : nil,
                newIPA: try Self.publicationIdentity(stagedIPA))
            journalMayExist = true
            try Self.writePublicationJournal(journal, to: journalURL)
            guard try Self.containerDataIdentity(id) == dataIdentity else {
                throw SideloadError.message("The original data directory changed immediately before publication.")
            }
            guard renamex_np(stagedApp.path, liveApp.path, UInt32(RENAME_SWAP)) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            // Never overwrite a concurrently created archive. Journaled absence is
            // restored by moving our exact new inode back to staging on rollback.
            let archiveFlags = journal.oldIPA == nil ? RENAME_EXCL : RENAME_SWAP
            guard renamex_np(stagedIPA.path, liveIPA.path, UInt32(archiveFlags)) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            try Self.syncPublicationPath(liveApp.deletingLastPathComponent())
            try Self.syncPublicationPath(liveIPA.deletingLastPathComponent())
            guard try Self.containerDataIdentity(id) == dataIdentity else {
                throw SideloadError.message("The guest data directory changed during publication.")
            }
            app.name = p.name; app.version = p.version; app.sizeBytes = p.sizeBytes
            app.wantsNotifications = p.wantsNotifications; app.hasExtensions = p.hasExtensions
            app.signedSerial = result["cert_serial"] as? String
            try persistPublicationRecord(app)
            try Self.removePublicationJournal(journalURL)
            journalMayExist = false
            if let png = p.icon?.pngData() { try? png.write(to: Self.iconURL(id), options: .atomic) }
            toast = L.f("toast.installed", app.name)
            succeeded = true
            return true
        } catch {
            let failure = error.localizedDescription
            if journalMayExist {
                do {
                    let previous = try Self.recoverPublication(journalURL)
                    try persistPublicationRecord(previous)
                    try Self.removePublicationJournal(journalURL)
                } catch {
                    retainRecoveryApp = true; retainRecoveryIPA = true
                    containerRecoveryFailure = error.localizedDescription
                }
            }
            self.error = containerRecoveryFailure.map { failure + " Recovery blocked: " + $0 } ?? failure
            return false
        }
    }

    private func upsert(_ a: ManagedApp) {
        if let i = apps.firstIndex(where: { $0.id == a.id }) { apps[i] = a } else { apps.append(a) }
        save()
    }

    // MARK: Container

    private func installToContainer(_ app: inout ManagedApp, extracted: URL?) async -> Bool {
        guard containerOperationsAllowed() else { return false }
        MirsaInstallActivity.shared.setPhase(.signing, title: app.name)
        var activitySucceeded = false
        let operation = MirsaOperationProgress.shared.begin(appID: app.id, phase: .signing)
        var operationOutcome: MirsaCompletionFeedback.Outcome = .failure
        defer {
            MirsaInstallActivity.shared.finish(success: activitySucceeded)
            MirsaOperationProgress.shared.finish(operation)
            MirsaCompletionFeedback.shared.finish(operationID: operation,
                outcome: activitySucceeded ? .success : operationOutcome)
        }
        guard await ensureSession() else { return false }
        guard igQuarantineOperationsAllowed55() else { return false }
        busy = L.t("busy.signing")
        defer { busy = nil }
        let fm = FileManager.default
        let dest = Self.appDir(app.id)
        guard !fm.fileExists(atPath: dest.path), !fm.fileExists(atPath: Self.dataDir(app.id).path) else {
            error = "An existing guest requires an explicit keep-data or separate-copy choice."
            return false
        }
        do {
            if let extracted {
                try fm.moveItem(at: extracted, to: dest)
            } else {
                let work = try MirsaManagedTmp.begin("container-extract")
                defer { MirsaManagedTmp.end(work) }
                let tmp = work.appendingPathComponent("archive")
                let ipa = Self.originalIPA(app.id).path
                let a = try await Task.detached {
                    try IPAEditorService.run("extract", input: URL(fileURLWithPath: ipa), output: tmp)
                    return try IPAEditorService.app(in: tmp)
                }.value
                try fm.moveItem(at: a, to: dest)
            }
            let path = dest.path
            let o = try await Task.detached { try SideloadService.containerSign(appDir: path) }.value
            Self.freshInodes(dest)
            app.signedSerial = o["cert_serial"] as? String
            app.location = .container
            app.installedBundleID = nil
            app.expires = nil
            try? fm.createDirectory(at: Self.dataDir(app.id), withIntermediateDirectories: true)
            toast = L.f("toast.installed", app.name)
            activitySucceeded = true
            return true
        } catch {
            try? fm.removeItem(at: dest)
            operationOutcome = MirsaCompletionFeedback.outcome(for: error)
            self.error = error.localizedDescription
            return false
        }
    }

    /// After a failed load, sign every container app again on its next launch.
    func forceResignContainer() {
        guard containerOperationsAllowed() else { return }
        for var a in containerApps { a.signedSerial = nil; upsert(a) }
    }

    /// Short report shown above a load error, to see which certificate is which.
    var signingDiagnostics: String {
        let n = { (s: String?) in String((s ?? "").uppercased().drop(while: { $0 == "0" })) }
        var lines = ["[Mirsa diag]"]
        lines.append("Mirsa team: \(ownTeamID ?? "none")  ·  Apple ID team: \(account?.teamID ?? "none")")
        lines.append("Mirsa profile certs: \(ownProfileCertSerials.isEmpty ? "none" : ownProfileCertSerials.joined(separator: ", "))")
        lines.append("Signing cert: \(n(account?.certSerial).isEmpty ? "none" : n(account?.certSerial))")
        lines.append("Signing cert on Apple: \(account?.certStatus.isEmpty == false ? account!.certStatus : "not checked")")
        for a in containerApps { lines.append("\(a.name) signed with: \(n(a.signedSerial).isEmpty ? "re-sign pending" : n(a.signedSerial))") }
        lines.append("Setup mode: \(Self.isSetupMode ? "yes" : "no")  ·  bundle: \(Bundle.main.bundleIdentifier ?? "?")")
        return lines.joined(separator: "\n")
    }

    /// Self-test for the container signer, shown with a load error:
    /// A = Mirsa's own (installd-accepted) executable copied into the data
    /// container; B = the same copy re-signed by the container signer.
    /// If A passes and B fails, the signer output is at fault; if both fail,
    /// iOS refuses developer-signed code loaded from the data container.
    func signerSelfTest() async -> String {
        guard containerOperationsAllowed(), busy == nil, !pendingInstallInProgress,
              pending?.replacingContainerID == nil, containerReplacementInFlight == nil else {
            return "[self-test] Finish container recovery or the current editor/install operation first."
        }
        busy = L.t("busy.signing")
        defer { busy = nil }
        let probe = Bundle.main.bundleURL.appendingPathComponent("Frameworks/MirsaProbe.dylib")
        let fm = FileManager.default
        guard fm.fileExists(atPath: probe.path) else { return "[self-test] probe library missing" }
        let dir = Self.appDir("selftest")
        try? fm.removeItem(at: dir)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let a = dir.appendingPathComponent("a-\(UUID().uuidString).dylib")
        let b = dir.appendingPathComponent("b-\(UUID().uuidString).dylib")
        var out = ["[self-test]"]
        // Remove the certificate export left by an earlier test build.
        try? fm.removeItem(at: fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Mirsa-Certificate.p12"))
        if let f = MirsaProcessFlags() { out.append("process: " + String(cString: f)); free(f) }
        out.append("iOS \(UIDevice.current.systemVersion)")
        out.append("0 (in Mirsa bundle): " + Self.kernelCheck(probe.path))
        // Probe inside a fake .app that carries Mirsa's provisioning profile.
        let fakeApp = Self.appDir("selftest-app").appendingPathComponent("Probe.app")
        try? fm.removeItem(at: fakeApp.deletingLastPathComponent())
        try? fm.createDirectory(at: fakeApp, withIntermediateDirectories: true)
        let prof = Bundle.main.bundleURL.appendingPathComponent("embedded.mobileprovision")
        try? fm.copyItem(at: prof, to: fakeApp.appendingPathComponent("embedded.mobileprovision"))
        try? fm.copyItem(at: Bundle.main.bundleURL.appendingPathComponent("Info.plist"), to: fakeApp.appendingPathComponent("Info.plist"))
        let inApp = fakeApp.appendingPathComponent("MirsaProbe.dylib")
        if (try? fm.copyItem(at: probe, to: inApp)) != nil {
            out.append("A-app (with profile): " + Self.kernelCheck(inApp.path))
        }
        try? fm.removeItem(at: fakeApp.deletingLastPathComponent())
        for (label, base) in [("Documents", fm.urls(for: .documentDirectory, in: .userDomainMask)[0]),
                              ("tmp", fm.temporaryDirectory)] {
            let t = base.appendingPathComponent("probe-\(UUID().uuidString).dylib")
            if (try? fm.copyItem(at: probe, to: t)) != nil {
                out.append("A-\(label): " + Self.kernelCheck(t.path))
                try? fm.removeItem(at: t)
            }
        }
        do {
            try fm.copyItem(at: probe, to: a)
            out.append("A (copied as-is): " + Self.kernelCheck(a.path))
            try fm.copyItem(at: probe, to: b)
            let bp = b.path, ident = Bundle.main.bundleIdentifier ?? ""
            if await ensureSession() {
                try await Task.detached { try SideloadService.containerSignFile(path: bp, ident: ident) }.value
                let fresh = dir.appendingPathComponent("c-\(UUID().uuidString).dylib")
                try fm.copyItem(at: b, to: fresh)
                out.append("B (re-signed by Mirsa): " + Self.kernelCheck(fresh.path))
            } else {
                out.append("B: not signed in")
            }
        } catch { out.append("error: \(error.localizedDescription)") }
        try? fm.removeItem(at: dir)
        return out.joined(separator: "\n")
    }

    static func kernelCheck(_ path: String) -> String {
        guard let p = MirsaKernelCheck(path) else { return "?" }
        defer { free(p) }
        return String(cString: p)
    }

    enum ContainerResignOutcome {
        case completed
        case failed(String)
        case skipped(String)
    }
    struct ContainerResignResult {
        let name: String
        let outcome: ContainerResignOutcome
    }

    /// Prepare signing material only for an explicit renewal, never during restore.
    /// A suspended request must not publish a certificate into another account.
    func prepareRenewalIdentity() async -> Bool {
        let generation = accountGeneration
        guard await ensureSession(), generation == accountGeneration else { return false }
        guard let current = account else {
            error = L.t("err.notSignedIn")
            return false
        }
        do {
            let object = try await Task.detached { try SideloadService.prepareSigningIdentity() }.value
            guard generation == accountGeneration else { return false }
            guard let serial = object["cert_serial"] as? String, !serial.isEmpty,
                  let email = object["email"] as? String,
                  Self.canonicalDeveloperEmail(email) == Self.canonicalDeveloperEmail(current.email),
                  object["team_id"] as? String == current.teamID else {
                error = "Could not verify the development certificate for the current account."
                return false
            }
            var updated = current
            updated.certSerial = serial
            if let expires = object["cert_expires"] as? Double {
                updated.certExpires = Date(timeIntervalSince1970: expires)
            }
            account = updated
            return true
        } catch {
            guard generation == accountGeneration else { return false }
            self.error = error.localizedDescription
            return false
        }
    }

    /// Shared staged container re-signing pipeline used by manual re-sign,
    /// renewal, certificate-change updates, and launch auto-resign.
    /// Always stages from `originalIPA` (when present) and atomically swaps via
    /// `RENAME_SWAP` + journal so any failure leaves the working copy untouched.
    private func performStagedContainerResign(_ app: ManagedApp,
                                              guardGeneration: UUID? = nil,
                                              launchToken: UInt64? = nil) async -> (outcome: ContainerResignOutcome, app: ManagedApp) {
        var updated = app
        guard containerOperationsAllowed() else { return (.failed(error ?? "Container recovery required."), updated) }
        guard !Self.containerIsLoadedOrLaunching(app.id) else {
            return (.failed("Close the guest app before re-signing its container."), updated)
        }
        guard containerReplacementInFlight == nil else {
            return (.skipped("Finish or cancel the container editor before re-signing."), updated)
        }
        containerReplacementInFlight = app.id
        defer { if containerReplacementInFlight == app.id { containerReplacementInFlight = nil } }
        let fm = FileManager.default
        let liveApp = Self.appDir(app.id)
        let liveIPA = Self.originalIPA(app.id)
        let token = UUID().uuidString
        let work = try? MirsaManagedTmp.begin("container-resign")
        let stagedApp = liveApp.deletingLastPathComponent().appendingPathComponent(".resign-\(token).app")
        let journalURL = Self.originals.appendingPathComponent(".container-transaction-" + token + ".json")
        var journalMayExist = false
        var retainRecoveryApp = false
        defer {
            if let work { MirsaManagedTmp.end(work) }
            if !retainRecoveryApp { try? fm.removeItem(at: stagedApp) }
        }
        do {
            let signingAccount = account
            let hostTeam = ownTeamID
            if fm.fileExists(atPath: liveIPA.path) {
                guard let work else { throw SideloadError.message("Could not allocate container signing stage.") }
                let extractDir = work.appendingPathComponent("x", isDirectory: true)
                let extractedApp = try await Task.detached {
                    try IPAEditorService.run("extract", input: liveIPA, output: extractDir)
                    return try IPAEditorService.app(in: extractDir)
                }.value
                let info = try IPAEditorService.info(in: extractedApp)
                guard info["CFBundleIdentifier"] as? String == app.id else {
                    throw SideloadError.message("The saved IPA does not match this container.")
                }
                try fm.moveItem(at: extractedApp, to: stagedApp)
            } else if fm.fileExists(atPath: liveApp.path) {
                try fm.copyItem(at: liveApp, to: stagedApp)
            } else {
                throw SideloadError.message("The original container is no longer available.")
            }
            if let launchToken {
                guard !Task.isCancelled, MirsaGuestLaunchCurrent(launchToken) != 0,
                      apps.contains(where: { $0.id == app.id && $0.location == .container }) else {
                    return (.skipped("Launch cancelled before signing."), updated)
                }
            }
            let stagePath = stagedApp.path
            let result = try await Task.detached {
                try SideloadService.containerSign(appDir: stagePath)
            }.value
            if let guardGeneration, guardGeneration != accountGeneration {
                return (.failed("Account changed during renewal."), updated)
            }
            if let launchToken {
                guard !Task.isCancelled, MirsaGuestLaunchCurrent(launchToken) != 0,
                      UIApplication.shared.applicationState == .active,
                      apps.contains(where: { $0.id == app.id && $0.location == .container }) else {
                    return (.skipped("Launch cancelled during signing."), updated)
                }
            }
            if let hostTeam, !hostTeam.isEmpty {
                guard result["team_id"] as? String == hostTeam, ownTeamID == hostTeam,
                      signingAccount?.teamID == nil || signingAccount?.teamID == hostTeam else {
                    throw SideloadError.message("The signing account changed during signing; the original container was retained.")
                }
            }
            guard !Self.containerIsLoadedOrLaunching(app.id),
                  fm.fileExists(atPath: liveApp.path) else {
                throw SideloadError.message("Close the guest app before replacing its container.")
            }
            try Self.syncPublicationTree(stagedApp)
            try Self.syncPublicationPath(stagedApp.deletingLastPathComponent())
            let journal = ContainerPublicationJournal(token: token, previous: app,
                oldApp: try Self.publicationIdentity(liveApp), newApp: try Self.publicationIdentity(stagedApp),
                oldIPA: nil, newIPA: nil)
            journalMayExist = true
            try Self.writePublicationJournal(journal, to: journalURL)
            guard renamex_np(stagedApp.path, liveApp.path, UInt32(RENAME_SWAP)) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            try Self.syncPublicationPath(liveApp.deletingLastPathComponent())
            Self.freshInodes(liveApp)
            updated.signedSerial = result["cert_serial"] as? String
            try persistPublicationRecord(updated)
            try Self.removePublicationJournal(journalURL)
            journalMayExist = false
            return (.completed, updated)
        } catch {
            let failure = error.localizedDescription
            if journalMayExist {
                do {
                    let previous = try Self.recoverPublication(journalURL)
                    try persistPublicationRecord(previous)
                    try Self.removePublicationJournal(journalURL)
                } catch {
                    retainRecoveryApp = true
                    containerRecoveryFailure = error.localizedDescription
                    return (.failed(failure + " Recovery blocked: " + error.localizedDescription), updated)
                }
            }
            return (.failed(failure), updated)
        }
    }

    /// Explicit renewal re-signs even with the same certificate. Background checks
    /// may retain the changed-certificate-only fast path.
    @discardableResult
    func resignContainerIfCertChanged(force: Bool = false) async -> [ContainerResignResult] {
        guard containerOperationsAllowed() else {
            return containerApps.map { ContainerResignResult(name: $0.name, outcome: .failed(error ?? "Container recovery required.")) }
        }
        guard !containerApps.isEmpty else { return [] }
        guard busy == nil, pending?.replacingContainerID == nil,
              containerReplacementInFlight == nil else {
            return containerApps.map { ContainerResignResult(name: $0.name, outcome: .skipped("Container editor or another operation is active.")) }
        }
        busy = L.t("busy.signing")
        defer { busy = nil }
        guard await prepareRenewalIdentity(), let serial = account?.certSerial, !serial.isEmpty else {
            let reason = error ?? "Could not prepare the development certificate."
            return containerApps.map { ContainerResignResult(name: $0.name, outcome: .failed(reason)) }
        }
        let norm = { (s: String?) in String((s ?? "").uppercased().drop(while: { $0 == "0" })) }
        let generation = accountGeneration
        var results: [ContainerResignResult] = []
        for a in containerApps {
            guard !Task.isCancelled else {
                results.append(ContainerResignResult(name: a.name, outcome: .failed("Renewal cancelled before attempt.")))
                continue
            }
            guard generation == accountGeneration else {
                results.append(ContainerResignResult(name: a.name, outcome: .failed("Account changed during renewal.")))
                continue
            }
            guard force || a.signedSerial == nil || norm(a.signedSerial) != norm(serial) else {
                results.append(ContainerResignResult(name: a.name, outcome: .skipped(
                    tr5("Certificate unchanged; not attempted.", "الشهادة ما تغيرت؛ ما جربنا نوقّع.", de: "Zertifikat unverändert; nicht versucht.", ckb: "بڕوانامە نەگۆڕاوە؛ هەوڵ نەدرا.", kmr: "Sertîfîka neguheriye; nehat ceribandin."))))
                continue
            }
            let res = await performStagedContainerResign(a, guardGeneration: generation)
            results.append(ContainerResignResult(name: a.name, outcome: res.outcome))
        }
        return results
    }

    @discardableResult
    func resign(_ app: ManagedApp, editBeforeSigning: Bool = true) async -> ContainerResignOutcome {
        guard containerOperationsAllowed() else { return .failed(error ?? "Container recovery required.") }
        if editBeforeSigning {
            guard busy == nil, pending == nil, containerReplacementInFlight == nil else {
                return .skipped("Finish the current operation first.")
            }
            error = nil
            await openContainerResignEditor(app)
            if pending?.replacingContainerID == app.id {
                return .skipped("Waiting for editor confirmation; no signing attempted.")
            }
            return .failed(error ?? "The container editor could not be opened.")
        }
        guard busy == nil, pending?.replacingContainerID == nil,
              containerReplacementInFlight == nil else {
            return .skipped(tr5("Busy; not attempted.", "مشغول؛ ما جربنا نوقّع.", de: "Beschäftigt; nicht versucht.", ckb: "سەرقاڵە؛ هەوڵ نەدرا.", kmr: "Mijûl e; nehat ceribandin."))
        }
        let operation = MirsaOperationProgress.shared.begin(appID: app.id, phase: .signing)
        var outcome: MirsaCompletionFeedback.Outcome = .failure
        defer {
            MirsaOperationProgress.shared.finish(operation)
            MirsaCompletionFeedback.shared.finish(operationID: operation, outcome: outcome)
        }
        busy = L.t("busy.signing"); defer { busy = nil }
        guard await ensureSession() else { return .failed(error ?? L.t("err.notSignedIn")) }
        let res = await performStagedContainerResign(app)
        switch res.outcome {
        case .completed:
            outcome = .success
            return .completed
        case .failed(let reason):
            outcome = MirsaCompletionFeedback.outcome(for: SideloadError.message(reason))
            self.error = reason
            return .failed(reason)
        case .skipped(let reason):
            return .skipped(reason)
        }
    }

    // MARK: Real apps

    private func installAsReal(_ app: inout ManagedApp, vm: AppViewModel?, feedback: Bool = true) async -> Bool {
        guard igQuarantineOperationsAllowed55() else { return false }
        MirsaInstallActivity.shared.setPhase(.signing, title: app.name)
        var activitySucceeded = false
        let operation = MirsaOperationProgress.shared.begin(appID: app.id, phase: .signing)
        var operationOutcome: MirsaCompletionFeedback.Outcome = .failure
        defer {
            MirsaInstallActivity.shared.finish(success: activitySucceeded)
            MirsaOperationProgress.shared.finish(operation)
            if feedback {
                MirsaCompletionFeedback.shared.finish(operationID: operation,
                    outcome: activitySucceeded ? .success : operationOutcome)
            }
        }
        let alreadyReal = app.location == .real && apps.contains(where: { $0.id == app.id && $0.location == .real })
        if !alreadyReal && slotsLeft <= 0 { error = L.t("choice.full"); return false }
        guard await realAppNetworkReady(vm) else {
            if errorOffersLocalDevVPN {
                let retryApp = app
                vpnRetry = { [weak self, weak vm] in
                    guard let self else { return }
                    var retry = retryApp
                    if await self.installAsReal(&retry, vm: vm, feedback: feedback) { self.upsert(retry) }
                }
            }
            return false
        }
        guard igQuarantineOperationsAllowed55() else { return false }
        guard await ensureSession() else { return false }
        guard igQuarantineOperationsAllowed55() else { return false }
        busy = L.t("busy.installing"); progress = 0
        defer { busy = nil }
        let ipa = Self.originalIPA(app.id).path
        do {
            if ArabicTranslatePrefs.isOn(app.id) {
                throw SideloadError.message("التعريب بهالمسار لسا مو مدعوم. افتح التطبيق من مشاريع الشهادة ووقّعه مع «ترجم للعربي». [RT28-LEGACY-SCOPE]")
            }
            signedExpiries[app.id] = nil
            let o = try await Task.detached {
                try SideloadService.install(appPath: ipa) { f, stage in
                    Task { @MainActor in
                        // The bridge mixes fixed milestones and transport callbacks under
                        // the same stage label. Keep icons indeterminate, never show synthetic %.
                        MirsaOperationProgress.shared.update(operation,
                            phase: stage == "Installing" || stage == "Done" ? .installing : .signing,
                            fraction: nil)
                        // Publish only visible steps: AppsStore is observed by most screens.
                        if f <= 0 || f >= 1 || abs(AppsStore.shared.progress - f) >= 0.005 { AppsStore.shared.progress = f }
                        if stage == "Installing", f == 0.5 { MirsaInstallActivity.shared.setPhase(.installing) }
                        MirsaInstallActivity.shared.updateProgress(f)
                    }
                }
            }.value
            app.location = .real
            app.installedBundleID = o["bundle_id"] as? String
            if let t = o["expires"] as? Double, t.isFinite, t > 0 {
                let signed = Date(timeIntervalSince1970: t)
                app.expires = signed
                signedExpiries[app.id] = signed
            } else {
                // No expiry from the signature: keep the old display fallback,
                // but never treat it as signed renewal evidence.
                signedExpiries[app.id] = nil
                app.expires = Date().addingTimeInterval(7 * 86_400)
            }
            toast = L.f("toast.installed", app.name)
            await refreshAccount()
            activitySucceeded = true
            return true
        } catch {
            operationOutcome = MirsaCompletionFeedback.outcome(for: error)
            self.error = Self.withNextStep(Self.friendly(error))
            return false
        }
    }

    /// Foreground, background and intents join the same per-app renewal.
    /// Resolve the current record and canonical original inside the operation.
    private func renewCurrent(_ id: String, vm: AppViewModel?, feedback: Bool) async -> Bool {
        if let existing = renewals[id] { return await existing.value }
        let task = Task { @MainActor [weak self] in
            guard let self, var current = self.apps.first(where: { $0.id == id && $0.location == .real }) else { return false }
            if await self.installAsReal(&current, vm: vm, feedback: feedback) {
                self.upsert(current)
                return true
            }
            return false
        }
        renewals[id] = task
        let succeeded = await task.value
        renewals[id] = nil
        return succeeded
    }

    func refresh(_ app: ManagedApp, vm: AppViewModel?) async {
        _ = await renewCurrent(app.id, vm: vm, feedback: true)
    }

    /// Re-install every real app (new 7-day profile). Used by the button,
    /// the App Intent and the background task.
    @discardableResult
    /// `withinDays`: only renew apps that expire within that many days (nil = all).
    /// When Mirsa itself is due too, it renews itself last (which relaunches it).
    func refreshAll(vm: AppViewModel?, withinDays: Int? = nil) async -> Int {
        (await refreshAllDetailed(vm: vm, withinDays: withinDays)).totalRenewed
    }

    /// Per-app outcome of a refresh run, so the App Intent can report exactly
    /// which apps renewed and why each failure failed (instead of one last error).
    struct RefreshReport {
        var renewed: [String] = []
        var failed: [(name: String, reason: String)] = []
        var attempted: Int { renewed.count + failed.count }
        var containers: [ContainerResignResult] = []
        var totalRenewed: Int {
            renewed.count + containers.reduce(0) { count, result in
                if case .completed = result.outcome { return count + 1 }
                return count
            }
        }
    }

    /// Same as refreshAll, but with the per-app outcome. `error` ends up as the
    /// last failure's reason (nil when everything renewed), like before.
    func refreshAllDetailed(vm: AppViewModel?, withinDays: Int? = nil, includeLegacySelf: Bool = false, renewContainers: Bool = true) async -> RefreshReport {
        var report = RefreshReport()
        let due = { (exp: Date?) -> Bool in
            guard let w = withinDays, let exp else { return true }
            return exp.timeIntervalSinceNow <= Double(w) * 86_400
        }
        for app in realApps where due(app.expires) {
            guard !Task.isCancelled else {
                report.failed.append((app.name, "Renewal cancelled before attempt."))
                continue
            }
            error = nil
            if await renewCurrent(app.id, vm: vm, feedback: false) {
                report.renewed.append(app.name)
            } else {
                report.failed.append((app.name, error ?? L.t("refresh.failedGeneric")))
            }
        }
        error = report.failed.last?.reason
        if renewContainers { report.containers = await resignContainerIfCertChanged(force: withinDays == nil) }
        if report.totalRenewed > 0 { toast = L.f("toast.refreshed", report.totalRenewed) }
        // Self-renewal is exclusively owned by the gated coordinator.
        _ = includeLegacySelf
        return report
    }

    /// Renew every installed real app with the existing single-app path, then
    /// verify each one: installation_proxy confirms the app is on the device,
    /// and the expiry comes from the installed profile when the device lets us
    /// read it, otherwise from the profile Mirsa signed and installed. An
    /// unreadable installed profile is a log warning, not a failure; a missing
    /// signed expiry or an install failure is an honest failure.
    func bulkRenewAll(vm: AppViewModel?) async {
        guard !bulkRenewRunning else { return }
        bulkRenewRunning = true
        defer { bulkRenewRunning = false }
        let targets = realApps
        bulkRenewItems = targets.map { BulkRenewItem(id: $0.id, name: $0.name, state: .waiting) }
        bulkRenewFailureDetails = []
        guard !targets.isEmpty else {
            error = BulkRenewCopy.empty
            return
        }
        if let vm {
            vm.refreshNetworkStatus()
            if !vm.vpnUp {
                let reason = L.t("err.device")
                error = reason
                bulkRenewItems = targets.map { BulkRenewItem(id: $0.id, name: $0.name, state: .failed(reason)) }
                return
            }
        }
        guard await ensureSession() else {
            let reason = error ?? L.t("err.notSignedIn")
            bulkRenewItems = targets.map { BulkRenewItem(id: $0.id, name: $0.name, state: .failed(reason)) }
            return
        }
        for (index, app) in targets.enumerated() {
            guard !Task.isCancelled else {
                markBulkRenew(index, .failed("Renewal cancelled before attempt."))
                continue
            }
            markBulkRenew(index, .renewing)
            let previousExpiry = apps.first(where: { $0.id == app.id })?.expires
            error = nil
            toast = nil
            let renewed = await renewCurrent(app.id, vm: vm, feedback: false)
            toast = nil
            guard renewed else {
                markBulkRenew(index, .failed(error ?? L.t("refresh.failedGeneric")))
                continue
            }
            markBulkRenew(index, .verifying)
            let bundleID = apps.first(where: { $0.id == app.id })?.installedBundleID
                ?? app.installedBundleID
                ?? app.id
            // The expiry from the profile Mirsa just signed (al_sl_install's
            // `expires`). nil when the install returned no signed expiry.
            let signedExpiry = signedExpiries[app.id]
            let reader = installedProvisionReader
            let outcome = await Task.detached {
                BulkRenewVerification.verify(bundleID: bundleID,
                                             signedExpiry: signedExpiry,
                                             reader: reader)
            }.value
            switch outcome {
            case .renewed(let date, let usedSignedExpiry, let warning):
                if let warning, !warning.isEmpty {
                    NSLog("[mirsa-bulk-renew] %@ (%@): %@", app.name, bundleID, warning)
                } else if usedSignedExpiry {
                    NSLog("[mirsa-bulk-renew] %@ (%@): %@", app.name, bundleID, BulkRenewVerification.sandboxWarning)
                }
                if var current = apps.first(where: { $0.id == app.id && $0.location == .real }) {
                    current.expires = date
                    upsert(current)
                }
                markBulkRenew(index, .succeeded(date))
            case .failed(let failure):
                restoreExpiry(appID: app.id, previous: previousExpiry)
                markBulkRenew(index, .failed(BulkRenewCopy.failureText(failure)))
            }
        }
        let run = BulkRenewRun(items: bulkRenewItems)
        bulkRenewFailureDetails = run.failureReasons
        error = nil
        if run.failedCount == 0, run.succeededCount > 0 {
            toast = BulkRenewCopy.summary(ok: run.succeededCount, failed: 0)
        } else if run.failedCount > 0 {
            // Never replace the per-app reasons with the summary alone.
            error = run.alertText(summary: BulkRenewCopy.summary(ok: run.succeededCount,
                                                                 failed: run.failedCount))
        }
    }

    private func markBulkRenew(_ index: Int, _ state: BulkRenewItemState) {
        guard bulkRenewItems.indices.contains(index) else { return }
        bulkRenewItems[index].state = state
    }

    private func restoreExpiry(appID: String, previous: Date?) {
        guard var current = apps.first(where: { $0.id == appID }) else { return }
        current.expires = previous
        upsert(current)
    }

    // MARK: Move / delete

    func move(_ app: ManagedApp, to location: AppLocation, vm: AppViewModel?) async {
        guard containerOperationsAllowed(), busy == nil else { return }
        // Hold the same exclusion reservation across nested installer awaits and
        // the final local removal, including the child's busy-state teardown.
        guard let activity = beginBackupActivity55() else { return }
        defer { endBackupActivity55(activity) }
        guard containerReplacementInFlight == nil, pending?.replacingContainerID == nil else {
            error = "Finish or cancel the container editor first."
            return
        }
        var a = app
        switch location {
        case .real:
            guard slotsLeft > 0 else { error = L.t("choice.full"); return }
            if await installAsReal(&a, vm: vm) {
                try? FileManager.default.removeItem(at: Self.appDir(app.id))
                upsert(a)
            }
        case .container:
            if await installToContainer(&a, extracted: nil) {
                if let bid = app.installedBundleID, networkReady(vm) {
                    _ = try? await Task.detached { try SideloadService.uninstall(bundleID: bid) }.value
                }
                upsert(a)
            }
        }
    }

    private func deletionPlan(_ id: String) throws -> GuestDeletionSafety.Plan {
        let parent = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return try GuestDeletionSafety.plan(root: Self.root, trustedParent: parent,
                                            trustedSandboxRoot: Self.hostSandboxRoot, ids: apps.map(\.id), target: id)
    }

    func delete(_ app: ManagedApp, vm: AppViewModel?) async {
        guard containerOperationsAllowed() else { return }
        guard busy == nil, !pendingInstallInProgress, containerReplacementInFlight == nil,
              pending == nil else {
            error = "Finish the current editor or installation before deleting an app."
            return
        }
        guard deletingApps.insert(app.id).inserted else { return }
        defer { deletingApps.remove(app.id) }
        guard let current = apps.first(where: { $0.id == app.id }) else { return }
        busy = tr("Deleting", "عم يحذف")
        defer { busy = nil }
        do {
            guard !Self.containerIsLoadedOrLaunching(current.id) else {
                throw GuestDeletionSafety.Failure(message: "Close the running guest before deleting it.")
            }
            let plan = try deletionPlan(current.id)
            // Never remove local data or uninstall the real app without a verified backup.
            try await GuestDeletionSafety.requireBackup(plan) {
                try await self.backupDataForDeletion(current)
            }
            guard apps.map(\.id) == plan.ids else {
                throw GuestDeletionSafety.Failure(message: "Deletion blocked: application records changed during backup.")
            }
            try GuestDeletionSafety.revalidate(plan)
            guard !Self.containerIsLoadedOrLaunching(current.id) else {
                throw GuestDeletionSafety.Failure(message: "Deletion blocked: the guest became active during backup.")
            }
            if current.location == .real {
                guard networkReady(vm), let bid = current.installedBundleID,
                      GuestDeletionSafety.validID(bid), bid != Bundle.main.bundleIdentifier,
                      apps.filter({ $0.installedBundleID == bid }).count == 1,
                      !apps.contains(where: { $0.id != current.id && $0.id == bid }) else {
                    throw RealAppDeletion.Failure.notConfirmed
                }
                try await Task.detached { try SideloadService.uninstall(bundleID: bid) }.value
                guard apps.map(\.id) == plan.ids else {
                    throw GuestDeletionSafety.Failure(message: "Application records changed. Local files and record retained.")
                }
            }
            guard !Self.containerIsLoadedOrLaunching(current.id) else {
                throw GuestDeletionSafety.Failure(message: "Deletion blocked: the guest became active before local removal.")
            }
            try removeLocalApp(current, plan: plan)
        } catch {
            self.error = "Deletion did not complete. The application record was retained. " + error.localizedDescription
        }
    }

    /// User-confirmed recovery after manual iOS deletion, not a device uninstall.
    /// No absence inference from canOpenURL, connection errors, or missing metadata.
    func forgetRealAppRecord(_ app: ManagedApp, userConfirmed: Bool) {
        guard userConfirmed, containerOperationsAllowed() else { return }
        guard busy == nil, !pendingInstallInProgress, containerReplacementInFlight == nil,
              pending == nil, deletingApps.isEmpty, backupActivities55.isEmpty,
              guestLaunchSigningToken == nil, guestLaunchReservationToken == nil else {
            error = tr("Finish the current operation before removing a record.",
                       "كمّل العملية الحالية قبل إزالة السجل.")
            return
        }
        do {
            guard let current = apps.first(where: { $0.id == app.id }),
                  current.location == .real, app.location == .real,
                  apps.filter({ $0.id == app.id }).count == 1,
                  current.installedBundleID != Bundle.main.bundleIdentifier,
                  current.id != Bundle.main.bundleIdentifier,
                  !Self.containerIsLoadedOrLaunching(current.id) else {
                throw RealAppDeletion.RecordRecoveryFailure.recordsChanged
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            guard try encoder.encode(current) == encoder.encode(app) else {
                throw RealAppDeletion.RecordRecoveryFailure.recordsChanged
            }
            let original = try Data(contentsOf: dbURL)
            let persisted = try JSONDecoder().decode([ManagedApp].self, from: original)
            guard try encoder.encode(persisted) == encoder.encode(apps) else {
                throw RealAppDeletion.RecordRecoveryFailure.recordsChanged
            }
            let remaining = apps.filter { $0.id != current.id }
            // Validate existing sandbox/path safety without deleting any path.
            let plan = try deletionPlan(current.id)
            try GuestDeletionSafety.revalidate(plan)
            let recovery = Self.root.appendingPathComponent("real-app-record-recovery-" + UUID().uuidString + ".json")
            try RealAppDeletion.forgetRecord(userConfirmed: userConfirmed, original: original,
                replacement: try encoder.encode(remaining), database: dbURL, recovery: recovery)
            apps = remaining
            toast = tr("Only the Mirsa record was removed. Files and backups were kept. iPhone installation slots were not checked.",
                       "انشال سجل مرسى فقط. الملفات والنسخ الاحتياطية محفوظة. ما فحصنا أماكن تثبيت التطبيقات على الآيفون.")
        } catch {
            self.error = tr("Record removal did not complete. No app files or backups were deleted. ",
                            "إزالة السجل ما كملت. ما انحذف أي ملف أو نسخة احتياطية. ") + error.localizedDescription
        }
    }

    private func removeLocalApp(_ app: ManagedApp, plan: GuestDeletionSafety.Plan) throws {
        guard apps.map(\.id) == plan.ids else {
            throw GuestDeletionSafety.Failure(message: "Application records changed before deletion.")
        }
        // Checked removals. A partial filesystem failure never silently drops the index.
        try GuestDeletionSafety.removeAndCommit(plan) {
            let remaining = apps.filter { $0.id != app.id }
            let encoded = try JSONEncoder().encode(remaining)
            try encoded.write(to: dbURL, options: .atomic)
            apps = remaining
        }
    }

    // MARK: Self-install (AirCard signed by the user's Apple ID)

    /// Container apps must be signed by the same team as the AirCard that loads
    /// them. This installs a copy of AirCard signed with the user's Apple ID.
    private(set) var selfRenewAccepted = false
    private(set) var selfRenewProfileOnly = false
    func installSelf(vm: AppViewModel?, from source: URL? = nil, feedback: Bool = true,
                     returnWhenAccepted: Bool = false) async {
        selfRenewAccepted = false
        selfRenewProfileOnly = false
        if returnWhenAccepted && (source != nil || Self.isSetupMode || MirsaInstallMode.ownCertificate) {
            error = "Background self-renew requires the installed Mirsa and its paired Apple ID session."
            return
        }
        guard containerOperationsAllowed(), busy == nil, !pendingInstallInProgress,
              containerReplacementInFlight == nil, pending?.replacingContainerID == nil,
              deletingApps.isEmpty else {
            if error == nil { error = "Finish container recovery or the active editor/install/delete operation first." }
            return
        }
        // Gate every supplied update before network, credential, certificate or signing work.
        // Same-build repair uses the running bundle (source == nil), never a stale external archive.
        if !Self.isSetupMode, let source {
            let candidateInfo = NSDictionary(contentsOf: source.appendingPathComponent("Info.plist"))
            let candidate = candidateInfo?["CFBundleVersion"] as? String
            // Downgrade guard: equal/older build, or an older marketing version, never installs.
            guard UpdaterMetadata.acceptsUpdate(remoteBuild: candidate, installedBuild: MirsaUpdater.currentBuild,
                    remoteVersion: candidateInfo?["CFBundleShortVersionString"] as? String,
                    installedVersion: MirsaUpdater.currentVersion) else {
                error = tr("The update is not newer than this copy.", "التحديث مو أحدث من نسختك.")
                return
            }
        }
        // Nested calls (updater) keep the outer request; direct taps own key "self" (prepare/sign/install, not cancellable).
        let selfToken = InstallTracker.shared.begin(key: "self", phase: .installing)
        defer { InstallTracker.shared.end(selfToken) }
        if MirsaInstallMode.ownCertificate {
            guard busy == nil else { error = Self.busyMessage(); return }
            busy = personalText("Signing for OTA…", "عم يوقّع لتثبيت OTA…")
            defer { busy = nil }
            do { try await CertificateOTA.install(source: source ?? Bundle.main.bundleURL) }
            catch { self.error = error.localizedDescription }
            return
        }

        MirsaInstallActivity.shared.setPhase(.signing, title: "Mirsa")
        var activitySucceeded = false
        let operation = MirsaOperationProgress.shared.begin(appID: "com.alaa.mirsa", phase: .signing)
        var operationOutcome: MirsaCompletionFeedback.Outcome = .failure
        defer {
            MirsaInstallActivity.shared.finish(success: activitySucceeded)
            MirsaOperationProgress.shared.finish(operation)
            if feedback {
                MirsaCompletionFeedback.shared.finish(operationID: operation,
                    outcome: activitySucceeded ? .success : operationOutcome)
            }
        }
        // Only this exact installed-self intent skips the upload Wi-Fi gate.
        // Supplied updates, setup and certificate OTA keep their existing routes.
        let profileOnlySelfRenewal = source == nil && !Self.isSetupMode && !MirsaInstallMode.ownCertificate
        guard await realAppNetworkReady(vm, selfUpdate: true,
                                        profileOnlySelfRenewal: profileOnlySelfRenewal) else {
            if errorOffersLocalDevVPN {
                do {
                    // The updater deletes its extraction when this failed attempt returns.
                    // Retain an independent copy until the callback retry finishes.
                    let retained = try source.map { try VPNRetrySource(source: $0) }
                    vpnRetry = { [weak self, weak vm, retained] in
                        await self?.installSelf(vm: vm, from: retained?.app, feedback: feedback, returnWhenAccepted: returnWhenAccepted)
                    }
                } catch { self.error = error.localizedDescription }
            }
            return
        }
        guard !containerJITInProgress, busy == nil else { error = Self.busyMessage(); return }
        guard await ensureSession() else { return }
        guard containerOperationsAllowed(), busy == nil else { return }
        busy = L.t("busy.installing"); progress = 0
        defer { busy = nil }
        let fm = FileManager.default
        guard let ownership = "swift-self".withCString({ MirsaInstallOwnedCreate($0) }) else {
            let reason = MirsaInstallOwnedLastError().map { String(cString: $0) } ?? "unknown"
            error = "Self install stopped: trusted install ownership is unavailable (\(reason))."
            return
        }
        defer { _ = MirsaInstallOwnedFinish(ownership) }
        guard let ownedPath = MirsaInstallOwnedPath(ownership) else { return }
        let tmp = URL(fileURLWithPath: String(cString: ownedPath), isDirectory: true)
        let copy = tmp.appendingPathComponent("Mirsa.app", isDirectory: true)
        do {
            try fm.copyItem(at: source ?? Bundle.main.bundleURL, to: copy)
            // The executing app, not the downloaded build, names an update.
            // Native paired Lookup must corroborate every node before signing.
            try SelfInstallIdentity44.prepare(copy: copy, running: Bundle.main.bundleURL,
                runningID: Bundle.main.bundleIdentifier, setup: Self.isSetupMode,
                team: account?.teamID)
            let plistURL = copy.appendingPathComponent("Info.plist")
            guard let info = NSMutableDictionary(contentsOf: plistURL) else {
                throw SideloadError.message("Self install stopped: main metadata is unavailable.")
            }
            info["CFBundleDisplayName"] = "Mirsa"
            info["CFBundleName"] = "Mirsa"
            info.removeObject(forKey: "MirsaSetupMode")
            info["CFBundleURLTypes"] = LocalDevVPNRoute.mainURLTypes(
                info["CFBundleURLTypes"] as? [[String: Any]] ?? [])
            if source != nil, let bg = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") {
                info["BGTaskSchedulerPermittedIdentifiers"] = bg
            }
            guard info.write(to: plistURL, atomically: true) else {
                throw SideloadError.message("Self install stopped: metadata could not be saved.")
            }
            // Never carry an old handoff along; Setup writes a fresh one.
            try? fm.removeItem(at: copy.appendingPathComponent(Self.handoffName))
            try? fm.removeItem(at: copy.appendingPathComponent(Self.handoffPairingName))
            // The a-Shell installer's one-time handoff key belongs to that install only.
            try? fm.removeItem(at: copy.appendingPathComponent("MirsaInstallHandoff.plist"))
            if Self.isSetupMode {
                let kc = Keychain.exportAll()
                if let d = try? JSONSerialization.data(withJSONObject: kc) {
                    try d.write(to: copy.appendingPathComponent(Self.handoffName))
                }
                let pf = PairingController.pairingFilePath()
                if fm.fileExists(atPath: pf) {
                    try? fm.copyItem(at: URL(fileURLWithPath: pf), to: copy.appendingPathComponent(Self.handoffPairingName))
                }
            }
            // Exact build receipt is written only for replacing this app, never
            // for installing other apps. Keep it across process death, not errors.
            let defaults = UserDefaults.standard
            let target = NSDictionary(contentsOf: plistURL)?["CFBundleVersion"] as? String
            defaults.set(target, forKey: "mirsa.install.selfTargetBuild")
            defaults.set(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                         forKey: "mirsa.install.selfPreviousBuild")
            defer {
                defaults.removeObject(forKey: "mirsa.install.selfTargetBuild")
                defaults.removeObject(forKey: "mirsa.install.selfPreviousBuild")
            }
            let path = copy.path
            let selfIntent = Self.isSetupMode ? "setupInstall45" : (source == nil ? (returnWhenAccepted ? "selfRenew60" : "selfRenew54") : "updateInstall")
            let o = try await Task.detached {
                try SideloadService.install(appPath: path, explicitIntent: selfIntent) { f, stage in
                    Task { @MainActor in
                        // The bridge mixes fixed milestones and transport callbacks under
                        // the same stage label. Keep icons indeterminate, never show synthetic %.
                        MirsaOperationProgress.shared.update(operation,
                            phase: stage == "Installing" || stage == "Done" ? .installing : .signing,
                            fraction: nil)
                        // Publish only visible steps: AppsStore is observed by most screens.
                        if f <= 0 || f >= 1 || abs(AppsStore.shared.progress - f) >= 0.005 { AppsStore.shared.progress = f }
                        if stage == "Installing", f == 0.5 { MirsaInstallActivity.shared.setPhase(.installing) }
                        MirsaInstallActivity.shared.updateProgress(f)
                    }
                }
            }.value
            if o["profile_only"] as? Bool == true {
                guard source == nil, !Self.isSetupMode,
                      o["bundle_id"] as? String == Bundle.main.bundleIdentifier,
                      let expiry = o["expires"] as? Double, expiry.isFinite,
                      expiry > Date().timeIntervalSince1970 else {
                    throw SideloadError.message("Self-renewal profile result is invalid.")
                }
                ownExpiry = Date(timeIntervalSince1970: expiry)
                UserDefaults.standard.set([
                    "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
                    "bundle": Bundle.main.bundleIdentifier ?? "",
                    "expiry": expiry
                ], forKey: "mirsa.selfRenew.profileReceipt")
                MirsaSelfRenewReceipt.clearPending()
                selfRenewProfileOnly = true
                selfRenewAccepted = true
                installedSelfBundleID = o["bundle_id"] as? String
                needsRepair = false
                activitySucceeded = true
                return
            }
            if returnWhenAccepted {
                guard o["install_accepted"] as? Bool == true else {
                    throw SideloadError.message("The device did not acknowledge self-renewal.")
                }
                selfRenewAccepted = true
                installedSelfBundleID = o["bundle_id"] as? String
                return
            }
            installedSelfBundleID = o["bundle_id"] as? String
            needsRepair = false
            toast = L.f("toast.installed", "Mirsa")
            activitySucceeded = true
        } catch { operationOutcome = MirsaCompletionFeedback.outcome(for: error)
            self.error = Self.withNextStep(Self.friendly(error)) }
    }

    /// Turn the raw connection error into something readable, keeping the detail.
    static func friendly(_ error: Error) -> String {
        let raw = error.localizedDescription
        if let failure = DeviceConnectionFailure(raw) {
            return L.t("err.device") + "\n\n" + tr(failure.message(arabic: false), failure.message(arabic: true))
        }
        if raw.contains("Device connection failed") || raw.contains("RemoteXPC") || raw.contains("timed out") {
            return L.t("err.device") + "\n\n" + InstallErrorText.sanitize(raw, arabic: L.isArabic, languageCode: L.lang.rawValue)
        }
        return InstallErrorText.sanitize(raw, arabic: L.isArabic, languageCode: L.lang.rawValue)
    }

    // MARK: Launch

    private var guestLaunchToken: UInt64 = 0
    // Signing retains the global busy reservation until the worker actually exits.
    private var guestLaunchSigningToken: UInt64?
    // The debugger/helper lease outlives logical launch cancellation.
    // Do not release busy until the helper reports completed cleanup.
    private var guestLaunchJITToken: UInt64?
    private var guestLaunchJITCancellation: MirsaJITCancellation68?
    var containerJITInProgress: Bool { guestLaunchJITToken != nil }
    private var guestLaunchReservationToken: UInt64?
    func cancelGuestLaunch(background: Bool = false) {
        guestLaunchJITCancellation?.cancel()
        MirsaGuestLaunchCancel(guestLaunchToken, background ? 1 : 0)
        if MirsaGuestLaunchCurrent(guestLaunchToken) == 0,
           guestLaunchReservationToken == guestLaunchToken {
            guestLaunchReservationToken = nil
            if guestLaunchSigningToken == nil, guestLaunchJITToken == nil { busy = nil }
        }
        launchCandidate = nil
    }

    /// Container: hand the app to the loader and relaunch AirCard into it.
    func launch(_ app: ManagedApp) { launch(app, jitTargetHost: nil) }

    func launch(_ app: ManagedApp, jitTargetHost: String?) {
        cancelGuestLaunch()
        guard containerOperationsAllowed(), !pendingInstallInProgress else { return }
        guard guestLaunchJITToken == nil, deletingApps.isEmpty, busy == nil else {
            error = "Finish the current operation before launching an app."
            return
        }
        guard containerReplacementInFlight == nil, pending?.replacingContainerID == nil else {
            error = "Finish or cancel the container editor before launching an app."
            return
        }
        guestLaunchToken = MirsaGuestLaunchBegin()
        let token = guestLaunchToken
        switch app.location {
        case .real:
            guard let bid = app.installedBundleID else { return }
            _ = AppsStore.openInstalledApp(bundleID: bid)
            cancelGuestLaunch()
        case .container:
            if containerTeamMismatch { error = L.t("err.teamMismatch"); return }
            if containerCertMismatch { error = L.t("err.certMismatch"); return }
            // Signed with an older certificate (or never re-signed since Mirsa
            // changed): sign again with the current one before loading it.
            let norm = { (s: String?) in String((s ?? "").uppercased().drop(while: { $0 == "0" })) }
            if let cur = account?.certSerial, !cur.isEmpty,
               (app.signedSerial == nil || norm(app.signedSerial) != norm(cur)) {
                // Claim the launch-signing operation before scheduling its task.
                busy = L.t("busy.signing")
                guestLaunchSigningToken = token
                let signingAccountGeneration = accountGeneration
                Task {
                    defer {
                        if guestLaunchSigningToken == token {
                            guestLaunchSigningToken = nil
                            busy = nil
                        }
                    }
                    let res = await performStagedContainerResign(app, guardGeneration: signingAccountGeneration, launchToken: token)
                    guard !Task.isCancelled, MirsaGuestLaunchCurrent(token) != 0,
                          guestLaunchSigningToken == token,
                          accountGeneration == signingAccountGeneration,
                          UIApplication.shared.applicationState == .active,
                          apps.contains(where: { $0.id == app.id && $0.location == .container }) else { return }
                    if guestLaunchSigningToken == token { guestLaunchSigningToken = nil; busy = nil }
                    switch res.outcome {
                    case .completed:
                        confirmLaunch(res.app, token: token, jitTargetHost: jitTargetHost)
                    case .failed(let reason):
                        cancelGuestLaunch()
                        self.error = reason
                    case .skipped:
                        cancelGuestLaunch()
                    }
                }
                return
            }
            confirmLaunch(app, token: token, jitTargetHost: jitTargetHost)
        }
    }

    func confirmLaunch(_ app: ManagedApp) {
        launch(app)
    }


    private func prepareContainerJIT(_ app: ManagedApp, token: UInt64, targetHost: String) {
        guard MirsaGuestLaunchCurrent(token) != 0 else { return }
        let generation = accountGeneration
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }),
              var presenter = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
            cancelGuestLaunch()
            error = personalText("Return to Mirsa and try again.", "ارجع لمرسى وجرب من جديد.")
            return
        }
        while let presented = presenter.presentedViewController { presenter = presented }
        let pairing: Data
        do {
            let url = URL(fileURLWithPath: PairingController.pairingFilePath())
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let bytes = attributes[.size] as? NSNumber,
                  bytes.int64Value > 0, bytes.int64Value <= 8 * 1024 * 1024 else {
                throw SideloadError.message("Import a valid pairing file before enabling JIT.")
            }
            pairing = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            cancelGuestLaunch()
            self.error = error.localizedDescription
            return
        }
        guestLaunchReservationToken = token
        guestLaunchJITToken = token
        busy = personalText("Enabling container JIT", "تفعيل JIT للحاوية")
        guestLaunchJITCancellation = MirsaJITCoordinator68.enable(
            from: presenter, pairing: pairing, targetHost: targetHost,
            isCurrent: { [weak self] in
                guard let self else { return false }
                return self.guestLaunchJITToken == token &&
                    self.guestLaunchReservationToken == token &&
                    MirsaGuestLaunchCurrent(token) != 0 &&
                    self.accountGeneration == generation &&
                    self.apps.contains(where: { $0.id == app.id && $0.location == .container })
            }) { [weak self] outcome in
            guard let self else { return }
            guard self.guestLaunchJITToken == token else { return }
            self.guestLaunchJITCancellation = nil
            self.guestLaunchJITToken = nil
            let stillReserved = self.guestLaunchReservationToken == token
            if stillReserved { self.guestLaunchReservationToken = nil }
            if self.guestLaunchSigningToken == nil { self.busy = nil }
            guard stillReserved, MirsaGuestLaunchCurrent(token) != 0,
                  self.accountGeneration == generation,
                  UIApplication.shared.applicationState == .active,
                  self.apps.contains(where: { $0.id == app.id && $0.location == .container }) else {
                self.cancelGuestLaunch()
                return
            }
            switch outcome {
            case .ready(let permit):
                guard permit.consume() else {
                    self.cancelGuestLaunch()
                    self.error = personalText("The JIT permission expired. Try again.", "انتهت صلاحية إذن JIT، جرب من جديد.")
                    return
                }
                self.confirmLaunch(app, token: token, oneShotInProcess: true)
            case .cancelled:
                self.cancelGuestLaunch()
            case .unavailable(let reason):
                self.cancelGuestLaunch()
                self.error = reason
            }
        }
    }

    private func confirmLaunch(_ app: ManagedApp, token: UInt64, jitTargetHost: String? = nil, oneShotInProcess: Bool = false) {
        guard !Task.isCancelled, MirsaGuestLaunchCurrent(token) != 0 else { return }
        guard containerOperationsAllowed(), !pendingInstallInProgress else { return }
        guard guestLaunchJITToken == nil, deletingApps.isEmpty, busy == nil else {
            error = "Finish the current operation before launching an app."
            return
        }
        guard containerReplacementInFlight == nil, pending?.replacingContainerID == nil else {
            error = "Finish or cancel the container editor before launching an app."
            return
        }
        if let targetHost = jitTargetHost {
            prepareContainerJIT(app, token: token, targetHost: targetHost)
            return
        }
        do {
            let lease = try PortableBackup43Ownership.shared.beginMutation()
            defer { PortableBackup43Ownership.shared.endMutation(lease) }
            if !UserDefaults.standard.bool(forKey: "mirsa.containerTweaks.safeMode") {
                _ = try MirsaContainerTweaks.folder(Self.tweaksFolder(for: app.id, global: false), create: true)
                _ = try MirsaContainerTweaks.folder(Self.tweaksFolder(for: app.id, global: true), create: true)
            }
        } catch {
            self.error = error.localizedDescription
            cancelGuestLaunch()
            return
        }
        launchCandidate = nil
        MirsaTelemetryStore.shared.recordLaunchAttempt(bundleID: app.id)
        guard UIApplication.shared.applicationState == .active,
              apps.contains(where: { $0.id == app.id && $0.location == .container }),
              MirsaGuestLaunchCommit(token) != 0 else { cancelGuestLaunch(); return }
        guestLaunchReservationToken = token
        busy = L.t("busy.launching")
        let d = UserDefaults.standard
        d.removeObject(forKey: "aircard.guest.lastError")
        if oneShotInProcess || d.bool(forKey: "mirsa.debug.inProcessGuestLaunch") {
            d.synchronize()
            let rc = Self.appDir(app.id).path.withCString { bundleC in
                Self.dataDir(app.id).path.withCString { dataC in
                    MirsaGuestLaunchNow(bundleC, dataC)
                }
            }
            busy = nil
            if rc != 0 {
                self.error = self.lastLaunchError ?? tr("Failed to launch \(app.name).", "تعذّر فتح \(app.name).")
                cancelGuestLaunch()
            }
            return
        }

        d.set(String(token), forKey: "aircard.guest.launchOwner")
        d.set(Self.appDir(app.id).path, forKey: "aircard.guest.bundlePath")
        d.set(Self.dataDir(app.id).path, forKey: "aircard.guest.dataPath")
        d.set(Date().timeIntervalSince1970, forKey: "aircard.guest.launchRequestedAt")
        d.synchronize()

        if MirsaRelaunchSelf(token) != 0 {
            Task { @MainActor in
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                guard MirsaGuestLaunchCurrent(token) != 0 else { return }
                self.relaunchViaNotification(app, token: token)
            }
            return
        }
        relaunchViaNotification(app, token: token)
    }

    private func relaunchViaNotification(_ app: ManagedApp, token: UInt64) {
        guard MirsaGuestLaunchCurrent(token) != 0 else { return }
        // Last-resort fallback: a notification the user taps to come back.
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            Task { @MainActor in
                guard MirsaGuestLaunchCurrent(token) != 0 else { return }
                guard granted else {
                    self.error = tr("Allow notifications in Settings so Mirsa can switch into \(app.name), or tap the Mirsa icon after closing.",
                                    "فعّل الإشعارات من الإعدادات ليقدر مرسى يبدّل إلى \(app.name)، أو افتح مرسى مباشرة.")
                    self.cancelGuestLaunch()
                    return
                }
                let c = UNMutableNotificationContent()
                c.title = "Mirsa"
                c.body = L.f("notif.tap", app.name)
                let identifier = "aircard.guest.relaunch." + String(token)
                let req = UNNotificationRequest(identifier: identifier, content: c,
                    trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false))
                guard MirsaGuestLaunchCurrent(token) != 0 else { return }
                center.add(req) { error in
                    Task { @MainActor in
                        guard MirsaGuestLaunchCurrent(token) != 0 else {
                            center.removePendingNotificationRequests(withIdentifiers: [identifier])
                            return
                        }
                        guard error == nil else { self.cancelGuestLaunch(); return }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            guard MirsaGuestLaunchCurrent(token) != 0 else { return }
                            UIControl().sendAction(NSSelectorFromString("suspend"), to: UIApplication.shared, for: nil)
                            guard MirsaGuestLaunchCurrent(token) != 0 else { return }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                                guard MirsaGuestLaunchCurrent(token) != 0 else { return }
                                exit(0)
                            }
                        }
                    }
                }
            }
        }
    }

    /// Last loader error (set by GuestLoader.m when dlopen fails).
    var lastLaunchError: String? { UserDefaults.standard.string(forKey: "aircard.guest.lastError") }

    static func openInstalledApp(bundleID: String) -> Bool {
        guard let cls: AnyObject = NSClassFromString("LSApplicationWorkspace"),
              let ws = cls.perform(NSSelectorFromString("defaultWorkspace"))?.takeUnretainedValue() as? NSObject
        else { return false }
        let sel = NSSelectorFromString("openApplicationWithBundleID:")
        guard ws.responds(to: sel) else { return false }
        return ws.perform(sel, with: bundleID) != nil
    }

    // MARK: Background refresh

    nonisolated static func registerBackgroundTask() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: bgTaskID, using: nil) { task in
            let work = Task { @MainActor in
                if GitHubWatcher.shared.autoInstall { await GitHubWatcher.shared.checkAll(install: true) }
                await AutoUpdateRunner.runAll(vm: AppViewModel.shared)
                await MirsaAIController.shared.backgroundTick()
                let store = AppsStore.shared
                let result: MirsaRenewalResult?
                if store.autoRefresh, !Task.isCancelled, let vm = AppViewModel.shared {
                    _ = await MirsaTokenHandoff.shared.restoreForBackgroundRenewal()
                    result = await MirsaRenewalCoordinator.run(store: store, vm: vm, withinDays: 2)
                } else { result = nil }
                AppsStore.shared.scheduleBackgroundRefresh()
                task.setTaskCompleted(success: !Task.isCancelled && (result?.succeeded ?? !AppsStore.shared.autoRefresh))
            }
            task.expirationHandler = { work.cancel() }
        }
    }

    func scheduleBackgroundRefresh() {
        scheduleExpiryReminders()
        let aiNext = MirsaAIController.shared.nextScheduleDate()
        guard (autoRefresh && (!apps.isEmpty || ownExpiry != nil)) || !GitHubWatcher.shared.sources.isEmpty || aiNext != nil else { return }
        let req = BGProcessingTaskRequest(identifier: Self.bgTaskID)
        req.requiresNetworkConnectivity = true
        // Aim for ~2 days before the soonest expiry; iOS decides the exact time.
        let soon = nextRenewal?.addingTimeInterval(-2 * 86_400) ?? Date().addingTimeInterval(86_400)
        let earliest = [soon, aiNext ?? soon].min() ?? soon
        req.earliestBeginDate = max(Date().addingTimeInterval(600), earliest)
        try? BGTaskScheduler.shared.submit(req)
    }
}

@_silgen_name("MirsaInstallOwnedCreate")
private func MirsaInstallOwnedCreate(_ operation: UnsafePointer<CChar>) -> UnsafeMutableRawPointer?
@_silgen_name("MirsaInstallOwnedPath")
private func MirsaInstallOwnedPath(_ handle: UnsafeMutableRawPointer) -> UnsafePointer<CChar>?
@_silgen_name("MirsaInstallOwnedFinish")
private func MirsaInstallOwnedFinish(_ handle: UnsafeMutableRawPointer) -> Int32
@_silgen_name("MirsaInstallOwnedLastError")
private func MirsaInstallOwnedLastError() -> UnsafePointer<CChar>?

@_silgen_name("MirsaKernelCheck")
func MirsaKernelCheck(_ path: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

@_silgen_name("MirsaRelaunchSelf")
func MirsaRelaunchSelf(_ token: UInt64) -> Int32
@_silgen_name("MirsaGuestLaunchNow")
func MirsaGuestLaunchNow(_ bundlePath: UnsafePointer<CChar>, _ dataPath: UnsafePointer<CChar>) -> Int32

@_silgen_name("MirsaGuestLaunchBegin")
func MirsaGuestLaunchBegin() -> UInt64
@_silgen_name("MirsaGuestLaunchCurrent")
func MirsaGuestLaunchCurrent(_ token: UInt64) -> Int32
@_silgen_name("MirsaGuestLaunchCommit")
func MirsaGuestLaunchCommit(_ token: UInt64) -> Int32
@_silgen_name("MirsaGuestLaunchCancel")
func MirsaGuestLaunchCancel(_ token: UInt64, _ background: Int32)

@_silgen_name("MirsaProcessFlags")
func MirsaProcessFlags() -> UnsafeMutablePointer<CChar>?
// Manual recovery only. Never called by launch, renewal, or cleanup.
enum MirsaGuestNotesRepair {
    struct Plan: Identifiable {
        let id = UUID()
        let root: URL
        let files: [String]
        var restores: [String: String] = [:]
        var restoring: Bool { !restores.isEmpty }
    }
    private struct Receipt: Codable {
        let root: String
        let original: String
        let quarantined: String
    }
    // Host preferences, not guest-auth/session files or a guest-supplied manifest.
    private static let receiptKey = "mirsa.notesRepair.quarantines54"
    private static let suffix = ".mirsa-quarantine-"

    private static func receipts() throws -> [Receipt] {
        guard let data = UserDefaults.standard.data(forKey: receiptKey) else { return [] }
        return try JSONDecoder().decode([Receipt].self, from: data)
    }
    private static func save(_ receipts: [Receipt]) throws {
        UserDefaults.standard.set(try JSONEncoder().encode(receipts), forKey: receiptKey)
        guard UserDefaults.standard.synchronize() else { throw CocoaError(.fileWriteUnknown) }
    }
    private static func safe(_ relative: String, root: URL) -> URL? {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              root.resolvingSymlinksInPath().standardizedFileURL == root.standardizedFileURL else { return nil }
        var url = root
        for part in parts {
            url.appendPathComponent(String(part))
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType != .typeSymbolicLink else { return nil }
        }
        return url
    }
    private static func numeric(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 32 && name.utf8.allSatisfy { $0 >= 48 && $0 <= 57 }
    }
    static func eligible(_ relative: String) -> Bool {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 5, parts[0] == "Library", parts[1] == "Application Support",
              numeric(parts[2]), parts[3] == "Notes", parts[4].hasSuffix(".plist"),
              parts[4].count > 6, !parts[4].hasPrefix("."), !parts[4].contains("\\") else { return false }
        let name = parts[4].lowercased()
        let forbidden = ["cookie", "session", "keychain", "credential", "token", "auth", "login", "preferences", "quarantine"]
        return !forbidden.contains(where: { name.contains($0) })
    }
    private static func canonicalRoot(_ root: URL) throws -> URL {
        guard (try FileManager.default.attributesOfItem(atPath: root.path))[.type] as? FileAttributeType == .typeDirectory else {
            throw CocoaError(.fileReadNoPermission)
        }
        return root.resolvingSymlinksInPath().standardizedFileURL
    }
    static func preview(root: URL) throws -> Plan {
        let fm = FileManager.default
        let root = try canonicalRoot(root)
        guard let base = safe("Library/Application Support", root: root) else { return Plan(root: root, files: []) }
        var files: [String] = []
        // Inspect exactly numeric-account/Notes/*.plist, not opaque directories,
        // unrelated caches, databases, preferences or descendants of Notes.
        for account in try fm.contentsOfDirectory(atPath: base.path) where numeric(account) {
            let relativeNotes = "Library/Application Support/" + account + "/Notes"
            guard let notes = safe(relativeNotes, root: root),
                  (try fm.attributesOfItem(atPath: notes.path))[.type] as? FileAttributeType == .typeDirectory else { continue }
            for name in try fm.contentsOfDirectory(atPath: notes.path) {
                let relative = relativeNotes + "/" + name
                if eligible(relative), let file = safe(relative, root: root),
                   (try fm.attributesOfItem(atPath: file.path))[.type] as? FileAttributeType == .typeRegular {
                    files.append(relative)
                }
            }
        }
        return Plan(root: root, files: files.sorted())
    }
    static func quarantine(_ plan: Plan) throws -> Int {
        guard !plan.restoring else { return 0 }
        let fm = FileManager.default
        let stamp = String(Int64(Date().timeIntervalSince1970 * 1000))
        var owned = try receipts()
        var count = 0
        for relative in plan.files {
            guard eligible(relative), let source = safe(relative, root: plan.root),
                  (try fm.attributesOfItem(atPath: source.path))[.type] as? FileAttributeType == .typeRegular else { continue }
            let renamed = relative + suffix + stamp
            let target = plan.root.appendingPathComponent(renamed)
            guard !fm.fileExists(atPath: target.path) else { throw CocoaError(.fileWriteFileExists) }
            // Persist ownership/undo intent before a same-directory atomic rename.
            // No contents are read, copied, removed or overwritten.
            owned.append(Receipt(root: plan.root.path, original: relative, quarantined: renamed))
            try save(owned)
            try fm.moveItem(at: source, to: target)
            count += 1
        }
        return count
    }
    static func previewRestore(root: URL) throws -> Plan {
        let root = try canonicalRoot(root)
        let fm = FileManager.default
        var restores: [String: String] = [:]
        for receipt in try receipts() where receipt.root == root.path && eligible(receipt.original) {
            let prefix = receipt.original + suffix
            guard receipt.quarantined.hasPrefix(prefix), numeric(String(receipt.quarantined.dropFirst(prefix.count))),
                  let source = safe(receipt.quarantined, root: root),
                  (try fm.attributesOfItem(atPath: source.path))[.type] as? FileAttributeType == .typeRegular,
                  safe(String(receipt.original.split(separator: "/").dropLast().joined(separator: "/")), root: root) != nil,
                  !fm.fileExists(atPath: root.appendingPathComponent(receipt.original).path) else { continue }
            // Restore only this tool's recorded renames, never filename guesses.
            restores[receipt.original] = receipt.quarantined
        }
        return Plan(root: root, files: restores.keys.sorted(), restores: restores)
    }
    static func restore(_ plan: Plan) throws -> Int {
        let fm = FileManager.default
        var owned = try receipts()
        var count = 0
        for relative in plan.files {
            guard eligible(relative), let renamed = plan.restores[relative],
                  owned.contains(where: { $0.root == plan.root.path && $0.original == relative && $0.quarantined == renamed }),
                  let source = safe(renamed, root: plan.root),
                  (try fm.attributesOfItem(atPath: source.path))[.type] as? FileAttributeType == .typeRegular,
                  safe(String(relative.split(separator: "/").dropLast().joined(separator: "/")), root: plan.root) != nil else { continue }
            let target = plan.root.appendingPathComponent(relative)
            guard !fm.fileExists(atPath: target.path) else { continue }
            try fm.moveItem(at: source, to: target)
            owned.removeAll { $0.root == plan.root.path && $0.original == relative && $0.quarantined == renamed }
            try save(owned)
            count += 1
        }
        return count
    }
}

// Keep the existing UI route, but use the bounded no-follow metadata exporter.
// It resolves its root from the pre-guest native host anchor, never the active HOME.
enum MirsaGuestFileInventory {
    static func export(bundleID: String, guestRoot: URL) throws -> URL {
        try MirsaGuestFileInventory55.export(bundleID: bundleID, guestRoot: guestRoot)
    }
}


// MARK: - Runtime tweak packages
extension AppsStore {
    static func tweaksFolder(for id: String, global: Bool) -> URL {
        guard GuestDeletionSafety.validID(id) else {
            return hostSandboxRoot.appendingPathComponent(".mirsa-invalid-container", isDirectory: true)
        }
        let base = global ? hostSandboxRoot.appendingPathComponent("Documents", isDirectory: true) : dataDir(id)
        return MirsaContainerCleanup.canonicalHostContainerURL(base).appendingPathComponent("Tweaks", isDirectory: true)
    }

    func toggleContainerTweak(_ item: MirsaContainerTweaks.Item, enabled: Bool, app: ManagedApp, global: Bool) throws {
        guard GuestDeletionSafety.validID(app.id), app.location == .container,
              containerOperationsAllowed(), busy == nil, pending == nil, !pendingInstallInProgress,
              deletingApps.isEmpty, guestLaunchSigningToken == nil, guestLaunchReservationToken == nil,
              !Self.containerIsLoadedOrLaunching(app.id) else {
            throw SideloadError.message("Finish the current operation and close the container first.")
        }
        let lease = try PortableBackup43Ownership.shared.beginMutation()
        defer { PortableBackup43Ownership.shared.endMutation(lease) }
        try MirsaContainerTweaks.setEnabled(enabled, item: item, root: Self.tweaksFolder(for: app.id, global: global))
    }

    func removeContainerTweak(_ item: MirsaContainerTweaks.Item, app: ManagedApp, global: Bool) throws {
        guard GuestDeletionSafety.validID(app.id), app.location == .container,
              containerOperationsAllowed(), busy == nil, pending == nil, !pendingInstallInProgress,
              deletingApps.isEmpty, guestLaunchSigningToken == nil, guestLaunchReservationToken == nil,
              !Self.containerIsLoadedOrLaunching(app.id) else {
            throw SideloadError.message("Finish the current operation and close the container first.")
        }
        let lease = try PortableBackup43Ownership.shared.beginMutation()
        defer { PortableBackup43Ownership.shared.endMutation(lease) }
        try MirsaContainerTweaks.remove(item, root: Self.tweaksFolder(for: app.id, global: global))
    }

    func importContainerTweak(_ source: URL, app: ManagedApp, global: Bool) async throws {
        guard GuestDeletionSafety.validID(app.id), app.location == .container,
              containerOperationsAllowed(), busy == nil, pending == nil, !pendingInstallInProgress,
              deletingApps.isEmpty, guestLaunchSigningToken == nil, guestLaunchReservationToken == nil,
              !Self.containerIsLoadedOrLaunching(app.id),
              apps.contains(where: { $0.id == app.id && $0.location == .container }) else {
            throw SideloadError.message("Finish the current operation and close the container first.")
        }
        let lease = try PortableBackup43Ownership.shared.beginMutation()
        defer { PortableBackup43Ownership.shared.endMutation(lease) }
        let generation = accountGeneration
        busy = personalText("Preparing tweak", "تجهيز التويك")
        defer { busy = nil }
        guard await ensureSession(), generation == accountGeneration else {
            throw SideloadError.message("Sign in with your Apple ID before importing a tweak.")
        }
        let workspace = try MirsaManagedTmp.begin("container-tweak")
        defer { MirsaManagedTmp.end(workspace) }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let liveApp = Self.appDir(app.id)
        let root = Self.tweaksFolder(for: app.id, global: global)
        let displayName = source.lastPathComponent
        let hostID = Bundle.main.bundleIdentifier ?? ""
        guard !hostID.isEmpty else { throw SideloadError.message("Host identity is unavailable.") }
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let attributes = try fm.attributesOfItem(atPath: source.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  ((attributes[.size] as? NSNumber)?.int64Value ?? Int64.max) <= 64 * 1024 * 1024,
                  source.pathExtension.lowercased() == "dylib" else {
                throw SideloadError.message("Choose a single .dylib file of at most 64 MiB.")
            }
            let infoURL = liveApp.appendingPathComponent("Info.plist")
            guard let info = NSDictionary(contentsOf: infoURL),
                  let executable = info["CFBundleExecutable"] as? String,
                  !executable.isEmpty, executable == URL(fileURLWithPath: executable).lastPathComponent else {
                throw SideloadError.message("The container executable is unavailable.")
            }
            let stage = workspace.appendingPathComponent("TweakSigning.app", isDirectory: true)
            try fm.createDirectory(at: stage, withIntermediateDirectories: false)
            try fm.copyItem(at: infoURL, to: stage.appendingPathComponent("Info.plist"))
            try fm.copyItem(at: liveApp.appendingPathComponent(executable), to: stage.appendingPathComponent(executable))
            // Work only on an isolated app skeleton. The live container is never edited.
            let input = workspace.appendingPathComponent(MirsaContainerTweaks.entry)
            try fm.copyItem(at: source, to: input)
            try IPAEditorService.run("inject", input: stage, executable: executable, libraries: [input])
            _ = try SideloadService.containerSign(appDir: stage.path)
        }.value
        try Task.checkCancellation()
        guard generation == accountGeneration, apps.contains(where: { $0.id == app.id && $0.location == .container }),
              !Self.containerIsLoadedOrLaunching(app.id) else {
            throw SideloadError.message("The account or container changed. Import again.")
        }
        let frameworks = workspace.appendingPathComponent("TweakSigning.app/Frameworks", isDirectory: true)
        try MirsaContainerTweaks.publish(frameworks: frameworks, name: displayName, root: root)
    }
}
