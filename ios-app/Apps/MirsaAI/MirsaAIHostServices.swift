import CryptoKit
import Foundation
import ZIPFoundation

// MARK: - Tool outcomes & shared models

/// Result of one tool call. `summary` and `json` are strictly redacted: no paths,
/// tokens, profiles, emails, UDIDs or container data.
struct MirsaAIToolOutcome: Equatable, Sendable {
    var ok: Bool
    var summary: String
    var json: String

    init(ok: Bool, summary: String, json: String) {
        self.ok = ok
        self.summary = summary
        self.json = json
    }

    init(ok: Bool, summary: String, payload: [String: Any]) {
        var object = payload
        object["status"] = ok ? "succeeded" : "failed"
        self.init(ok: ok, summary: summary, json: MirsaAIJSON.string(object))
    }

    static func success(_ summary: String, payload: [String: Any] = [:]) -> MirsaAIToolOutcome {
        MirsaAIToolOutcome(ok: true, summary: summary, payload: payload)
    }

    static func failure(_ summary: String, payload: [String: Any] = [:]) -> MirsaAIToolOutcome {
        MirsaAIToolOutcome(ok: false, summary: summary, payload: payload)
    }
}

enum MirsaAIRenewTarget: Equatable, Sendable {
    case all
    case mirsa
    case app(String)
}

struct MirsaAIBackupGateResult: Equatable, Sendable {
    let ok: Bool
    let summary: String
}

struct MirsaAIBackupSummary: Codable, Equatable, Identifiable, Sendable {
    var appID: String
    var appName: String
    var fileName: String
    var date: Date
    var sizeBytes: Int64
    var isPartial: Bool
    var id: String { "\(appID)/\(fileName)" }
}

struct MirsaAICrashLogEntry: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var bundleID: String
    var appName: String
    var date: Date?
    var reason: String
    var redactedText: String
    var diagnosis: [String]
    var offendingImage: String?
}

struct MirsaAITransferRecord: Codable, Equatable, Identifiable, Sendable {
    var id: String { fileName }
    var fileName: String
    var bundleID: String
    var appName: String
    var sizeBytes: Int64
    var sha256: String
    var createdAt: Date
}

// MARK: - Host services abstraction (thin adapters over existing Mirsa services)

/// Every method maps to an existing Mirsa service or AppIntent path; signing and
/// renewal logic is never re-implemented here.
@MainActor
protocol MirsaAIHostServices: AnyObject {
    func listContainers() async -> MirsaAIToolOutcome
    func renew(_ target: MirsaAIRenewTarget) async -> MirsaAIToolOutcome
    func installIPA(url: URL, asReal: Bool, replaceAppID: String?) async -> MirsaAIToolOutcome
    func backupContainer(appID: String) async -> MirsaAIToolOutcome
    func automaticPreChangeBackup(appID: String) async -> MirsaAIBackupGateResult
    func restoreBackup(appID: String, fileName: String) async -> MirsaAIToolOutcome
    func xrayIPA(url: URL) async -> MirsaAIToolOutcome
    func diffIPA(oldURL: URL, newURL: URL) async -> MirsaAIToolOutcome
    func deleteContainer(appID: String) async -> MirsaAIToolOutcome
    func storageReport(appID: String) async -> MirsaAIToolOutcome
    func cleanupCaches(appID: String) async -> MirsaAIToolOutcome
    func transferContainer(appID: String) async -> MirsaAIToolOutcome
    func crashLogs() async -> [MirsaAICrashLogEntry]
    func crashLogText(id: String) async -> String?
    func expiryItems() async -> [MirsaAIExpiryItem]
    func backupList() async -> [MirsaAIBackupSummary]
    func preChangeBackupTarget(tool: String, args: [String: String]) async -> String?
    func sourceUpdateAlerts() async -> [MirsaAISourceWatchItem]
    func discardTrashBackup(appID: String, fileName: String) async
}

extension MirsaAIHostServices {
    func backupList() async -> [MirsaAIBackupSummary] { [] }
    func crashLogs() async -> [MirsaAICrashLogEntry] { [] }
    func crashLogText(id: String) async -> String? { nil }
    func expiryItems() async -> [MirsaAIExpiryItem] { [] }
    func preChangeBackupTarget(tool: String, args: [String: String]) async -> String? { nil }
    func sourceUpdateAlerts() async -> [MirsaAISourceWatchItem] { [] }
    func discardTrashBackup(appID: String, fileName: String) async {}
    func automaticPreChangeBackup(appID: String) async -> MirsaAIBackupGateResult {
        MirsaAIBackupGateResult(ok: true, summary: tr("No pre-change backup requested", "ما انطلبت نسخة أمان قبل التغيير"))
    }
}

// MARK: - Live adapters

@MainActor
final class MirsaAILiveServices: MirsaAIHostServices {
    static let shared = MirsaAILiveServices()

    private let store: AppsStore
    /// Recently completed automatic pre-change backups (avoids an immediate second
    /// backup inside the install path when the engine gate already backed up).
    private var lastAutoBackup: [String: Date] = [:]

    init(store: AppsStore = .shared) {
        self.store = store
    }

    private func vm() -> AppViewModel { AppViewModel.shared ?? AppViewModel() }

