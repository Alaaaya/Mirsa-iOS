import SwiftUI

/// Self-contained auto-update controls. The central owner places this in the Apps settings sheet.
struct AutoUpdateSettingsView: View {
    @State private var settings = AutoUpdateSettings.load()
    let apps: [ManagedApp]

    var body: some View {
        VStack(alignment: .leading, spacing: MirsaSpacing.m) {
            Toggle(tr5("Auto-update Store apps", "تحديث تلقائي لتطبيقات الستور", de: "Store-Apps automatisch aktualisieren", ckb: "نوێکردنەوەی خۆکاری ئەپەکانی ستۆر", kmr: "Nûvekirina otomatîk a Store"), isOn: bind(\.globalEnabled))
            Toggle(tr5("Wi-Fi only", "واي فاي فقط", de: "Nur WLAN", ckb: "تەنها وایفای", kmr: "Tenê Wi-Fi"), isOn: bind(\.wifiOnly))
            ForEach(apps.filter { (try? AutoUpdateRecipeCapture.store.load(bundleID: $0.id)) != nil }) { app in
                Toggle(app.name, isOn: Binding(get: { settings.enabled(app.id) },
                                               set: { settings.perApp[app.id] = $0; settings.save() }))
            }
            Text(tr5("Saved signing choices, add-ons and sounds are replayed through native installation. Certificate installer handoffs stay pending with auto-update off until installation can be verified.",
                     "خيارات التوقيع والإضافات والأصوات المحفوظة بتنعاد بالتثبيت الأصلي. فتح مثبّت الشهادة بيضل معلّق والتحديث التلقائي مطفّي لحد ما نقدر نتأكد من التثبيت.",
                     de: "Gespeicherte Signieroptionen, Add-ons und Sounds werden erneut angewendet. Zertifikats-Installer bleiben bis zur verifizierten Installation ausstehend und automatisch aus.",
                     ckb: "هەڵبژاردەکانی واژۆکردن و دەنگەکان دووبارە جێبەجێ دەکرێن. دامەزراندن بە بڕوانامە تا پشتڕاستکردنەوە چاوەڕوانە و نوێکردنەوەی خۆکاری ناچالاکە.",
                     kmr: "Vebijarkên îmzekirinê û deng dîsa tên sepandin. Sazkirina sertîfîkayê heta piştrastkirinê li bendê dimîne û nûvekirina otomatîk neçalak e.")).font(.caption)
        }
    }
    private func bind(_ k: WritableKeyPath<AutoUpdateSettings, Bool>) -> Binding<Bool> {
        Binding(get: { settings[keyPath: k] }, set: { settings[keyPath: k] = $0; settings.save() })
    }
}
