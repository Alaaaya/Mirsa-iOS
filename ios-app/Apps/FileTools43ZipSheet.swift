import SwiftUI

struct FileTools43ZipTarget: Identifiable {
    let id = UUID()
    let path: String
    let extracting: Bool
}

/// Secrets exist only in the presentation and the synchronous operation lifetime.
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

    private var needsPassword: Bool { target.extracting || encrypted }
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
                        Text("File names remain visible. AES-256 ZIP support varies between archive viewers.")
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
                    Button(MirsaTr.ft("Cancel")) { clear(); dismiss() }.disabled(busy)
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .onDisappear { clear() }
    }

    private func clear() { password = ""; confirmation = "" }

    private func perform() {
        guard valid, !busy else { return }
        busy = true
        // No password is placed in an overlay, error string or durable storage.
        let secret: String? = needsPassword ? password : nil
        clear()
        defer { busy = false }
        do {
            if target.extracting {
                try manager.stageUnzip(target.path, intoDirectory: directory, password: secret)
            } else {
                try manager.stageZip(target.path, intoDirectory: directory, password: secret)
            }
            onChanged()
            dismiss()
        } catch {
            // Backend returns sanitized errors; keep the sheet open for retry.
            failure = error.localizedDescription
        }
    }
}
