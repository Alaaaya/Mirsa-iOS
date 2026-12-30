import Foundation
import SwiftUI
import Security
#if canImport(UIKit)
import UIKit
#endif

struct ProjectFolderLocation: Identifiable {
    let url: URL
    var id: String { url.path }
}

/// Files is not used as a navigator: its undocumented deep link may restore another app.
/// UUID-only directories and component-wise checks prevent symlink and traversal escape.
enum PersonalProjectFolder {
    static func directory(documents: URL, id: UUID, create: Bool = true) throws -> URL {
        let fm = FileManager.default
        try checkDirectory(documents)
        var url = documents
        for component in ["Projects", id.uuidString] {
            url.appendPathComponent(component, isDirectory: true)
            if create && !fm.fileExists(atPath: url.path) {
                // A dangling symlink must not be treated as a missing directory.
                if (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil { throw CocoaError(.fileReadNoPermission) }
                try fm.createDirectory(at: url, withIntermediateDirectories: false,
                    attributes: [.protectionKey: FileProtectionType.complete])
            }
            try checkDirectory(url)
        }
        return url
    }

    /// Preflight every source and destination before changing user data.
    /// On failure, roll back moves without ever overwriting a collision.
    static func migrate(files: [URL], to directory: URL,
                        move: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }) throws {
        let fm = FileManager.default
        try checkDirectory(directory)
        var planned: [(URL, URL)] = []
        for source in files {
            let attrs: [FileAttributeKey: Any]
            do { attrs = try fm.attributesOfItem(atPath: source.path) }
            catch let error as NSError where error.domain == NSCocoaErrorDomain && [NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(error.code) { continue }
            guard attrs[.type] as? FileAttributeType == .typeRegular else { throw CocoaError(.fileReadNoPermission) }
            let destination = directory.appendingPathComponent(source.lastPathComponent)
            // attributesOfItem also detects dangling symlinks, unlike fileExists.
            if (try? fm.attributesOfItem(atPath: destination.path)) != nil {
                throw CocoaError(.fileWriteFileExists)
            }
            planned.append((source, destination))
        }
        var moved: [(URL, URL)] = []
        do {
            for (source, destination) in planned {
                try move(source, destination)
                moved.append((source, destination))
            }
        } catch {
            for (source, destination) in moved.reversed() {
                // If rollback is itself interrupted, the destination is retained.
                // Never delete the sole surviving copy or overwrite a new legacy file.
                if (try? fm.attributesOfItem(atPath: source.path)) == nil {
                    try? fm.moveItem(at: destination, to: source)
                }
            }
            throw error
        }
    }

    private static func checkDirectory(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw CocoaError(.fileReadNoPermission) }
    }

    static func validated(_ candidate: URL, in root: URL) throws -> URL {
        try checkDirectory(root)
        let base = root.standardizedFileURL.pathComponents
        let parts = candidate.standardizedFileURL.pathComponents
        guard parts.count >= base.count, Array(parts.prefix(base.count)) == base,
              candidate.pathComponents == candidate.standardizedFileURL.pathComponents else { throw CocoaError(.fileReadNoPermission) }
        var current = root
        for part in parts.dropFirst(base.count) {
            current.appendPathComponent(part)
            let values = try current.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw CocoaError(.fileReadNoPermission) }
        }
        let resolvedBase = root.resolvingSymlinksInPath().pathComponents
        let resolved = candidate.resolvingSymlinksInPath().pathComponents
        guard Array(resolved.prefix(resolvedBase.count)) == resolvedBase else { throw CocoaError(.fileReadNoPermission) }
        return candidate
    }

    static func contents(of directory: URL, in root: URL) throws -> [URL] {
        let directory = try validated(directory, in: root)
        try checkDirectory(directory)
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
            .filter { (try? validated($0, in: root)) != nil }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}

enum PersonalCertificateLabel {
    /// Only the selected leaf returned by the importer supplies a display name.
    /// Never fall back to its textual name/subject (which can be a full DN).
    static func name(importDetails: [String: Any]) -> String {
        name(certificate: (importDetails["certificate"] as? String).flatMap { Data(base64Encoded: $0) })
    }