    // 1. Containers & installed apps (read-only, redacted)
    func listContainers() async -> MirsaAIToolOutcome {
        var rows: [[String: Any]] = []
        for app in store.apps {
            var row: [String: Any] = [
                "name": app.name,
                "bundleID": app.id,
                "version": app.version,
                "location": app.location.rawValue,
                "renewal": Self.renewalLabel(expires: app.expires),
            ]
            if let expires = app.expires {
                row["expiresAt"] = MirsaAIJSON.iso(expires)
                row["daysLeft"] = max(0, Int(ceil(expires.timeIntervalSinceNow / 86_400)))
            }
            rows.append(row)
        }
        var mirsa: [String: Any] = ["name": "Mirsa", "version": Self.hostVersion]
        if let own = store.ownExpiry {
            mirsa["expiresAt"] = MirsaAIJSON.iso(own)
            mirsa["daysLeft"] = max(0, Int(ceil(own.timeIntervalSinceNow / 86_400)))
            mirsa["renewal"] = Self.renewalLabel(expires: own)
        } else {
            mirsa["renewal"] = "unknown"
        }
        let real = store.apps.filter { $0.location == .real }.count
        let containers = store.apps.count - real
        return MirsaAIToolOutcome.success(
            "\(store.apps.count) apps (\(real) installed, \(containers) containers)",
            payload: ["apps": rows, "mirsa": mirsa]
        )
    }

    // 2. Renew single app / all apps / Mirsa itself (existing coordinator + self-renew queue)
    func renew(_ target: MirsaAIRenewTarget) async -> MirsaAIToolOutcome {
        let store = self.store
        let vm = self.vm()
        switch target {
        case .mirsa:
            vm.refreshNetworkStatus()
            guard vm.vpnUp else {
                return .failure(tr5("Enable LocalDevVPN and check your pairing file.", "فعّل LocalDevVPN وتأكد من صحة ملف الاقتران.", de: "LocalDevVPN aktivieren und Kopplungsdatei prüfen.", ckb: "LocalDevVPN چالاک بکە و فایلی هاوتاکردن بپشکنە.", kmr: "LocalDevVPN çalak bike û pelê cotkirinê kontrol bike."))
            }
            guard store.busy == nil else { return .failure("Mirsa is busy. Try again later.") }
            if !SideloadService.isLoggedIn && MirsaTokenHandoff.shared.hasPersistedTokenState {
                _ = await MirsaTokenHandoff.shared.restoreForBackgroundRenewal()
            }
            guard await store.ensureSession() else {
                return .failure(store.error ?? L.t("err.notSignedIn"))
            }
            do {
                try MirsaShortcutSelfRenew61.shared.enqueue(store: store, vm: vm)
            } catch {
                return .failure(String(error.localizedDescription.prefix(200)))
            }
            return .success("Mirsa renewal queued", payload: ["queued": true, "message": MirsaShortcutSelfRenew61.queuedMessage])
        case .all:
            if !SideloadService.isLoggedIn && MirsaTokenHandoff.shared.hasPersistedTokenState {
                _ = await MirsaTokenHandoff.shared.restoreForBackgroundRenewal()
            }
            MirsaAIRenewalLiveActivity.shared.start(title: tr5("Renewing apps", "عم تجدّد التطبيقات", de: "Apps werden erneuert", ckb: "ئەپەکان نوێ دەکرێنەوە", kmr: "App tên nûkirin"))
            _ = await AutoUpdateRunner.runAll(vm: vm, minimumInterval: 0, includeSelf: false)
            let result = await MirsaRenewalCoordinator.run(
                store: store, vm: vm, containerPolicy: .all, includeSelf: true,
                returnWhenSelfAccepted: true, deferSelfUntilReply: true)
            let ok = result.succeeded || (result.pendingSelf && result.failed == 0 && result.skipped == 0)
            let summary = "renew all: \(result.completed)/\(result.attempted) completed"
                + (result.pendingSelf ? ", Mirsa queued" : "")
                + (result.failed > 0 ? ", \(result.failed) failed" : "")
            MirsaAIRenewalLiveActivity.shared.finish(step: ok ? "done" : "failed", completed: result.completed, total: max(result.attempted, result.completed))
            return MirsaAIToolOutcome(ok: ok, summary: summary, payload: [
                "requested": result.requested, "attempted": result.attempted, "completed": result.completed,
                "failed": result.failed, "skipped": result.skipped, "pendingMirsa": result.pendingSelf,
                "message": String(result.message.prefix(400)),
            ])
        case .app(let id):
            vm.refreshNetworkStatus()
            guard vm.vpnUp else {
                return .failure(tr5("Enable LocalDevVPN and check your pairing file.", "فعّل LocalDevVPN وتأكد من صحة ملف الاقتران.", de: "LocalDevVPN aktivieren und Kopplungsdatei prüfen.", ckb: "LocalDevVPN چالاک بکە و فایلی هاوتاکردن بپشکنە.", kmr: "LocalDevVPN çalak bike û pelê cotkirinê kontrol bike."))
            }
            if !SideloadService.isLoggedIn && MirsaTokenHandoff.shared.hasPersistedTokenState {
                _ = await MirsaTokenHandoff.shared.restoreForBackgroundRenewal()
            }
            guard await store.ensureSession() else {
                return .failure(store.error ?? L.t("err.notSignedIn"))
            }
            guard let target = store.apps.first(where: { $0.id == id && $0.location == .real }) else {
                return .failure("App not found as an installed app. Use target all for containers.")
            }
            store.error = nil
            await store.refresh(target, vm: vm)
            if let error = store.error {
                store.error = nil
                return .failure(String(error.prefix(200)))
            }
            return .success("Renewed \(target.name)", payload: ["app": target.name, "bundleID": target.id])
        }
    }

