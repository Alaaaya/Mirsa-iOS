import SwiftUI

struct FileTools43ZipTarget: Identifiable {
    let id = UUID()
    let path: String
    let extracting: Bool
    var passwordRequired = true
}

/// Secrets exist only in the presentation and the bounded background operation lifetime.
struct FileTools43ZipSheet: View {
    let manager: BundleFileManager
    let target: FileTools43ZipTarget
    let directory: String
    let onChanged: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var encrypted = false
    @State private var password = ""
    @State private var confirmation = ""
    @State private var failure: String?
    @State private var busy = false
    @State private var operation: Task<Void, Never>?

    private var needsPassword: Bool { target.extracting ? target.passwordRequired : encrypted }
    private var valid: Bool {
        FileTools43ZipPassword.isValid(password,
            confirmation: target.extracting ? nil : confirmation, required: needsPassword)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(BundlePath.lastComponent(target.path))
                    if !target.extracting {
                        Toggle("WinZip AES-256", isOn: $encrypted)
                            .onChange(of: encrypted) { value in
                                if !value { clear() }
                            }
                    }
                    if needsPassword {
                        SecureField(MirsaTr.ft("Password"), text: $password)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        if !target.extracting {
                            SecureField(MirsaTr.ft("Confirm password"), text: $confirmation)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                        }
                    }
                } footer: {
                    if !target.extracting {
                        Text(tr("File names remain visible. AES-256 ZIP support varies between archive viewers.",
                                    "أسماء الملفات بتضل ظاهرة. دعم ZIP بترميز AES-256 بيختلف بين برامج فتح الأرشيف."))
                    }
                }
                if let failure { Section { Text(failure).foregroundStyle(.red) } }
                Button(target.extracting ? MirsaTr.ft("Extract here") : MirsaTr.ft("Compress to zip")) {
                    perform()
                }.disabled(!valid || busy)
            }
            .navigationTitle(target.extracting ? MirsaTr.ft("Extract here") : MirsaTr.ft("Compress to zip"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(MirsaTr.ft("Cancel")) { operation?.cancel(); clear(); dismiss() }
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .onDisappear { operation?.cancel(); operation = nil; clear() }
    }

    private func clear() { password = ""; confirmation = "" }

    @MainActor private func perform() {
        guard valid, !busy else { return }
        busy = true
        let secret: String? = needsPassword ? password : nil
        clear()
        do {
            let saved = manager.overlay
            let request = FileTools43ArchiveRequest(root: manager.root,
                staging: manager.stagingDirectory, overlay: try JSONEncoder().encode(saved),
                path: target.path, directory: directory, extracting: target.extracting, password: secret,
                mutationGuard: manager.mutationGuard)
            let ownership = PortableBackup43Ownership.shared
            let rootLease = try ownership.beginMutation()
            let finish: @Sendable () -> Void
            do { finish = try manager.beginMutation() }
            catch { ownership.endMutation(rootLease); throw error }
            operation = Task { @MainActor in
                defer { finish(); ownership.endMutation(rootLease); busy = false; operation = nil }
                do {
                    let result = try await FileTools43ArchiveWorker().run(request)
                    var committed = false
                    defer { if !committed { result.discard() } }
                    try Task.checkCancellation()
                    guard manager.overlay == saved else {
                        throw BundleFileError.conflict("The staged files changed. Please retry.")
                    }
                    try manager.replaceOverlay(JSONDecoder().decode(BundleOverlay.self, from: result.overlay))
                    committed = true
                    onChanged()
                    dismiss()
                } catch is CancellationError {
                    // Disappearing sheets never publish an incomplete overlay.
                } catch { failure = error.localizedDescription }
            }
        } catch { busy = false; failure = error.localizedDescription }
    }
}