    /// Decode the already-selected leaf DER, not the RFC4514 display DN.
    /// Security handles escaped commas, multi-valued RDNs and Unicode.
    static func name(certificate: Data?) -> String {
        guard let certificate,
              let cert = SecCertificateCreateWithData(nil, certificate as CFData) else { return fallback }
        var value: CFString?
        guard SecCertificateCopyCommonName(cert, &value) == errSecSuccess,
              let value else { return fallback }
        let clean = (value as String).trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? fallback : clean
    }
    static var fallback: String { personalText("Personal certificate", "شهادة شخصية") }
}

struct ProjectBrowserSource: Identifiable {
    /// What the row is, so the files screen can render the short name, the
    /// dot colour and the folder count without parsing UUID file names.
    enum Kind {
        case originalIPA, signedIPA, exportedIPA, configuration, icon
        case extractedApp, stagedChanges, tweak
        case generic
    }
    let title: String
    let url: URL
    var kind: Kind = .generic
    var id: String { url.path }
}

struct PersonalProjectFolderBrowser: View {
    let root: URL
    let title: String
    var sources: [ProjectBrowserSource] = []
    var originalFileName: String? = nil
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ProjectFolderContents(root: root, directory: root, projectName: title, originalFileName: originalFileName, sources: sources)
                .navigationTitle(title)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(personalText("Close", "إغلاق")) { dismiss() }
                    }
                }
        }
        .preferredColorScheme(MirsaPalette.scheme)
        .environment(\.layoutDirection, .leftToRight)
    }
}

private struct ProjectFolderContents: View {
    let root: URL
    let directory: URL
    var projectName: String = ""
    var originalFileName: String? = nil
    var sources: [ProjectBrowserSource]? = nil
    @State private var files: [URL] = []
    @State private var error: String?
    /// Top-level redesign (patch #7): sizes/counts/icon loaded async.
    @State private var fileSizes: [String: Int64] = [:]
    @State private var folderCounts: [String: Int] = [:]
    @State private var unreadableFolders: Set<String> = []
    @State private var skippedLinks = 0
    @State private var loaded = false
    @State private var headerIcon: UIImage?
    var body: some View {
        List {
            if let sources {
                redesignedContents(sources)
            } else {
                legacyContents
            }
        }
        .mirsaListBackground()
        .listRowBackground(MirsaPalette.row)
        .task {
            if sources == nil {
                do {
                    _ = try PersonalProjectFolder.validated(directory, in: root)
                    let listing = try ProjectDirectoryScan.list(directory)
                    files = listing.entries; skippedLinks = listing.skippedLinks; error = nil
                } catch {
                    files = []
                    self.error = personalText("Could not read this project folder.", "ما قدرنا نقرأ مجلد هالمشروع.")
                }
                loaded = true
            } else {
                await loadTopLevel()
            }
        }
        .alert(personalText("Share unavailable", "تعذّرت المشاركة"), isPresented: Binding(get: { shareError != nil }, set: { if !$0 { shareError = nil } })) {
            Button(personalText("OK", "حسناً"), role: .cancel) { shareError = nil }
        } message: {
            Text(shareError ?? "")
        }
    }
    @State private var shareError: String?

    private func shareFile(_ file: URL, within base: URL? = nil) {
        do {
            let target = try base.map { try PersonalProjectFolder.validated(file, in: $0) } ?? file
            let validated = try MirsaShareValidation.validateFileURLs([target])
            MirsaSharePresenter.present(validated) { result in
                if case .failure(let err) = result {
                    self.error = err.localizedDescription
                    self.shareError = err.localizedDescription
                }
            }
        } catch {
            let message = error.localizedDescription.isEmpty
                ? personalText("Cannot open this file.", "ما قدرنا نفتح هالملف.")
                : error.localizedDescription
            self.error = message
            self.shareError = message
        }
    }