    // 3. Install IPA from URL (existing download + import + commit path, strict backup gate)
    func installIPA(url: URL, asReal: Bool, replaceAppID: String?) async -> MirsaAIToolOutcome {
        guard url.scheme?.lowercased() == "https" else {
            return .failure("IPA URL must use https.")
        }
        guard await store.ensureSession() else {
            return .failure(store.error ?? L.t("err.notSignedIn"))
        }
        let file: URL
        do {
            file = try await store.downloadIPA(from: url, message: tr("Downloading…", "عم ينزّل…"))
        } catch {
            if let error = store.error { store.error = nil; return .failure(String(error.prefix(200))) }
            return .failure(String(error.localizedDescription.prefix(200)))
        }
        defer { try? FileManager.default.removeItem(at: file) }
        await store.importIPA(from: file)
        guard let pending = store.pending else {
            let reason = store.error.map { String($0.prefix(200)) } ?? "The IPA could not be prepared."
            store.error = nil
            return .failure(reason)
        }
        let bundleID = pending.bundleID
        // Mandatory pre-change backup gate, now that the target bundle ID is known.
        if store.apps.contains(where: { $0.id == bundleID }) {
            let recent = lastAutoBackup[bundleID].map { Date().timeIntervalSince($0) < 120 } ?? false
            if !recent {
                let gate = await automaticPreChangeBackup(appID: bundleID)
                if !gate.ok {
                    store.cancelPending()
                    return MirsaAIToolOutcome(ok: false, summary: tr("Pre-change backup failed; install aborted", "نسخة الأمان قبل التغيير فشلت، والتثبيت انلغى"), payload: [
                        "aborted": true, "reason": "backup_failed", "detail": gate.summary,
                    ])
                }
            }
        }
        let location: AppLocation = asReal ? .real : .container
        if location == .container, store.apps.contains(where: { $0.id == bundleID && $0.location == .container }) {
            store.cancelPending()
            MirsaAIRenewalLiveActivity.shared.finish(step: "failed", completed: 0, total: 1)
            return .failure("A container with this bundle ID already exists. Replacing it needs the interactive choice in Mirsa, so nothing was changed.")
        }
        MirsaAIRenewalLiveActivity.shared.start(title: tr5("Installing \(pending.name)", "عم يثبّت \(pending.name)", de: "\(pending.name) wird installiert", ckb: "\(pending.name) دادەمەزرێنرێت", kmr: "\(pending.name) tê sazkirin"))
        let committed = await store.commitPending(to: location, vm: vm())
        MirsaAIRenewalLiveActivity.shared.finish(step: committed ? "done" : "failed", completed: committed ? 1 : 0, total: 1)
        if !committed {
            let reason = store.error.map { String($0.prefix(200)) } ?? "Install did not complete."
            store.error = nil
            return .failure(reason)
        }
        return .success("Installed \(pending.name) \(pending.version)", payload: [
            "bundleID": bundleID, "name": pending.name, "version": pending.version, "location": location.rawValue,
        ])
    }

    // 4. Backup a container (on-device only; metadata/status returned)
    func backupContainer(appID: String) async -> MirsaAIToolOutcome {
        guard let app = store.apps.first(where: { $0.id == appID }) else {
            return .failure("App not found.")
        }
        guard let outcome = await store.backupDataResult(app, quiet: true) else {
            storedError { $0.error = nil }
            return .failure("Backup failed.")
        }
        let size = Self.fileSize(outcome.archive)
        return MirsaAIToolOutcome(ok: outcome.isComplete, summary: outcome.isComplete ? "Backup completed (\(size) bytes)" : "Partial backup saved", payload: [
            "bundleID": appID, "app": app.name, "complete": outcome.isComplete,
            "omittedEntries": outcome.omissions.count, "sizeBytes": size,
        ])
    }

    /// Strict automatic pre-change backup. Any failure (or partial archive) blocks the change.
    func automaticPreChangeBackup(appID: String) async -> MirsaAIBackupGateResult {
        guard let app = store.apps.first(where: { $0.id == appID }) else {
            return MirsaAIBackupGateResult(ok: true, summary: tr("No existing container to back up", "ما في حاوية موجودة لنعملها نسخة"))
        }
        store.error = nil
        guard let outcome = await store.backupDataResult(app, quiet: true), outcome.isComplete else {
            let reason = store.error ?? "The automatic backup did not complete."
            store.error = nil
            return MirsaAIBackupGateResult(ok: false, summary: String(reason.prefix(160)))
        }
        lastAutoBackup[appID] = Date()
        return MirsaAIBackupGateResult(ok: true, summary: tr("Pre-change backup completed", "نسخة الأمان قبل التغيير خلصت"))
    }

