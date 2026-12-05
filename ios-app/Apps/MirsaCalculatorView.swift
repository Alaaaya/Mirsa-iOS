import SwiftUI

struct MirsaCalculatorView<Content: View>: View {
    @ObservedObject var store: HiddenAppsStore
    @ViewBuilder var content: () -> Content
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var calculator = MirsaCalculatorModel()
    @State private var firstCode: String?
    @State private var showPrivateContent = false
    @State private var setupFailed = false
    @State private var recoverySequence = MirsaCalculatorRecoverySequence()
    @State private var authenticatingRecovery = false
    @State private var showRecovery = false
    private let rows = [
        ["AC", "±", "%", "÷"], ["7", "8", "9", "×"],
        ["4", "5", "6", "−"], ["1", "2", "3", "+"], ["0", ".", "="]
    ]

    private var setupMessage: String {
        if setupFailed {
            return tr5("Try again with 4 to 6 digits, then press =.", "جرّب كمان برمز من 4 لـ 6 أرقام واكبس =",
                       de: "Erneut 4 bis 6 Ziffern eingeben und = drücken.",
                       ckb: "دووبارە ٤ بۆ ٦ ژمارە بنووسە و = دابگرە.",
                       kmr: "Dîsa 4 heta 6 reqeman binivîse û = bitikîne.")
        }
        if firstCode != nil {
            return tr5("Enter the code again and press =.", "اكتب الرمز مرة تانية واكبس =",
                       de: "Code erneut eingeben und = drücken.",
                       ckb: "کۆدەکە دووبارە بنووسە و = دابگرە.",
                       kmr: "Kodê dîsa binivîse û = bitikîne.")
        }
        return tr5("Choose a secret code and press =.", "اختار رمز سري واكبس =",
                   de: "Geheimcode wählen und = drücken.",
                   ckb: "کۆدێکی نهێنی هەڵبژێرە و = دابگرە.",
                   kmr: "Kodeke veşartî hilbijêre û = bitikîne.")
    }

    var body: some View {
        VStack(spacing: 20) {
            HStack {
                Text(tr5("Calculator", "آلة حاسبة", de: "Taschenrechner", ckb: "ژمێرەر", kmr: "Hesêbker"))
                    .font(.headline)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }
                .accessibilityLabel(personalText("Close", "سكّر"))
            }
            Spacer(minLength: 8)
            if !store.hasPIN && store.health == .ok {
                Text(setupMessage).font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
            }
            Text(calculator.display)
                .font(.system(size: 64, weight: .light, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.25)
                .frame(maxWidth: .infinity, minHeight: 88, alignment: .trailing)
                .padding(.horizontal, 8)
                .accessibilityIdentifier("calculator-display")
            VStack(spacing: 10) {
                ForEach(rows, id: \.self) { row in
                    HStack(spacing: 10) {
                        ForEach(row, id: \.self) { key in
                            Button { press(key) } label: {
                                Text(key).font(.system(size: 28, weight: .medium, design: .rounded))
                                    .frame(maxWidth: .infinity, minHeight: 64)
                                    .background(key == "=" ? Color.purple : (["+", "−", "×", "÷"].contains(key) ? Color(red: 0.26, green: 0.16, blue: 0.39) : Color(white: 0.14)),
                                                in: RoundedRectangle(cornerRadius: 20))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("calculator-key-" + key)
                        }
                    }
                }
            }
        }
        .padding(24).foregroundStyle(.white)
        .background(Color(red: 0.065, green: 0.045, blue: 0.10).ignoresSafeArea())
        .environment(\.layoutDirection, .leftToRight)
        .sheet(isPresented: $showPrivateContent, onDismiss: { store.lock() }) {
            HiddenAppsView(store: store, calculatorEntry: true) { content() }
        }
        .sheet(isPresented: $showRecovery, onDismiss: { store.cancelPINRecovery() }) {
            HiddenCodeChangeView(store: store, recovery: true)
        }
        .onAppear { store.lock(); store.reload() }
        .onDisappear {
            firstCode = nil; calculator.clear(); recoverySequence.clear()
            store.cancelPINRecovery(); store.lock()
        }
        .onChange(of: phase) { p in
            if p != .active {
                firstCode = nil; calculator.clear(); recoverySequence.clear()
                store.lock(); showPrivateContent = false
                if p == .background { store.cancelPINRecovery(); showRecovery = false }
            }
        }
    }

    private func press(_ key: String) {
        guard !authenticatingRecovery else { return }
        if recoverySequence.press(key), store.hasPIN, store.health == .ok {
            calculator.clear()
            authenticatingRecovery = true
            Task { @MainActor in
                let verified = await store.authenticatePINRecovery(reason: tr5(
                    "Verify your identity to choose a new code.", "أكّد هويتك لتختار رمز جديد.",
                    de: "Identität bestätigen, um einen neuen Code zu wählen.",
                    ckb: "ناسنامەت بسەلمێنە بۆ هەڵبژاردنی کۆدێکی نوێ.",
                    kmr: "Nasnameya xwe piştrast bike da ku kodeke nû hilbijêrî."))
                authenticatingRecovery = false
                if verified { showRecovery = true }
            }
            return
        }
        guard key == "=" else { calculator.press(key); return }
        if let code = calculator.takeCodeCandidate(), HiddenAppsStore.isValidPIN(code) {
            if !store.hasPIN && store.health == .ok {
                if let first = firstCode {
                    if first == code {
                        do {
                            try store.setPIN(code)
                            firstCode = nil; setupFailed = false
                            calculator.clear(); showPrivateContent = true
                            return
                        } catch { setupFailed = true; firstCode = nil }
                    } else { firstCode = nil; setupFailed = true }
                } else { firstCode = code; setupFailed = false }
                calculator.clear()
                return
            } else if case .success = store.unlock(code) {
                calculator.clear(); showPrivateContent = true
                return
            }
        } else if !store.hasPIN && store.health == .ok {
            setupFailed = true
        }
        calculator.press("=")
    }
}
