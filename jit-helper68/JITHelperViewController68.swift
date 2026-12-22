import UIKit
import Darwin

@_silgen_name("al_jit68_helper_run")
private func al_jit68_helper_run(_ input: UnsafePointer<UInt8>?, _ count: Int,
                                _ helperID: UnsafePointer<CChar>?, _ major: UInt32) -> UnsafeMutablePointer<CChar>?
@_silgen_name("al_string_free")
private func al_jit68_string_free(_ pointer: UnsafeMutablePointer<CChar>?)

/// The system hosts this action in its own extension process. It must never be
/// replaced with a host-owned UIActivity or a thread inside the target process.
final class JITHelperViewController68: UIViewController {
    private var started = false
    private var completed = false
    private let status = UILabel()
    override func viewDidLoad() {
        super.viewDidLoad()
        isModalInPresentation = true
        view.backgroundColor = UIColor(white: 0.08, alpha: 1)
        let title = UILabel()
        title.text = "Mirsa JIT"
        title.font = .preferredFont(forTextStyle: .largeTitle)
        title.adjustsFontForContentSizeCategory = true
        title.textColor = .white
        status.text = "Checking the paired device.\nعم نتأكد من الجهاز المقترن."
        status.font = .preferredFont(forTextStyle: .body)
        status.adjustsFontForContentSizeCategory = true
        status.numberOfLines = 0
        status.textColor = UIColor(white: 0.8, alpha: 1)
        let progress = UIActivityIndicatorView(style: .large)
        progress.color = UIColor(red: 0.85, green: 0.72, blue: 0.44, alpha: 1)
        progress.startAnimating()
        let stack = UIStackView(arrangedSubviews: [title, status, progress])
        stack.axis = .vertical; stack.spacing = 24; stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -28),
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor)
        ])
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        // Transport is disabled, including invocation by another application.
        // Share cancellation cannot yet prove debugger socket cleanup.
        cancel()
    }
    private func receive() async {
        do {
            let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
            let providers = items.flatMap { $0.attachments ?? [] }
            guard providers.count == 1,
                  providers[0].hasItemConformingToTypeIdentifier(MirsaJITRequest68.requestType) else {
                cancel(); return
            }
            let data: Data = try await withCheckedThrowingContinuation { continuation in
                providers[0].loadDataRepresentation(forTypeIdentifier: MirsaJITRequest68.requestType) { data, error in
                    if let data { continuation.resume(returning: data) }
                    else { continuation.resume(throwing: error ?? NSError(domain: "MirsaJIT", code: 1)) }
                }
            }
            guard data.count <= MirsaJITRequest68.maxEncodedBytes,
                  let request = try? JSONDecoder().decode(MirsaJITRequest68.self, from: data),
                  let helperID = Bundle.main.bundleIdentifier,
                  request.valid(now: Date().timeIntervalSince1970, helperPID: getpid(), helperBundleID: helperID),
                  let containing = Bundle(url: Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()),
                  containing.bundleIdentifier == request.hostBundleID else { cancel(); return }
            let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
            guard major >= 18 && major < 26 else {
                finish(MirsaJITReceipt68(nonce: request.nonce, hostPID: request.hostPID,
                    helperPID: getpid(), status: "os_compatibility_unverified")); return
            }
            guard WiFiPathPolicy.verdict(path: await WiFiPathMonitor.shared.resolve()) == .allow else {
                finish(MirsaJITReceipt68(nonce: request.nonce, hostPID: request.hostPID,
                    helperPID: getpid(), status: "wifi_required")); return
            }
            status.text = "Verifying developer services, then attaching and detaching.\nعم نتحقق من خدمات المطوّر وبعدين نوصل المصحّح ونفصله."
            // Await the worker through cleanup. User cancellation must not drop the
            // transport between attach and detach while the target is stopped.
            let result = await Task.detached(priority: .userInitiated) {
                Self.invoke(data: data, helperID: helperID, major: UInt32(major))
            }.value
            guard let result,
                  let receipt = try? JSONDecoder().decode(MirsaJITReceipt68.self, from: result),
                  receipt.nonce == request.nonce && receipt.hostPID == request.hostPID &&
                  receipt.helperPID == getpid() else { cancel(); return }
            finish(receipt)
        } catch { cancel() }
    }
    nonisolated private static func invoke(data: Data, helperID: String, major: UInt32) -> Data? {
        let pointer = data.withUnsafeBytes { raw in
            helperID.withCString { name in
                al_jit68_helper_run(raw.bindMemory(to: UInt8.self).baseAddress, raw.count, name, major)
            }
        }
        guard let pointer else { return nil }
        defer { al_jit68_string_free(pointer) }
        // FFI emits only a small fixed-schema receipt, never pairing or raw errors.
        return String(validatingUTF8: pointer)?.data(using: .utf8)
    }
    private func finish(_ receipt: MirsaJITReceipt68) {
        guard !completed else { return }
        guard let data = try? JSONEncoder().encode(receipt) else { cancel(); return }
        completed = true
        let item = NSExtensionItem()
        item.userInfo = [MirsaJITRequest68.receiptType: data as NSData]
        extensionContext?.completeRequest(returningItems: [item])
    }
    private func cancel() {
        guard !completed else { return }
        completed = true
        extensionContext?.cancelRequest(withError: NSError(domain: "MirsaJIT", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "The independent debugger helper could not complete."]))
    }
}