    func restoreBackup(appID: String, fileName: String) async -> MirsaAIToolOutcome {
        guard let app = store.apps.first(where: { $0.id == appID }) else {
            return .failure("App not found.")
        }
        guard !fileName.contains("/"), !fileName.contains(".."), fileName.hasSuffix(".zip") else {
            return .failure("Invalid backup file name.")
        }
        guard let backup = store.backups(for: app).first(where: { $0.url.lastPathComponent == fileName }) else {
            return .failure("Backup not found in this container's local backups.")
        }
        store.error = nil
        await store.restoreData(app, from: backup)
        if let error = store.error {
            store.error = nil
            return .failure(String(error.prefix(200)))
        }
        return .success("Restored backup \(fileName) for \(app.name)", payload: [
            "bundleID": appID, "fileName": fileName, "restored": true,
        ])
    }

    // 5. X-Ray inspect an IPA (existing offline inspector, redacted summary)
    func xrayIPA(url: URL) async -> MirsaAIToolOutcome {
        let ipa: URL
        do { ipa = try await MirsaAIIPAInspector.download(url) } catch {
            return .failure(error.localizedDescription)
        }
        defer { try? FileManager.default.removeItem(at: ipa) }
        do {
            let inspected = try MirsaAIIPAInspector.inspect(ipa: ipa)
            let snapshot = inspected.snapshot
            let report = inspected.report
            let risk = MirsaAIIPARisk.scan(snapshot)
            let payload: [String: Any] = [
                "bundleID": snapshot.bundleID,
                "name": snapshot.name,
                "version": snapshot.version,
                "build": snapshot.build,
                "sizeBytes": snapshot.sizeBytes,
                "frameworkCount": snapshot.frameworkNames.count,
                "extensionCount": snapshot.extensionNames.count,
                "dylibCount": snapshot.dylibNames.count,
                "dylibNames": snapshot.dylibNames,
                "privacyKeys": snapshot.privacyKeys,
                "allowsArbitraryLoads": snapshot.allowsArbitraryLoads,
                "tweakStatus": snapshot.tweakStatus,
                "summary": MirsaAISummary.twoSentence(snapshot),
                "xrayFindings": report.findings.map { Self.findingJSON($0.id, $0.severity.rawValue, $0.title, $0.detail) },
                "riskFindings": risk.findings.map { Self.findingJSON($0.code, $0.severity.rawValue, $0.title, $0.detail) },
                "warningCount": report.warningCount + risk.warningCount,
            ]
            return MirsaAIToolOutcome.success(
                "X-Ray \(snapshot.name.isEmpty ? snapshot.bundleID : snapshot.name) \(snapshot.version): \(report.warningCount + risk.warningCount) warnings, tweak status \(snapshot.tweakStatus)",
                payload: payload
            )
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    func diffIPA(oldURL: URL, newURL: URL) async -> MirsaAIToolOutcome {
        var downloaded: [URL] = []
        defer { downloaded.forEach { try? FileManager.default.removeItem(at: $0) } }
        do {
            let oldIPA = try await MirsaAIIPAInspector.download(oldURL)
            downloaded.append(oldIPA)
            let newIPA = try await MirsaAIIPAInspector.download(newURL)
            downloaded.append(newIPA)
            let old = try MirsaAIIPAInspector.inspect(ipa: oldIPA)
            let new = try MirsaAIIPAInspector.inspect(ipa: newIPA)
            let diff = MirsaAIVersionDiffEngine.compare(old: old.snapshot, new: new.snapshot)
            let xrayDiff = MirsaIPAXRayEngine.diff(previous: old.report, current: new.report)
            let payload: [String: Any] = [
                "sameBundle": diff.sameBundle,
                "oldVersion": diff.oldVersion, "newVersion": diff.newVersion,
                "oldBuild": diff.oldBuild, "newBuild": diff.newBuild,
                "sizeDeltaBytes": diff.sizeDeltaBytes,
                "addedDylibs": diff.addedDylibs, "removedDylibs": diff.removedDylibs,
                "addedFrameworks": diff.addedFrameworks, "removedFrameworks": diff.removedFrameworks,
                "addedExtensions": diff.addedExtensions, "removedExtensions": diff.removedExtensions,
                "addedPrivacyKeys": diff.addedPrivacyKeys, "removedPrivacyKeys": diff.removedPrivacyKeys,
                "addedEntitlements": diff.addedEntitlements, "removedEntitlements": diff.removedEntitlements,
                "atsChangedToUnsafe": diff.atsChangedToUnsafe,
                "xrayAtsChangedToUnsafe": xrayDiff.atsChangedToUnsafe,
                "xrayAddedPrivacyKeys": xrayDiff.addedPrivacyKeys,
                "hasChanges": diff.hasChanges,
                "summary": MirsaAIVersionDiffEngine.summary(diff),
            ]
            return .success(MirsaAIVersionDiffEngine.summary(diff), payload: payload)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // Delete through the existing deletion safety gate (which already verifies a backup).
    // A successful delete also records a 7-day soft-delete trash entry for restore.
    func deleteContainer(appID: String) async -> MirsaAIToolOutcome {
        guard let app = store.apps.first(where: { $0.id == appID }) else {
            return .failure("App not found.")
        }
        let latestBackup = store.backups(for: app).first?.url.lastPathComponent
        store.error = nil
        await store.delete(app, vm: vm())
        if let error = store.error {
            store.error = nil
            return .failure(String(error.prefix(200)))
        }
        guard !store.apps.contains(where: { $0.id == appID }) else {
            return .failure("Deletion did not complete.")
        }
        MirsaAITrashStore.shared.softDelete(appID: appID, appName: app.name, backupFileName: latestBackup)
        return .success("Deleted \(app.name)", payload: ["bundleID": appID, "name": app.name, "trashRetentionDays": MirsaAITrashStore.retentionDays])
    }

    // Storage inspector (Documents / Library / Caches / tmp)
    func storageReport(appID: String) async -> MirsaAIToolOutcome {
        guard let app = store.apps.first(where: { $0.id == appID }) else {
            return .failure("App not found.")
        }
        let root = AppsStore.dataDir(appID)
        guard FileManager.default.fileExists(atPath: root.path) else {
            return .failure("This app has no container data folder.")
        }
        let documents = MirsaAIStorage.directorySize(root.appendingPathComponent("Documents", isDirectory: true))
        let libraryAll = MirsaAIStorage.directorySize(root.appendingPathComponent("Library", isDirectory: true))
        let caches = MirsaAIStorage.directorySize(root.appendingPathComponent("Library/Caches", isDirectory: true))
        let tmp = MirsaAIStorage.directorySize(root.appendingPathComponent("tmp", isDirectory: true))
        let total = MirsaAIStorage.directorySize(root)
        let library = max(0, libraryAll - caches)
        let cleanable = caches + tmp
        let items: [[String: Any]] = [
            ["name": "Documents", "bytes": documents, "cleanable": false],
            ["name": "Library", "bytes": library, "cleanable": false],
            ["name": "Caches", "bytes": caches, "cleanable": true],
            ["name": "tmp", "bytes": tmp, "cleanable": true],
        ]
        return MirsaAIToolOutcome.success("\(app.name): \(total) bytes total, \(cleanable) bytes cleanable", payload: [
            "bundleID": appID, "app": app.name, "items": items, "totalBytes": total, "cleanableBytes": cleanable,
            "suggestion": cleanable > 0
                ? "Cleaning Caches and tmp frees \(cleanable) bytes after your approval and an automatic backup."
                : "Nothing to clean: Caches and tmp are empty.",
        ])
    }

    /// Removes only Caches and tmp contents. The engine runs this after approval and a pre-change backup.
    func cleanupCaches(appID: String) async -> MirsaAIToolOutcome {
        guard let app = store.apps.first(where: { $0.id == appID }) else {
            return .failure("App not found.")
        }
        let root = AppsStore.dataDir(appID)
        let targets = [
            root.appendingPathComponent("Library/Caches", isDirectory: true),
            root.appendingPathComponent("tmp", isDirectory: true),
        ]
        let before = targets.reduce(Int64(0)) { $0 + MirsaAIStorage.directorySize($1) }
        var removed = 0
        let fm = FileManager.default
        for dir in targets {
            guard let children = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isSymbolicLinkKey], options: []) else { continue }
            for child in children {
                if (try? child.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { continue }
                do { try fm.removeItem(at: child); removed += 1 } catch { continue }
            }
        }
        let after = targets.reduce(Int64(0)) { $0 + MirsaAIStorage.directorySize($1) }
        let freed = max(0, before - after)
        return MirsaAIToolOutcome(ok: true, summary: "Cleaned \(removed) cache/tmp items, freed \(freed) bytes for \(app.name)", payload: [
            "bundleID": appID, "removedItems": removed, "freedBytes": freed,
        ])
    }

    /// Creates an encrypted local transfer package (device-to-device). Raw container
    /// data stays on this device and is never routed through the relay.
    func transferContainer(appID: String) async -> MirsaAIToolOutcome {
        guard let app = store.apps.first(where: { $0.id == appID && $0.location == .container }) else {
            return .failure("Container not found.")
        }
        let source = AppsStore.dataDir(appID)
        guard FileManager.default.fileExists(atPath: source.path) else {
            return .failure("This container has no data folder to transfer.")
        }
        let fm = FileManager.default
        let transfers = AppsStore.backupsRoot.deletingLastPathComponent().appendingPathComponent("Transfers", isDirectory: true)
        do {
            try fm.createDirectory(at: transfers, withIntermediateDirectories: true)
        } catch {
            return .failure("Could not prepare the local transfers folder.")
        }
        let rootName = MirsaAIStorage.safeName(appID)
        let stamp = Int(Date().timeIntervalSince1970)
        let fileName = "\(rootName)-\(stamp).mirsa-transfer.zip"
        let dest = transfers.appendingPathComponent(fileName)
        let password = String(MirsaAIProtocol.generateMemberToken().dropFirst(MirsaAIProtocol.tokenPrefix.count))
        do {
            try EncryptedZip43.write(tree: source, rootName: rootName, to: dest, password: password, level: .standard)
        } catch {
            return .failure("Encrypted transfer package failed: \(String(error.localizedDescription.prefix(160)))")
        }
        let size = Self.fileSize(dest)
        let digest = MirsaAIStorage.fileSHA256(dest) ?? ""
        let record = MirsaAITransferRecord(fileName: fileName, bundleID: appID, appName: app.name, sizeBytes: size, sha256: digest, createdAt: Date())
        MirsaAITransferVault.shared.record(record, password: password)
        return .success("Encrypted transfer package created (\(size) bytes); stays on this device", payload: [
            "bundleID": appID, "name": app.name, "fileName": fileName, "sizeBytes": size,
            "encrypted": true, "sha256": digest, "relayUsed": false, "requiresPassword": true,
        ])
    }

    // Crash logs (redacted) + deterministic diagnosis
    func crashLogs() async -> [MirsaAICrashLogEntry] {
        MirsaTelemetryStore.shared.allCrashes().map { report in
            MirsaAICrashLogEntry(
                id: report.id,
                bundleID: report.bundleID ?? "",
                appName: report.appName ?? "",
                date: report.date,
                reason: report.readableReason,
                redactedText: MirsaRedactor.shareText(report, redacted: true),
                diagnosis: MirsaAIInsights.diagnose(report),
                offendingImage: MirsaAIInsights.offendingImage(in: report)
            )
        }
    }

    func crashLogText(id: String) async -> String? {
        await crashLogs().first(where: { $0.id == id })?.redactedText
    }

    /// Certificate / installed-app expiries (48h alert source).
    func expiryItems() async -> [MirsaAIExpiryItem] {
        var items: [MirsaAIExpiryItem] = []
        for app in store.apps where app.location == .real {
            if let expires = app.expires {
                items.append(MirsaAIExpiryItem(name: app.name, bundleID: app.id, kind: "app", expiresAt: expires))
            }
        }
        if let own = store.ownExpiry {
            items.append(MirsaAIExpiryItem(name: "Mirsa", bundleID: Bundle.main.bundleIdentifier, kind: "certificate", expiresAt: own))
        }
        if let certs = try? PersonalIdentityVault.savedIdentities() {
            for cert in certs {
                if let expires = cert.expiry {
                    items.append(MirsaAIExpiryItem(name: cert.name, bundleID: cert.bundleID.isEmpty ? nil : cert.bundleID, kind: "certificate", expiresAt: expires))
                }
            }
        }
        return items
    }

    func backupList() async -> [MirsaAIBackupSummary] {
        var rows: [MirsaAIBackupSummary] = []
        for app in store.apps {
            for backup in store.backups(for: app) {
                rows.append(MirsaAIBackupSummary(
                    appID: app.id, appName: app.name,
                    fileName: backup.url.lastPathComponent, date: backup.date,
                    sizeBytes: backup.size, isPartial: backup.url.lastPathComponent.hasSuffix(".partial.zip")
                ))
            }
        }
        return rows.sorted { $0.date > $1.date }
    }

    func preChangeBackupTarget(tool: String, args: [String: String]) async -> String? {
        switch tool {
        case MirsaAITools.installIPA, MirsaAITools.deleteContainer, MirsaAITools.cleanupCaches, MirsaAITools.restoreBackup:
            if let app = args["app"], store.apps.contains(where: { $0.id == app }) { return app }
            return nil
        default:
            return nil
        }
    }

    /// Checks configured source feeds for newer versions of installed apps (alert only).
    func sourceUpdateAlerts() async -> [MirsaAISourceWatchItem] {
        guard let feed = try? await MirsaSourceFeed.fetch() else { return [] }
        let apps = (feed.root["apps"] as? [[String: Any]]) ?? []
        let sourceName = feed.url.host ?? "source"
        var rows: [(name: String, bundleID: String, version: String, sourceName: String)] = []
        for app in apps {
            guard let bundle = app["bundleIdentifier"] as? String else { continue }
            let name = (app["name"] as? String) ?? bundle
            let versions = (app["versions"] as? [[String: Any]]) ?? []
            guard let first = versions.first,
                  let version = (first["version"] as? String) ?? (first["buildVersion"] as? String) else { continue }
            rows.append((name: name, bundleID: bundle, version: version, sourceName: sourceName))
        }
        let installed = store.apps.map { (name: $0.name, bundleID: $0.id, version: $0.version) }
        return MirsaAISourceWatcher.alerts(installed: installed, feed: rows)
    }

    func discardTrashBackup(appID: String, fileName: String) async {
        guard !fileName.contains("/"), !fileName.contains("..") else { return }
        let url = AppsStore.backupDir(appID).appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: Helpers

    private func storedError(_ work: (AppsStore) -> Void) { work(store) }

    private static var hostVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
    }

    private static func renewalLabel(expires: Date?) -> String {
        guard let expires else { return "unknown" }
        let seconds = expires.timeIntervalSinceNow
        if seconds <= 0 { return "expired" }
        if seconds <= 48 * 3600 { return "expiring_soon" }
        return "ok"
    }

    private static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private static func findingJSON(_ code: String, _ severity: String, _ title: String, _ detail: String) -> [String: Any] {
        ["code": code, "severity": severity, "title": title, "detail": detail]
    }
}

/// Local, in-memory vault for one-time transfer passwords. Never persisted,
/// never logged and never sent through the relay.
@MainActor
final class MirsaAITransferVault: ObservableObject {
    static let shared = MirsaAITransferVault()
    @Published private(set) var records: [MirsaAITransferRecord] = []
    private var passwords: [String: String] = [:]

    func record(_ record: MirsaAITransferRecord, password: String) {
        records.insert(record, at: 0)
        passwords[record.fileName] = password
    }

    func password(for fileName: String) -> String? { passwords[fileName] }
}

// MARK: - Storage helpers

enum MirsaAIStorage {
    static func directorySize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return ((try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
        }
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey], options: [], errorHandler: { _, _ in true }) else { return 0 }
        var total: Int64 = 0
        for case let item as URL in enumerator {
            let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true { continue }
            if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
        }
        return total
    }

    static func safeName(_ raw: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
        let mapped = raw.map { allowed.contains($0) ? $0 : "_" }
        let name = String(mapped)
        return name.isEmpty ? "container" : String(name.prefix(120))
    }

    static func fileSHA256(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = (try? handle.read(upToCount: 256 * 1024)) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Offline IPA inspector (reuses MirsaIPAXRayEngine + ZIPFoundation)

enum MirsaAIIPAError: Error, Equatable, LocalizedError {
    case notHTTPS, unreadable, noApp, tooLarge, limitExceeded

    var errorDescription: String? {
        switch self {
        case .notHTTPS:
            return tr5("The IPA link must use https.", "رابط الـ IPA لازم يكون https.", de: "Der IPA-Link muss https verwenden.", ckb: "بەستەری IPA دەبێت https بێت.", kmr: "Girêdana IPA divê https be.")
        case .unreadable:
            return tr5("Could not read this IPA.", "ما قدرت اقرأ هالـ IPA.", de: "Diese IPA konnte nicht gelesen werden.", ckb: "نەتوانرا ئەم IPAیە بخوێندرێتەوە.", kmr: "Ev IPA nehat xwendin.")
        case .noApp:
            return tr5("No app was found inside this IPA.", "ما لقيت تطبيق جوا هالـ IPA.", de: "In dieser IPA wurde keine App gefunden.", ckb: "لەم IPAیەدا هیچ ئەپێک نەدۆزرایەوە.", kmr: "Di vê IPA de app nehat dîtin.")
        case .tooLarge:
            return tr5("The IPA is larger than the 600 MB inspection limit.", "الـ IPA أكبر من حد الفحص (600 ميغا).", de: "Die IPA ist größer als das Prüflimit von 600 MB.", ckb: "IPAیەکە لە سنووری پشکنینی 600 مێگابایت گەورەترە.", kmr: "IPA ji sînorê kontrolê yê 600 MB mezintir e.")
        case .limitExceeded:
            return tr5("The IPA has too many entries to inspect safely.", "الـ IPA فيه ملفات كتير للفحص الآمن.", de: "Die IPA hat zu viele Einträge für eine sichere Prüfung.", ckb: "IPAیەکە زۆر تۆمارەبەندی هەیە بۆ پشکنینی سەلامەت.", kmr: "IPA gelek têketin hene ji bo kontrola ewle.")
        }
    }
}

enum MirsaAIIPAInspector {
    static let maxDownloadBytes: Int64 = 600 * 1024 * 1024
    static let maxEntries = 20_000
    static let maxPlistBytes = 2 * 1024 * 1024

    struct Inspected {
        let snapshot: MirsaAIIPASnapshot
        let report: MirsaXRayReport
    }

    /// Downloads an IPA over https only into a private temp file (caller removes it).
    static func download(_ url: URL) async throws -> URL {
        guard url.scheme?.lowercased() == "https" else { throw MirsaAIIPAError.notHTTPS }
        let (tmp, response) = try await URLSession.shared.download(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw MirsaAIIPAError.unreadable
        }
        let local = FileManager.default.temporaryDirectory.appendingPathComponent("mirsa-ai-" + UUID().uuidString + ".ipa")
        try? FileManager.default.removeItem(at: local)
        do { try FileManager.default.moveItem(at: tmp, to: local) } catch { try FileManager.default.copyItem(at: tmp, to: local) }
        let size = ((try? FileManager.default.attributesOfItem(atPath: local.path))?[.size] as? NSNumber)?.int64Value ?? 0
        if size > maxDownloadBytes {
            try? FileManager.default.removeItem(at: local)
            throw MirsaAIIPAError.tooLarge
        }
        return local
    }

    /// Pure snapshot from an IPA archive (no network, no app launch).
    static func snapshot(of ipa: URL) throws -> MirsaAIIPASnapshot {
        let parsed = try parse(ipa: ipa)
        return parsed.snapshot
    }

    /// Reuses the existing offline X-Ray inspector on a minimal unpacked layout
    /// (real Info.plist + framework/extension entries), then removes the temp folder.
    static func inspect(ipa: URL) throws -> Inspected {
        let parsed = try parse(ipa: ipa)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("mirsa-ai-xray-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let app = root.appendingPathComponent("Payload").appendingPathComponent(parsed.appFolder, isDirectory: true)
        let frameworks = app.appendingPathComponent("Frameworks", isDirectory: true)
        let plugins = app.appendingPathComponent("PlugIns", isDirectory: true)
        try fm.createDirectory(at: frameworks, withIntermediateDirectories: true)
        try fm.createDirectory(at: plugins, withIntermediateDirectories: true)
        try parsed.infoPlistData.write(to: app.appendingPathComponent("Info.plist"), options: .atomic)
        for name in parsed.snapshot.frameworkNames {
            try fm.createDirectory(at: frameworks.appendingPathComponent(name, isDirectory: true), withIntermediateDirectories: true)
        }
        for name in parsed.snapshot.dylibNames {
            fm.createFile(atPath: frameworks.appendingPathComponent(name).path, contents: Data())
        }
        for name in parsed.snapshot.extensionNames {
            try fm.createDirectory(at: plugins.appendingPathComponent(name, isDirectory: true), withIntermediateDirectories: true)
        }
        let report = MirsaIPAXRayEngine.inspect(appURL: app)
        return Inspected(snapshot: parsed.snapshot, report: report)
    }

    private struct Parsed {
        let appFolder: String
        let infoPlistData: Data
        let snapshot: MirsaAIIPASnapshot
    }

    private static func parse(ipa: URL) throws -> Parsed {
        guard let archive = try? Archive(url: ipa, accessMode: .read) else { throw MirsaAIIPAError.unreadable }
        var count = 0
        var appFolder: String?
        var infoEntry: Entry?
        var provisionEntry: Entry?
        var frameworkNames = Set<String>()
        var extensionNames = Set<String>()
        var dylibNames = Set<String>()
        for entry in archive {
            count += 1
            if count > maxEntries { throw MirsaAIIPAError.limitExceeded }
            let path = entry.path
            let components = path.split(separator: "/").map(String.init)
            guard components.count >= 2, components[0] == "Payload", components[1].hasSuffix(".app") else { continue }
            let folder = components[1]
            if appFolder == nil { appFolder = folder }
            guard appFolder == folder else { continue }
            if components.count == 3, components[2] == "Info.plist", entry.type == .file { infoEntry = entry }
            if components.count == 3, (components[2] == "embedded.mobileprovision" || components[2] == "embedded.provisionprofile"), entry.type == .file {
                provisionEntry = entry
            }
            if components.count == 3, components[1] == "Frameworks" {
                let name = components[2]
                if name.hasSuffix(".dylib") { dylibNames.insert(name) }
                else if name.hasSuffix(".framework") || name.hasSuffix(".dylib") { frameworkNames.insert(name) }
            }
            if components.count == 4, components[1] == "Frameworks" {
                let folderName = components[2]
                let leaf = components[3]
                if folderName.hasSuffix(".framework") && leaf.hasSuffix(".dylib") {
                    if leaf.lowercased() == "tweak.dylib" { dylibNames.insert(leaf) }
                    else if leaf.hasPrefix(folderName.replacingOccurrences(of: ".framework", with: "")) { /* expected app framework binary */ }
                }
            }
            if components.count == 3, components[1] == "PlugIns", components[2].hasSuffix(".appex") {
                extensionNames.insert(components[2])
            }
        }
        guard let appFolder, let infoEntry else { throw MirsaAIIPAError.noApp }
        var plistData = Data()
        guard infoEntry.uncompressedSize <= UInt64(maxPlistBytes),
              (try? archive.extract(infoEntry, consumer: { plistData.append($0) })) != nil,
              let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any] else {
            throw MirsaAIIPAError.noApp
        }
        var entitlements: [String: Bool] = [:]
        if let provisionEntry, provisionEntry.uncompressedSize <= UInt64(maxPlistBytes) {
            var provisionData = Data()
            if (try? archive.extract(provisionEntry, consumer: { provisionData.append($0) })) != nil {
                entitlements = mobileProvisionEntitlements(provisionData)
            }
        }
        let backgroundModes = (plist["UIBackgroundModes"] as? [String]) ?? []
        let urlTypes = (plist["CFBundleURLTypes"] as? [[String: Any]]) ?? []
        let urlSchemes = urlTypes.compactMap { $0["CFBundleURLSchemes"] as? [String] }.flatMap { $0 }
        let privacyKeys = plist.keys.filter { $0.hasPrefix("NS") && $0.hasSuffix("UsageDescription") }.sorted()
        let ats = plist["NSAppTransportSecurity"] as? [String: Any]
        let name = (plist["CFBundleDisplayName"] as? String) ?? (plist["CFBundleName"] as? String) ?? (plist["CFBundleExecutable"] as? String) ?? appFolder
        let snapshot = MirsaAIIPASnapshot(
            bundleID: (plist["CFBundleIdentifier"] as? String) ?? "",
            name: name,
            version: (plist["CFBundleShortVersionString"] as? String) ?? "",
            build: (plist["CFBundleVersion"] as? String) ?? "",
            sizeBytes: MirsaAIStorage.directorySize(ipa) > 0 ? fileSize(ipa) : fileSize(ipa),
            frameworkNames: frameworkNames.sorted(),
            extensionNames: extensionNames.sorted(),
            dylibNames: dylibNames.sorted(),
            privacyKeys: privacyKeys,
            allowsArbitraryLoads: (ats?["NSAllowsArbitraryLoads"] as? Bool) == true,
            backgroundModes: backgroundModes,
            urlSchemeCount: urlSchemes.count,
            entitlements: entitlements,
            hasProvisioningProfile: provisionEntry != nil
        )
        return Parsed(appFolder: appFolder, infoPlistData: plistData, snapshot: snapshot)
    }

    private static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Extracts the Entitlements dictionary from a CMS-wrapped mobileprovision plist.
    static func mobileProvisionEntitlements(_ data: Data) -> [String: Bool] {
        guard let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<?xml"),
              let end = text.range(of: "</plist>") else { return [:] }
        let xml = String(text[start.lowerBound..<end.upperBound])
        guard let xmlData = xml.data(using: .isoLatin1),
              let plist = try? PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil) as? [String: Any],
              let ent = plist["Entitlements"] as? [String: Any] else { return [:] }
        var result: [String: Bool] = [:]
        for (key, value) in ent {
            if let b = value as? Bool { result[key] = b }
            continue
        }
        return result
    }
}
