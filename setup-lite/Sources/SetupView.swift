import SwiftUI
import UniformTypeIdentifiers

struct SetupView: View {
    @StateObject private var m = SetupModel()
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @State private var picking = false

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            VStack(spacing: 22) {
                Spacer(minLength: 20)
                Image(systemName: "sailboat.fill").font(.system(size: 54)).foregroundColor(Theme.purple)
                Text("مرسى").font(.system(size: 34, weight: .bold))
                Text(m.title).font(.headline).multilineTextAlignment(.center)
                if let d = m.detail { Text(d).font(.footnote).foregroundColor(.secondary).multilineTextAlignment(.center) }

                if m.phase == .login {
                    VStack(spacing: 10) {
                        field("Apple ID", text: $email, secure: false)
                        field("كلمة السر", text: $password, secure: true)
                    }
                }
                if m.phase == .twoFactor {
                    field("رمز التحقق", text: $code, secure: false).keyboardType(.numberPad)
                }
                if m.busy || m.progress != nil {
                    ProgressView(value: m.progress ?? 0).tint(Theme.purple).opacity(m.progress == nil ? 0.4 : 1)
                }
                if let e = m.error {
                    Text(e).font(.footnote).foregroundColor(Theme.bad).multilineTextAlignment(.center)
                }
                if m.phase == .network {
                    HStack(spacing: 10) {
                        sec("فتح LocalDevVPN") { m.openLocalDevVPN() }
                        sec("الإعدادات") { m.openSettings() }
                    }
                }
                if m.phase == .pairing && !m.busy { sec("استيراد ملف الربط") { picking = true } }
                if m.canCancel { sec("إلغاء التنزيل") { m.cancelDownload() } }
                Spacer()
                Button(action: act) {
                    Text(m.buttonTitle).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 16)
                        .background(m.busy && m.phase != .twoFactor ? Theme.purple.opacity(0.4) : Theme.purple)
                        .foregroundColor(.white).clipShape(RoundedRectangle(cornerRadius: 16))
                }
                .disabled(m.busy && m.phase != .twoFactor)
            }
            .padding(24)
        }
        .environment(\.layoutDirection, .leftToRight)
        .fileImporter(isPresented: $picking, allowedContentTypes: [UTType(filenameExtension: "mobiledevicepairing") ?? .data, UTType(filenameExtension: "mobilepair") ?? .data, .propertyList, .data]) { r in
            if case .success(let u) = r { m.importPairing(u) }
        }
        .task { await m.start() }
        .onChange(of: m.handoffEmail) { _, e in if let e, email.isEmpty { email = e } }
    }

    private func sec(_ t: String, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { Text(t).font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 12).background(Theme.card).foregroundColor(Theme.purple).clipShape(RoundedRectangle(cornerRadius: 12)) }
    }

    private func field(_ ph: String, text: Binding<String>, secure: Bool) -> some View {
        Group {
            if secure { SecureField(ph, text: text) } else { TextField(ph, text: text).textInputAutocapitalization(.never).autocorrectionDisabled() }
        }
        .padding(14).background(Theme.card).clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func act() {
        switch m.phase {
        case .login: m.login(email: email.trimmingCharacters(in: .whitespaces), password: password); password = ""
        case .twoFactor: m.answerTwoFactor(code.trimmingCharacters(in: .whitespaces)); code = ""
        default: m.primary()
        }
    }
}
