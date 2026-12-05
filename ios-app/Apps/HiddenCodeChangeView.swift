import SwiftUI

struct HiddenCodeChangeView: View {
    @ObservedObject var store: HiddenAppsStore
    var recovery = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var message: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(tr5("Change code", "غيّر الرمز", de: "Code ändern", ckb: "کۆد بگۆڕە", kmr: "Kodê biguherîne"))
                    .font(.headline)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }
                .accessibilityLabel(tr5("Cancel", "إلغاء", de: "Abbrechen", ckb: "هەڵوەشاندنەوە", kmr: "Betal bike"))
            }
            .padding(.horizontal, 24)
            HiddenPINPad(mode: .create, message: message) { code in
                do {
                    if recovery { try store.recoverPIN(code) }
                    else { try store.changeUnlockedPIN(code) }
                    dismiss()
                } catch {
                    message = tr5("Could not save the code. Close and try again.", "ما قدرنا نحفظ الرمز. سكّر وجرّب كمان.",
                                  de: "Code konnte nicht gespeichert werden. Schließen und erneut versuchen.",
                                  ckb: "نەتوانرا کۆدەکە پاشەکەوت بکرێت. دایبخە و دووبارە هەوڵ بدەوە.",
                                  kmr: "Kod nehat tomarkirin. Bigire û dîsa biceribîne.")
                }
            }
        }
        .foregroundStyle(.white)
        .background(Color(red: 0.065, green: 0.045, blue: 0.10).ignoresSafeArea())
        .environment(\.layoutDirection, .leftToRight)
        .onChange(of: phase) { p in
            if p != .active { store.cancelPINRecovery(); dismiss() }
        }
        .onDisappear { if recovery { store.cancelPINRecovery() } }
    }
}
