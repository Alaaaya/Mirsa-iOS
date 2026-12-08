import UIKit
import UniformTypeIdentifiers

/// Copies provider inputs while their callback is valid. Never opens the host or invokes a signer.
final class ShareViewController: UIViewController {
    private let status = UILabel()
    private var started = false
    private var finished = false
    private var cancelled = false
    private let fence = PortableBackup43Inbox.CommitFence()
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        status.numberOfLines = 0; status.textAlignment = .center; status.font = .preferredFont(forTextStyle: .body)
        status.text = "Preparing your files…\nعم نجهّز الملفات…"
        let title = UILabel(); title.text = "Mirsa"; title.font = .preferredFont(forTextStyle: .largeTitle); title.textAlignment = .center
        let cancel = UIButton(type: .system); cancel.setTitle("Cancel / إلغاء", for: .normal)
        cancel.addTarget(self, action: #selector(cancelShare), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [title, status, cancel]); stack.axis = .vertical; stack.spacing = 28
        stack.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
                                     stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
                                     stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor)])
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }; started = true
        Task { await receive() }
    }
    private func completeOnce() {
        guard !finished else { return }; finished = true
        extensionContext?.completeRequest(returningItems: nil)
    }
    @objc private func cancelShare() {
        guard !finished else { return }
        guard fence.cancel() else { completeOnce(); return }
        cancelled = true; finished = true
        extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    }
    private func receive() async {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("share43-" + UUID().uuidString)
        defer { try? fm.removeItem(at: staging) }
        do {
            guard let group = PortableBackup43AppleFiles.group() else { throw ShareFailure.groupUnavailable }
            let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
            let providers = items.flatMap { $0.attachments ?? [] }
            guard !providers.isEmpty, providers.count <= PortableBackup43Inbox.maxCount else { throw PortableBackup43.Failure.limit }
            try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.protectionKey: FileProtectionType.complete])
            var files: [URL] = [], bytes = 0
            for (index, provider) in providers.enumerated() {
                guard !cancelled else { return }
                let folder = staging.appendingPathComponent(String(index))
                try fm.createDirectory(at: folder, withIntermediateDirectories: false)
                let file = try await ShareProvider43.snapshot(provider, into: folder, remaining: PortableBackup43Inbox.maxBatch - bytes)
                bytes += file.bytes; files.append(file.url)
                status.text = "\(index + 1) / \(providers.count)"
            }
            guard !cancelled else { return }
            let commitFence = fence
            _ = try await Task.detached { try PortableBackup43Inbox.enqueue(files, in: group, digest: PortableBackup43AppleFiles.fileHash, fence: commitFence) }.value
            guard !cancelled else { return }
            status.text = "Saved. Open Mirsa to review and import.\nانحفظت. افتح مرسى للمراجعة والاستيراد."
            completeOnce()
        } catch {
            guard !cancelled else { return }
            status.text = error.localizedDescription + "\nNo files were imported. / ما انستوردت أي ملفات."
        }
    }
    enum ShareFailure: LocalizedError {
        case groupUnavailable, unsupported
        var errorDescription: String? {
            switch self {
            case .groupUnavailable: return "Shared storage is unavailable for this signed build. Use Open in Mirsa instead. / التخزين المشترك غير متاح بهالتوقيع، استخدم فتح في مرسى."
            case .unsupported: return "This provider did not supply an ordinary supported file. / المصدر ما قدّم ملف عادي مدعوم."
            }
        }
    }
}

private enum ShareProvider43 {
    struct Snapshot { let url: URL; let bytes: Int }
    static func snapshot(_ provider: NSItemProvider, into folder: URL, remaining: Int) async throws -> Snapshot {
        try await withCheckedThrowingContinuation { continuation in
            let finish: (URL?, Error?) -> Void = { source, error in
                guard let source, error == nil else { continuation.resume(throwing: error ?? ShareViewController.ShareFailure.unsupported); return }
                do {
                    let filename = source.lastPathComponent
                    guard PortableBackup43.safePath(filename), !filename.contains("/"), PortableBackup43Inbox.allowed.contains(source.pathExtension.lowercased()) else { throw ShareViewController.ShareFailure.unsupported }
                    let access = source.startAccessingSecurityScopedResource()
                    defer { if access { source.stopAccessingSecurityScopedResource() } }
                    let destination = folder.appendingPathComponent(filename)
                    var coordinationError: NSError?, copyError: Error?, size = 0
                    NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { readable in
                        do { size = try PortableBackup43Inbox.copy(PortableBackup43AppleFiles.systemURL(readable), to: destination, maxBytes: min(remaining, PortableBackup43Inbox.maxFile)) }
                        catch { copyError = error }
                    }
                    if let error = copyError ?? coordinationError { throw error }
                    continuation.resume(returning: Snapshot(url: destination, bytes: size))
                } catch { continuation.resume(throwing: error) }
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { value, error in finish(value as? URL, error) }
            } else if let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .data) == true }) {
                provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in finish(url, error) }
            } else { continuation.resume(throwing: ShareViewController.ShareFailure.unsupported) }
        }
    }
}
