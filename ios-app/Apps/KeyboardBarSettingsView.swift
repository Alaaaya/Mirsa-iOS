import SwiftUI

struct KeyboardBarSettingsView: View {
    @State private var config = KeyboardBarConfiguration()
    @State private var loaded = false
    @State private var failure: String?
    @State private var emojiInput = ""
    @ObservedObject private var signing = PersonalSigningOperation.shared
    @StateObject private var library = PersonalAppsLibrary.shared
    @State private var enabled: [UUID: Bool] = [:]
    static var title: String { tr5("Keyboard bar", "شريط الكيبورد", de: "Tastaturleiste", ckb: "ستوونی کیبۆرد", kmr: "Darika klavyeyê") }

    var body: some View {
        Form {
            Section {
                Label(Self.title, systemImage: "keyboard")
                    .font(.headline).foregroundStyle(MirsaPalette.accent)
                Text(SigningAddonsText.resign).font(.footnote)
                Text(tr5("These settings are copied when signing. Each app keeps its own local changes. No cross-app live access is enabled.",
                         "هالإعدادات بتنتسخ وقت التوقيع. كل تطبيق بيحتفظ بتعديلاته المحلية، وما في وصول مباشر بين التطبيقات.",
                         de: "Diese Einstellungen werden beim Signieren kopiert. Jede App behält ihre lokalen Änderungen. Kein Live-Zugriff zwischen Apps.",
                         ckb: "ڕێکخستنەکان لە کاتی واژۆکردن کۆپی دەکرێن. هەر ئەپێک گۆڕانکارییەکانی خۆی دەهێڵێتەوە.",
                         kmr: "Mîheng di dema îmzekirinê de tên kopîkirin. Her sepan guhertinên xwe diparêze."))
                    .font(.caption).foregroundStyle(MirsaPalette.textSecondary)
            }
            appearance
            tools
            emoji
            snippets
            Section {
                ForEach(library.apps.filter { !$0.projectPolicy.isArchived }) { app in
                    Toggle(isOn: Binding(get: { enabled[app.id] ?? false }, set: { setEnabled($0, app: app) })) {
                        VStack(alignment: .leading) {
                            Text(app.name)
                            Text(app.bundleID).font(.caption2).foregroundStyle(MirsaPalette.textSecondary).lineLimit(1)
                        }
                    }
                    .disabled(signing.running || !app.projectPolicy.allowsMutation)
                }
            } header: {
                Text(tr5("Enable for projects", "التفعيل حسب المشروع", de: "Für Projekte aktivieren", ckb: "چالاککردن بۆ پڕۆژەکان", kmr: "Ji bo projeyan çalak bike"))
            } footer: { Text(SigningAddonsText.resign) }
        }
        .navigationTitle(Self.title).navigationBarTitleDisplayMode(.inline)
        .environment(\.layoutDirection, .leftToRight)
        .tint(MirsaPalette.accent)
        .task { load() }
        .onChange(of: config) { _, value in
            guard loaded else { return }
            do { try value.save() } catch { failure = error.localizedDescription }
        }
        .alert(L.t("settings.title"), isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button(L.t("settings.done")) { failure = nil }
        } message: { Text(failure ?? "") }
        .disabled(!loaded || signing.running)
    }
    private var appearance: some View {
        Section {
            Picker(tr5("Show", "العرض", de: "Anzeige", ckb: "پیشاندان", kmr: "Nîşan"), selection: $config.mode) {
                ForEach(["tools", "emoji", "both"], id: \.self) { Text(label($0)).tag($0) }
            }
            Picker(tr5("Layout", "شكل الشريط", de: "Anordnung", ckb: "شێواز", kmr: "Rêzkirin"), selection: $config.layout) {
                ForEach(["single", "double"], id: \.self) { Text(label($0)).tag($0) }
            }
            Picker(tr5("Tool display", "عرض الأدوات", de: "Werkzeugdarstellung", ckb: "پیشاندانی ئامراز", kmr: "Nîşandana amûran"), selection: $config.displayStyle) {
                ForEach(["icons", "text"], id: \.self) { Text(label($0)).tag($0) }
            }
            Picker(tr5("Color", "اللون", de: "Farbe", ckb: "ڕەنگ", kmr: "Reng"), selection: $config.colorMode) {
                ForEach(["automatic", "purple", "adaptive", "custom", "glass"], id: \.self) { Text(label($0)).tag($0) }
            }
            if config.colorMode == "custom" {
                ColorPicker(label("custom"), selection: Binding(get: {
                    let rgb = config.validated().customColor
                    return Color(red: rgb[0], green: rgb[1], blue: rgb[2])
                }, set: { color in
                    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
                    if UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) { config.customColor = [Double(r), Double(g), Double(b)] }
                }), supportsOpacity: false)
            }
            Toggle(tr5("Haptics", "الاهتزاز", de: "Haptik", ckb: "لەرزین", kmr: "Lerzîn"), isOn: $config.haptics)
            Toggle(label("allowEngines"), isOn: $config.allowEngines)
        }
    }
    private var tools: some View {
        Section {
            ForEach(config.toolOrder, id: \.self) { key in
                Toggle(label(key), isOn: Binding(get: { config.enabledTools.contains(key) }, set: { on in
                    config.enabledTools.removeAll { $0 == key }
                    if on { config.enabledTools.append(key) }
                }))
            }.onMove { config.toolOrder.move(fromOffsets: $0, toOffset: $1) }
        } header: { HStack { Text(label("tools")); Spacer(); EditButton() } }
    }
    private var emoji: some View {
        Section {
            Toggle(label("emoji"), isOn: $config.emojiEnabled)
            Toggle(tr5("Recent emoji", "الإيموجي الأخيرة", de: "Letzte Emoji", ckb: "دواین ئیمۆجی", kmr: "Emojiyên dawî"), isOn: $config.autoRecent)
            ForEach(Array(config.chosen.enumerated()), id: \.offset) { _, item in Text(item) }
                .onDelete { config.chosen.remove(atOffsets: $0) }
                .onMove { config.chosen.move(fromOffsets: $0, toOffset: $1) }
            HStack {
                TextField(label("emoji"), text: $emojiInput).autocorrectionDisabled()
                Button {
                    var candidate = config; candidate.chosen.append(emojiInput)
                    config.chosen = candidate.validated().chosen; emojiInput = ""
                } label: { Image(systemName: "plus") }
                .accessibilityLabel(tr5("Add emoji", "إضافة إيموجي", de: "Emoji hinzufügen", ckb: "زیادکردنی ئیمۆجی", kmr: "Emoji zêde bike"))
                    .disabled(emojiInput.isEmpty || config.chosen.count >= 512)
            }
        } header: { HStack { Text(label("emoji")); Spacer(); EditButton() } }
    }
    private var snippets: some View {
        Section {
            Toggle(tr5("Include snippets in signed apps", "ضمّن النصوص بالتطبيقات الموقّعة", de: "Textbausteine in signierte Apps aufnehmen", ckb: "دەقەکان لە ئەپە واژۆکراوەکان دابنێ", kmr: "Nivîsan di sepanên îmzekirî de bihewîne"), isOn: $config.includeSnippets)
            ForEach($config.snippets) { $snippet in
                VStack {
                    TextField(tr5("Label", "الاسم", de: "Bezeichnung", ckb: "ناو", kmr: "Nav"), text: $snippet.label)
                    TextField(tr5("Email, phone, address or text", "إيميل، رقم، عنوان أو نص", de: "E-Mail, Telefon, Adresse oder Text", ckb: "ئیمەیڵ، تەلەفۆن، ناونیشان یان دەق", kmr: "E-name, telefon, navnîşan an nivîs"), text: $snippet.value, axis: .vertical)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
                }
            }.onDelete { config.snippets.remove(atOffsets: $0) }
            Button {
                config.snippets.append(.init(label: "", value: ""))
            } label: { Label(tr5("Add snippet", "إضافة نص", de: "Textbaustein hinzufügen", ckb: "زیادکردنی دەق", kmr: "Nivîs zêde bike"), systemImage: "plus") }
                .disabled(config.snippets.count >= 20)
        } header: {
            HStack { Text(tr5("My snippets", "نصوصي", de: "Meine Textbausteine", ckb: "دەقەکانم", kmr: "Nivîsên min")); Spacer(); EditButton() }
        } footer: {
            Text(tr5("Enter only what you choose to share. When enabled, these values are embedded in every app you sign with the keyboard bar and can be read by that app. Re-signing with changed shared settings replaces local overrides. Unchanged shared settings preserve local edits.",
                     "اكتب بس المعلومات اللي بدك تشاركها. إذا فعّلت الخيار، بتنحفظ هالقيم بكل تطبيق بتوقّعه مع شريط الكيبورد والتطبيق بيقدر يقراها. إعادة التوقيع بإعدادات مشتركة جديدة بتبدّل التعديلات المحلية. إذا الإعدادات ما تغيّرت، تعديلات التطبيق بتضل.",
                     de: "Nur freiwillig geteilte Daten eingeben. Aktivierte Werte werden in jede App mit Tastaturleiste eingebettet und sind für diese lesbar. Geänderte gemeinsame Einstellungen ersetzen lokale Anpassungen beim erneuten Signieren. Unveränderte Einstellungen erhalten sie.",
                     ckb: "تەنها زانیارییەک بنووسە کە دەتەوێت هاوبەشی بکەیت. ئەم نرخانە لە هەر ئەپێکی واژۆکراو دادەنرێن و ئەپەکە دەتوانێت بیانخوێنێتەوە.",
                     kmr: "Tenê agahiyên ku dixwazî parve bikî binivîse. Nirx di her sepana bi darikê de tên tomarkirin û sepan dikare wan bixwîne."))
        }
    }
    private func load() {
        do {
            config = try KeyboardBarConfiguration.load()
            for app in library.apps { enabled[app.id] = try ProjectAttachmentStore.draft(app).keyboardBar ?? false }
            loaded = true
        } catch { failure = error.localizedDescription }
    }
    private func setEnabled(_ value: Bool, app: PersonalLibraryApp) {
        do {
            let projectLease = try library.beginMutation(for: app.id)
            defer { library.mutationFence.end(projectLease) }
            let ownership = PortableBackup43Ownership.shared
            let mutation = try ownership.beginMutation()
            defer { ownership.endMutation(mutation) }
            var draft = try ProjectAttachmentStore.draft(app)
            draft.keyboardBar = value
            try JSONEncoder().encode(draft).write(to: library.draftURL(app), options: [.atomic, .completeFileProtection])
            enabled[app.id] = value
        } catch { failure = error.localizedDescription }
    }
    private func label(_ key: String) -> String { KeyboardBarSettingsText.label(key) }
}
