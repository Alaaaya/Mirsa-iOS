import Foundation
import SwiftUI
import UserNotifications

/// File downloads for the file manager (#63): background downloads from a
/// link, with progress, pause/resume, and a downloads page. A completed file
/// is handed to the caller (which stages it into the bundle); the caller
/// owns the temp file afterwards.
@MainActor
final class MirsaFileDownloads: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = MirsaFileDownloads()
    static var identifier: String { (Bundle.main.bundleIdentifier ?? "com.alaa.mirsa") + ".file-downloads" }

    struct Download: Identifiable {
        enum State { case downloading, paused, completed, failed }
        let id: UUID
        let url: URL
        let name: String
        var received: Int64 = 0
        var expected: Int64 = 0
        var state: State = .downloading
        var error: String?
        var fraction: Double { expected > 0 ? Double(received) / Double(expected) : 0 }
    }

    @Published private(set) var downloads: [Download] = []
    var backgroundCompletion: (() -> Void)?
    private var tasks: [Int: UUID] = [:]
    private var resumeData: [UUID: Data] = [:]
    private var destinations: [Int: URL] = [:]
    private var completions: [UUID: (URL) -> Void] = [:]
    private var lastProgressEmit: [UUID: TimeInterval] = [:]
    private var lastProgressFraction: [UUID: Double] = [:]
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    func reconnect() { _ = session }

    func start(url: URL, onComplete: @escaping (URL) -> Void) {
        let name = url.lastPathComponent.isEmpty ? url.absoluteString : url.lastPathComponent
        let dl = Download(id: UUID(), url: url, name: name)
        downloads.insert(dl, at: 0)
        completions[dl.id] = onComplete
        let task = session.downloadTask(with: url)
        tasks[task.taskIdentifier] = dl.id
        task.resume()
    }

    /// Moves a completed download into Documents/Download Inbox (the shared
    /// inbox the Files app shows under Mirsa). Used by the Settings file-
    /// transfer pages, which have no bundle folder to stage into. The caller
    /// (the download manager) owns the temp file until this runs.
    static func moveToDownloadInbox(_ file: URL) {
        let fm = FileManager.default
        let inbox = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Download Inbox", isDirectory: true)
        try? fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        let dest = inbox.appendingPathComponent(file.lastPathComponent)
        if fm.fileExists(atPath: dest.path) { try? fm.removeItem(at: dest) }
        try? fm.moveItem(at: file, to: dest)
    }

    func pause(_ id: UUID) {
        guard downloads.first(where: { $0.id == id })?.state == .downloading else { return }
        session.getAllTasks { tasks in
            for task in tasks where self.tasks[task.taskIdentifier] == id {
                (task as? URLSessionDownloadTask)?.cancel { [weak self] data in
                    Task { @MainActor in
                        if let data { self?.resumeData[id] = data }
                        self?.setState(id, .paused)
                    }
                }
            }
        }
    }

    func resume(_ id: UUID) {
        guard downloads.first(where: { $0.id == id })?.state == .paused else { return }
        let task: URLSessionDownloadTask
        if let data = resumeData.removeValue(forKey: id) {
            task = session.downloadTask(withResumeData: data)
        } else {
            task = session.downloadTask(with: downloads.first(where: { $0.id == id })!.url)
        }
        tasks[task.taskIdentifier] = id
        setState(id, .downloading)
        task.resume()
    }

    func cancel(_ id: UUID) {
        session.getAllTasks { tasks in
            for task in tasks where self.tasks[task.taskIdentifier] == id {
                if let file = self.destinations.removeValue(forKey: task.taskIdentifier) {
                    try? FileManager.default.removeItem(at: file)
                }
                task.cancel()
            }
        }
        downloads.removeAll { $0.id == id }
        completions.removeValue(forKey: id)
        resumeData.removeValue(forKey: id)
    }

    func clearFinished() {
        downloads.removeAll { $0.state == .completed || $0.state == .failed }
    }

    private func setState(_ id: UUID, _ state: Download.State) {
        guard let i = downloads.firstIndex(where: { $0.id == id }) else { return }
        downloads[i].state = state
    }

    // MARK: - URLSessionDownloadDelegate (nonisolated, hop to MainActor)

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                               didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                               totalBytesExpectedToWrite: Int64) {
        Task { @MainActor in
            guard let id = self.tasks[downloadTask.taskIdentifier],
                  let i = self.downloads.firstIndex(where: { $0.id == id }) else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let fraction = totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : -1
            let finished = totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite
            guard finished || now - (self.lastProgressEmit[id] ?? 0) >= 0.1
                    || abs(fraction - (self.lastProgressFraction[id] ?? -1)) >= 0.01 else { return }
            self.lastProgressEmit[id] = now
            self.lastProgressFraction[id] = fraction
            self.downloads[i].received = totalBytesWritten
            self.downloads[i].expected = totalBytesExpectedToWrite
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                               didFinishDownloadingTo location: URL) {
        let fm = FileManager.default
        let name = downloadTask.originalRequest?.url?.lastPathComponent ?? "file"
        let tmp = fm.temporaryDirectory.appendingPathComponent("mirsa-dl-\(UUID().uuidString)-\(name)")
        do {
            try fm.moveItem(at: location, to: tmp)
            Task { @MainActor in self.destinations[downloadTask.taskIdentifier] = tmp }
        } catch {
            Task { @MainActor in self.finish(downloadTask, result: .failure(error)) }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        Task { @MainActor in
            if let error { self.finish(task, result: .failure(error)) }
            else if let file = self.destinations.removeValue(forKey: task.taskIdentifier) {
                if let h = task.response as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
                    try? FileManager.default.removeItem(at: file)
                    self.finish(task, result: .failure(URLError(.badServerResponse)))
                } else { self.finish(task, result: .success(file)) }
            }
        }
    }

    private func finish(_ task: URLSessionTask, result: Result<URL, Error>) {
        guard let id = tasks.removeValue(forKey: task.taskIdentifier),
              let i = downloads.firstIndex(where: { $0.id == id }) else { return }
        switch result {
        case .success(let file):
            downloads[i].state = .completed
            if downloads[i].expected > 0 { downloads[i].received = downloads[i].expected }
            completions.removeValue(forKey: id)?(file)
            NotificationCenter.default.post(name: .mirsaFileDownloadCompleted, object: nil)
        case .failure(let error):
            if let file = destinations.removeValue(forKey: task.taskIdentifier) {
                try? FileManager.default.removeItem(at: file)
            }
            // A user cancel is not a failure — the record is already gone.
            guard downloads.indices.contains(i) else { return }
            downloads[i].state = .failed
            downloads[i].error = String(describing: error)
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            let completion = self.backgroundCompletion
            self.backgroundCompletion = nil
            completion?()
        }
    }
}

