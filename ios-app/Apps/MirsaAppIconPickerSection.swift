import SwiftUI
import UIKit

/// Uses the actual bundled Home Screen renditions, without a duplicate preview image.
struct MirsaAppIconPickerSection: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var selected = UIApplication.shared.alternateIconName
    @State private var changing = false
    @State private var failure: String?

    var body: some View {
        Section(tr("App icon", "أيقونة التطبيق", ckb: "ئایکۆنی ئەپ", kmr: "Îkona sepanê")) {
            choice(nil, title: tr("Default", "الافتراضية", ckb: "بنەڕەتی", kmr: "Bingehîn"))
            choice("MirsaIconCrescent", title: tr("Crescent", "الهلال", ckb: "مانگی نوێ", kmr: "Heyva nû"))
            choice("MirsaIconDark", title: tr("Midnight", "الليل", ckb: "نیوەشەو", kmr: "Nîvê şevê"))
            choice("MirsaIconYellow", title: tr("Sunshine", "الشمس", ckb: "تیشکی خۆر", kmr: "Tîrêjên rojê"))
            choice("MirsaIconOrange", title: tr("Sunset", "الغروب", ckb: "خۆرئاوابوون", kmr: "Rojava"))
        }
        .disabled(changing || !UIApplication.shared.supportsAlternateIcons)
        .onAppear { selected = UIApplication.shared.alternateIconName }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { selected = UIApplication.shared.alternateIconName }
        }
        .alert(tr("App icon", "أيقونة التطبيق", ckb: "ئایکۆنی ئەپ", kmr: "Îkona sepanê"),
               isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button(tr("OK", "تمام", ckb: "باشە", kmr: "Baş e"), role: .cancel) { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private func choice(_ name: String?, title: String) -> some View {
        Button {
            guard !changing, selected != name else { return }
            changing = true
            UIApplication.shared.setAlternateIconName(name) { error in
                Task { @MainActor in
                    changing = false
                    selected = UIApplication.shared.alternateIconName
                    failure = error == nil ? nil : tr(
                        "The app icon could not be changed. Please try again.",
                        "ما قدرنا نغيّر أيقونة التطبيق. جرّب مرة تانية.",
                        ckb: "ئایکۆنی ئەپ نەگۆڕدرا. تکایە دووبارە هەوڵ بدەوە.",
                        kmr: "Îkona sepanê nehat guhertin. Ji kerema xwe dîsa biceribîne.")
                }
            }
        } label: {
            HStack(spacing: 12) {
                if let image = preview(name) {
                    Image(uiImage: image).resizable().interpolation(.high)
                        .scaledToFit().frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityHidden(true)
                }
                Text(title).foregroundStyle(.primary)
                Spacer()
                if selected == name {
                    Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true)
                }
            }.contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected == name ? [.isSelected] : [])
    }

    private func preview(_ name: String?) -> UIImage? {
        let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any]
        let entry: [String: Any]?
        if let name {
            entry = (icons?["CFBundleAlternateIcons"] as? [String: [String: Any]])?[name]
        } else {
            entry = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        }
        for file in (entry?["CFBundleIconFiles"] as? [String] ?? []).reversed() {
            if let image = UIImage(named: file) { return image }
        }
        return nil
    }
}