    /// Gradient header card: app icon + name, signing status + signed IPA
    /// size underneath (like the mock: "86 MB · موقّع ✓"). No signed IPA
    /// yet: the original size + "غير موقّع".
    private var headerCard: some View {
        HStack(spacing: MirsaSpacing.m) {
            if let icon = headerIcon {
                Image(uiImage: icon).resizable().scaledToFill()
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityLabel(projectName)
            } else {
                ZStack {
                    Image(systemName: "app.badge.checkmark").font(.title2).foregroundStyle(.white)
                }
                .frame(width: 56, height: 56)
                .background(Color.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityLabel(projectName)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(projectName).font(.title3.weight(.bold)).lineLimit(2)
                Text(headerStatus).font(.subheadline).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(MirsaSpacing.card)
        .background(
            MirsaPalette.certificatesGradient,
            in: RoundedRectangle(cornerRadius: MirsaRadius.l, style: .continuous))
    }

    private var headerStatus: String {
        guard let sources else { return "" }
        let signed = sources.first { $0.kind == .signedIPA || $0.kind == .exportedIPA }
        if let signed, let bytes = fileSizes[signed.url.path] {
            return ProjectDisplayFormat.joined([ProjectDisplayFormat.size(bytes), MirsaTr.lit("Signed") + " ✓"])
        }
        if signed != nil { return MirsaTr.lit("Signed") + " ✓" }
        if let original = sources.first(where: { $0.kind == .originalIPA }), let bytes = fileSizes[original.url.path] {
            return ProjectDisplayFormat.joined([ProjectDisplayFormat.size(bytes), MirsaTr.lit("Not signed")])
        }
        return MirsaTr.lit("Not signed")
    }

    /// Top level: header card, then the Files section (one row per file,
    /// short name + coloured dot, file name + size in small type, never a
    /// UUID name) and the Folders section (extracted app + staged changes
    /// + tweaks, with item counts). Taps keep the current actions: a file
    /// row shares the file, a folder row navigates into it.
    @ViewBuilder private func redesignedContents(_ sources: [ProjectBrowserSource]) -> some View {
        Section {
            headerCard
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        if let error {
            Text(error).foregroundStyle(.orange)
        } else if sources.isEmpty {
            Text(personalText("This project folder is empty.", "مجلد هالمشروع فاضي."))
                .foregroundStyle(MirsaPalette.textSecondary)
        }
        let fileSources = sources.filter { isFile($0) }
        let folderSources = sources.filter { !isFile($0) }
        if !fileSources.isEmpty {
            Section(MirsaTr.lit("Files")) {
                ForEach(fileSources) { source in fileRow(source) }
            }
        }
        if !folderSources.isEmpty {
            Section(MirsaTr.lit("Folders")) {
                ForEach(folderSources) { source in folderRow(source) }
            }
        }
    }

    private func isFile(_ source: ProjectBrowserSource) -> Bool {
        (try? source.url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == false
    }

    private func dotColor(for kind: ProjectBrowserSource.Kind) -> Color {
        switch kind {
        case .originalIPA: return .blue
        case .signedIPA, .exportedIPA: return .green
        case .configuration: return .orange
        case .icon: return .purple
        case .generic: return .gray
        case .extractedApp, .stagedChanges, .tweak: return .blue
        }
    }

    /// Small trailing text: the real file name + size for IPAs, the type +
    /// size for the settings/icon files (their file names are UUIDs and
    /// are never shown).
    private func fileSubtitle(for source: ProjectBrowserSource) -> String? {
        let size = fileSizes[source.url.path].map { ProjectDisplayFormat.size($0) }
        switch source.kind {
        case .configuration, .icon:
            let ext = source.url.pathExtension.uppercased()
            return ProjectDisplayFormat.joined([ext.isEmpty ? nil : ext, size])
        default:
            let name = ProjectDisplayFormat.displayFileName(stored: source.url, original: source.kind == .originalIPA ? originalFileName : nil)
            return ProjectDisplayFormat.joined([name.map { ProjectDisplayFormat.isolated($0) }, size])
        }
    }

    @ViewBuilder private func fileRow(_ source: ProjectBrowserSource) -> some View {
        Button { shareFile(source.url) } label: {
            HStack(spacing: 10) {
                Circle().fill(dotColor(for: source.kind)).frame(width: 10, height: 10)
                Text(source.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 8)
                if let sub = fileSubtitle(for: source) {
                    Text(sub).font(.caption).foregroundStyle(MirsaPalette.textSecondary).lineLimit(1)
                }
            }
        }.buttonStyle(.mirsaPress)
    }

    @ViewBuilder private func folderRow(_ source: ProjectBrowserSource) -> some View {
        NavigationLink {
            ProjectFolderContents(root: source.url, directory: source.url, projectName: projectName)
                .navigationTitle(source.title)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "folder.fill").foregroundStyle(.blue).font(.body)
                Text(source.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 8)
                if unreadableFolders.contains(source.url.path) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                } else if let n = folderCounts[source.url.path] {
                    Text(MirsaTr.count(n, countNoun(for: source.kind))).font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                }
            }
        }
    }

    private func countNoun(for kind: ProjectBrowserSource.Kind) -> MirsaCountNoun {
        switch kind {
        case .stagedChanges: return .modification
        case .extractedApp, .tweak: return .file
        default: return .item
        }
    }

    /// Sizes are cheap stats; folder counts run detached (a big extracted
    /// bundle has thousands of files). Staged changes count top-level
    /// entries — one per prepared modification — the extracted app and
    /// tweaks count files recursively.
    private func loadTopLevel() async {
        guard let sources else { return }
        var sizes: [String: Int64] = [:]
        for source in sources where isFile(source) {
            if let size = try? source.url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                sizes[source.url.path] = Int64(size)
            }
        }
        fileSizes = sizes
        if let icon = sources.first(where: { $0.kind == .icon }),
           let data = try? Data(contentsOf: icon.url), data.count <= 4 * 1024 * 1024,
           let image = UIImage(data: data) {
            headerIcon = image
        }
        let result = await Task.detached { () -> ([String: Int], Set<String>) in
            var out: [String: Int] = [:]
            var failed: Set<String> = []
            for source in sources {
                guard (try? source.url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                do {
                    switch source.kind {
                    case .stagedChanges: out[source.url.path] = try ProjectDirectoryScan.childCount(source.url)
                    default: out[source.url.path] = try ProjectDirectoryScan.recursiveFileCount(source.url)
                    }
                } catch { failed.insert(source.url.path) }
            }
            return (out, failed)
        }.value
        folderCounts = result.0
        unreadableFolders = result.1
    }

    /// Nested folder browsing (sources == nil): the current plain listing.
    @ViewBuilder private var legacyContents: some View {
        Section {
            Label("Mirsa / " + projectName + (directory == root ? "" : " / " + directory.lastPathComponent), systemImage: "folder.fill")
                .font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                .textSelection(.enabled)
        }
        if let error {
            Text(error).foregroundStyle(.orange)
        } else if files.isEmpty && loaded {
            Text(skippedLinks > 0
                 ? personalText("Only links here, not shown.", "ما في هون غير روابط، مو معروضة.")
                 : personalText("This project folder is empty.", "مجلد هالمشروع فاضي."))
                .foregroundStyle(MirsaPalette.textSecondary)
        }
        ForEach(files, id: \.self) { file in
            if (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                NavigationLink {
                    ProjectFolderContents(root: root, directory: file, projectName: projectName).navigationTitle(file.lastPathComponent)
                } label: {
                    Label(file.lastPathComponent, systemImage: "folder")
                }
            } else {
                Button {
                    shareFile(file, within: root)
                } label: {
                    HStack {
                        Label(file.lastPathComponent, systemImage: "doc")
                            .foregroundStyle(.primary).lineLimit(2)
                        Spacer()
                        Image(systemName: "square.and.arrow.up").foregroundStyle(MirsaPalette.textSecondary)
                    }
                }.buttonStyle(.mirsaPress)
            }
        }
    }
}

enum MirsaShareError: LocalizedError, Equatable {
    case emptySelection
    case notFileURL(String)
    case missingOrNotRegular(String)
    case unreadableFile(String)
    case unavailablePresenter

    var errorDescription: String? {
        switch self {
        case .emptySelection:
            return personalText("No shareable file is selected.", "ما تم تحديد ملف صالح للمشاركة.")
        case .notFileURL(let name):
            return personalText("Invalid file location: \(name)", "مسار الملف غير صالح: \(name)")
        case .missingOrNotRegular(let name):
            return personalText("File cannot be shared because it is missing or a folder: \(name)", "تعذّرت مشاركة «\(name)» لأنه غير موجود أو مجلد.")
        case .unreadableFile(let name):
            return personalText("File is not readable for sharing: \(name)", "تعذّرت قراءة الملف للمشاركة: \(name)")
        case .unavailablePresenter:
            return personalText("Could not find an active window to open the share sheet.", "تعذّر العثور على نافذة نشطة لفتح شاشة المشاركة.")
        }
    }
}

enum MirsaShareValidation {
    /// Verifies each selected URL is an existing readable regular file without mutating or deleting source bytes.
    static func validateFileURLs(_ urls: [URL], isReadable: (String) -> Bool = { FileManager.default.isReadableFile(atPath: $0) }) throws -> [URL] {
        guard !urls.isEmpty else { throw MirsaShareError.emptySelection }
        let fm = FileManager.default
        var verified: [URL] = []
        for url in urls {
            let name = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
            guard url.isFileURL else { throw MirsaShareError.notFileURL(name) }
            let attrs: [FileAttributeKey: Any]
            do {
                attrs = try fm.attributesOfItem(atPath: url.path)
            } catch {
                throw MirsaShareError.missingOrNotRegular(name)
            }
            guard (attrs[.type] as? FileAttributeType) == .typeRegular else {
                throw MirsaShareError.missingOrNotRegular(name)
            }
            guard isReadable(url.path) else {
                throw MirsaShareError.unreadableFile(name)
            }
            verified.append(url)
        }
        return verified
    }
}

#if canImport(UIKit)
@MainActor
final class MirsaShareSession {
    let id: UUID
    let urls: [URL]
    let controller: UIActivityViewController
    init(id: UUID, urls: [URL], controller: UIActivityViewController) {
        self.id = id
        self.urls = urls
        self.controller = controller
    }
}

enum MirsaSharePresenter {
    @MainActor private static var activeSessions: [UUID: MirsaShareSession] = [:]

    @MainActor static func activeSessionCountForTesting() -> Int { activeSessions.count }

    @MainActor static func activeWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let ordered = scenes.sorted {
            let rank0 = $0.activationState == .foregroundActive ? 0 : ($0.activationState == .foregroundInactive ? 1 : 2)
            let rank1 = $1.activationState == .foregroundActive ? 0 : ($1.activationState == .foregroundInactive ? 1 : 2)
            return rank0 < rank1
        }
        for scene in ordered {
            if let key = scene.windows.first(where: { $0.isKeyWindow && !$0.isHidden }) { return key }
            if let visible = scene.windows.first(where: { !$0.isHidden }) { return visible }
        }
        return nil
    }

    @MainActor static func topPresentingViewController(from window: UIWindow? = nil) -> UIViewController? {
        guard var top = (window ?? activeWindow())?.rootViewController else { return nil }
        while let next = top.presentedViewController, !next.isBeingDismissed {
            top = next
        }
        return top
    }

    static func popoverAnchorRect(for view: UIView) -> CGRect {
        let b = view.bounds
        let w = max(b.width, 1), h = max(b.height, 1)
        return CGRect(x: b.midX - 0.5, y: b.midY - 0.5, width: min(1, w), height: min(1, h))
    }

    @MainActor static func configurePopover(
        _ controller: UIActivityViewController,
        presenter: UIViewController,
        sourceView: UIView?
    ) {
        guard let popover = controller.popoverPresentationController else { return }
        let anchor = sourceView ?? presenter.view
        popover.sourceView = anchor
        popover.sourceRect = anchor.map(popoverAnchorRect(for:)) ?? CGRect(x: 1, y: 1, width: 1, height: 1)
        popover.permittedArrowDirections = [.any]
    }

    @MainActor
    static func present(
        _ urls: [URL],
        sourceView: UIView? = nil,
        afterMenuDismissal: Bool = false,
        completion: @escaping @MainActor @Sendable (Result<Void, Error>) -> Void = { _ in }
    ) {
        let validated: [URL]
        do {
            validated = try MirsaShareValidation.validateFileURLs(urls)
        } catch {
            completion(.failure(error))
            return
        }
        Task { @MainActor in
            if afterMenuDismissal {
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            guard let presenter = topPresentingViewController() else {
                completion(.failure(MirsaShareError.unavailablePresenter))
                return
            }
            let sessionID = UUID()
            let activity = UIActivityViewController(activityItems: validated, applicationActivities: nil)
            configurePopover(activity, presenter: presenter, sourceView: sourceView)
            let session = MirsaShareSession(id: sessionID, urls: validated, controller: activity)
            activeSessions[sessionID] = session
            activity.completionWithItemsHandler = { _, _, _, activityError in
                Task { @MainActor in
                    activeSessions.removeValue(forKey: sessionID)
                    if let activityError {
                        completion(.failure(activityError))
                    } else {
                        completion(.success(()))
                    }
                }
            }
            presenter.present(activity, animated: true) {
                // Retained in activeSessions until completionWithItemsHandler fires.
            }
        }
    }
}
#endif