extension Notification.Name {
    static let mirsaFileDownloadCompleted = Notification.Name("mirsa.fileDownloadCompleted")
}

// MARK: - Downloads page

struct MirsaFileDownloadsView: View {
    @ObservedObject var store = MirsaFileDownloads.shared

    var body: some View {
        // Patch #85: a plain page now (pushed from Settings); no nested
        // NavigationStack, or the back button would disappear.
        List {
            if store.downloads.isEmpty {
                Section {
                    Text(MirsaTr.ft("No downloads"))
                        .foregroundStyle(MirsaPalette.textSecondary)
                }
            } else {
                Section {
                    ForEach(store.downloads) { dl in
                        downloadRow(dl)
                    }
                }
                if store.downloads.contains(where: { $0.state == .completed || $0.state == .failed }) {
                    Section {
                        Button(MirsaTr.ft("Clear finished"), role: .destructive) { store.clearFinished() }
                    }
                }
            }
        }
        .navigationTitle(MirsaTr.ft("Downloads"))
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func downloadRow(_ dl: MirsaFileDownloads.Download) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(dl.name).lineLimit(1)
                Spacer()
                stateLabel(dl)
            }
            .font(.subheadline)
            if dl.state == .downloading || dl.state == .paused {
                ProgressView(value: dl.expected > 0 ? dl.fraction : nil)
                HStack {
                    Text(progressText(dl)).font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                    Spacer()
                    Button(dl.state == .downloading ? MirsaTr.ft("Pause") : MirsaTr.ft("Resume")) {
                        dl.state == .downloading ? store.pause(dl.id) : store.resume(dl.id)
                    }
                    .font(.caption.weight(.semibold))
                    Button(MirsaTr.ft("Cancel"), role: .destructive) { store.cancel(dl.id) }
                        .font(.caption.weight(.semibold))
                }
            } else if dl.state == .failed, let err = dl.error {
                Text(err).font(.caption).foregroundStyle(.red).lineLimit(2)
            }
        }
    }

    @ViewBuilder
    private func stateLabel(_ dl: MirsaFileDownloads.Download) -> some View {
        switch dl.state {
        case .downloading: Text(MirsaTr.ft("Downloading")).foregroundStyle(MirsaPalette.accent)
        case .paused: Text(MirsaTr.ft("Paused")).foregroundStyle(.orange)
        case .completed: Text(MirsaTr.ft("Completed")).foregroundStyle(.green)
        case .failed: Text(MirsaTr.ft("Failed")).foregroundStyle(.red)
        }
    }

    private func progressText(_ dl: MirsaFileDownloads.Download) -> String {
        if dl.expected > 0 {
            let pct = Int(dl.fraction * 100)
            return "\(ByteCountFormatter.string(fromByteCount: dl.received, countStyle: .file)) / " +
                "\(ByteCountFormatter.string(fromByteCount: dl.expected, countStyle: .file)) · \(pct)%"
        }
        return ByteCountFormatter.string(fromByteCount: dl.received, countStyle: .file)
    }
}

// MARK: - Enter-link page

/// Patch #85: the enter-link form as a plain page (pushed from Settings,
/// "File transfer"). Was a sheet from the file browser.
struct MirsaFileDownloadLinkView: View {
    var onDownload: (URL) -> Void
    @State private var link = ""
    @State private var invalid = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                TextField(MirsaTr.ft("URL"), text: $link)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
            } footer: {
                Text(MirsaTr.ft("The file is downloaded to the Download Inbox."))
            }
            if invalid {
                Section {
                    Text(MirsaTr.ft("Invalid link")).foregroundStyle(.red).font(.footnote)
                }
            }
        }
        .navigationTitle(MirsaTr.ft("Download link"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(MirsaTr.ft("Download")) { submit() }
                    .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func submit() {
        let text = link.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            invalid = true
            return
        }
        onDownload(url)
        dismiss()
    }
}
