import SwiftUI
import UniformTypeIdentifiers

struct SigningRecipeDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data = Data()
    init(data: Data = Data()) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw SigningRecipe.Failure.invalid }
        _ = try SigningRecipe.decode(bytes)
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        _ = try SigningRecipe.decode(data)
        return FileWrapper(regularFileWithContents: data)
    }
}

/// Kept separate from the editor's result and certificate presenters.
struct SigningRecipeLauncher: View {
    let app: PersonalLibraryApp
    @Binding var draft: PersonalProjectDraft
    var disabled = false
    @State private var exporting = false
    @State private var importing = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(personalText("Signing recipe", "وصفة التوقيع"), systemImage: "square.and.arrow.up.on.square")
                .font(.headline).foregroundStyle(MirsaPalette.accentSoft)
            Text(personalText("Share the IPA link, add-on links and signing choices, without accounts, certificates or passwords.", "شارك رابط التطبيق والإضافات وخيارات التوقيع، بدون حسابات أو شهادات أو كلمات سر."))
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button { exporting = true } label: {
                    Label(personalText("Share recipe", "شارك الوصفة"), systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                Button { importing = true } label: {
                    Label(personalText("Import", "استيراد"), systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }.font(.subheadline.weight(.semibold)).buttonStyle(.bordered).tint(MirsaPalette.accentSoft)
        }.padding(16).appsGlass(cornerRadius: 22).disabled(disabled)
        .accessibilityIdentifier("mirsa.project.recipe")
        .sheet(isPresented: $exporting) { SigningRecipeExportView(app: app, draft: $draft) }
        .sheet(isPresented: $importing) { SigningRecipeImportView() }
    }
}

private struct RecipeSheet<Content: View>: View {
    let title: String
    var dismissDisabled = false
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) { content }
                    .padding(20).frame(maxWidth: 620).frame(maxWidth: .infinity)
            }
            .background { AuroraBackground().ignoresSafeArea() }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) {
                Button(personalText("Close", "إغلاق")) { dismiss() }.disabled(dismissDisabled)
            } }
        }.preferredColorScheme(.dark)
            .environment(\.layoutDirection, AppLanguageStore.snapshot == .arabic || AppLanguageStore.snapshot == .sorani ? .rightToLeft : .leftToRight)
    }
}

struct SigningRecipeExportView: View {
    let app: PersonalLibraryApp
    @Binding var draft: PersonalProjectDraft
    @ObservedObject private var tweaks = IPATweakLibrary.shared
    @State private var source = ""
    @State private var addonLinks: [String: String] = [:]
    @State private var prepared: SigningRecipe?
    @State private var message: String?
    @State private var document = SigningRecipeDocument()
    @State private var exporting = false

    var body: some View {
        RecipeSheet(title: personalText("Share signing recipe", "شارك وصفة التوقيع")) {
            Label(personalText("The same choices, anywhere", "نفس اختياراتك، بأي مكان"), systemImage: "sparkles")
                .font(.title2.weight(.semibold)).foregroundStyle(MirsaPalette.accentSoft)
            Text(personalText("Use public links you are allowed to share. Review their full paths for private information. Signed or login-protected links cannot be exported. Local file edits require a full project backup instead.", "حط روابط عامة مسموح تشاركها وراجع المسار الكامل حتى ما يكون فيه معلومات خاصة. روابط الدخول والروابط المؤقتة الموقّعة ما بتنشارك. تعديلات الملفات المحلية بدها نسخة احتياطية كاملة للمشروع."))
                .font(.footnote).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 14) {
                Text(personalText("Original IPA URL", "رابط IPA الأصلي")).font(.subheadline.weight(.semibold))
                recipeURLField("https://example.com/app.ipa", text: $source)
                ForEach(draft.tweakIDs, id: \.self) { id in
                    Text(tweaks.items.first(where: { $0.id == id })?.name ?? id.uuidString)
                        .font(.subheadline.weight(.medium))
                    recipeURLField("https://example.com/addon.deb", text: Binding(
                        get: { addonLinks[id.uuidString] ?? "" }, set: { addonLinks[id.uuidString] = $0 }))
                }
            }.padding(16).appsGlass(cornerRadius: 22)
            Button { prepare() } label: {
                Label(personalText("Review recipe", "راجع الوصفة"), systemImage: "checkmark.shield")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 48)
            }.buttonStyle(.borderedProminent).tint(MirsaPalette.accent)
            if let message { Text(message).font(.footnote).foregroundStyle(MirsaPalette.warning) }
            if let prepared {
                SigningRecipePreview(recipe: prepared)
                HStack {
                    Button { exporting = true } label: {
                        Label(personalText("Save file", "احفظ ملف"), systemImage: "doc.badge.arrow.up")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    if let link = try? prepared.shareLink() {
                        ShareLink(item: link) {
                            Label(personalText("Share link", "شارك رابط"), systemImage: "link")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                    }
                }.buttonStyle(.bordered).tint(MirsaPalette.accentSoft)
            }
        }
        .onAppear { source = draft.recipeSourceIPAURL ?? ""; addonLinks = draft.recipeAddonURLs ?? [:] }
        .onChange(of: source) { _, _ in prepared = nil }
        .onChange(of: addonLinks) { _, _ in prepared = nil }
        .onChange(of: draft) { _, updated in
            if let prepared, let current = try? SigningRecipeProject.export(draft: updated, source: source,
                addonURLs: updated.tweakIDs.map { addonLinks[$0.uuidString] ?? "" }, originalBundleID: app.bundleID), current == prepared { return }
            prepared = nil
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: "Mirsa-Signing-Recipe") { result in
            if case .failure(let error) = result { message = error.localizedDescription }
        }
    }
    private func prepare() {
        do {
            let recipe = try SigningRecipeProject.export(draft: draft, source: source,
                addonURLs: draft.tweakIDs.map { addonLinks[$0.uuidString] ?? "" }, originalBundleID: app.bundleID)
            // Provenance remains local. It is not a signing identity or a secret.
            draft.recipeSourceIPAURL = source
            draft.recipeAddonURLs = addonLinks
            document = SigningRecipeDocument(data: try recipe.encoded())
            prepared = recipe; message = nil
        } catch { prepared = nil; message = error.localizedDescription }
    }
}

struct SigningRecipeImportView: View {
    var initialRecipe: SigningRecipe? = nil
    var initialError: String? = nil
    @State private var link = ""
    @State private var recipe: SigningRecipe?
    @State private var pickingFile = false
    @State private var message: String?
    @State private var restored: PersonalLibraryApp?
    @StateObject private var restorer = SigningRecipeRestorer()

    var body: some View {
        RecipeSheet(title: personalText("Import signing recipe", "استيراد وصفة توقيع"), dismissDisabled: restorer.running) {
            Label(personalText("Review before downloading", "راجع قبل التحميل"), systemImage: "doc.text.magnifyingglass")
                .font(.title2.weight(.semibold)).foregroundStyle(MirsaPalette.accentSoft)
            Text(personalText("Recipes are untrusted instructions. Importing downloads the listed files into a new editable project. Nothing is signed or installed. Review the code sources and all options first; choose your own certificate later.", "الوصفات تعليمات من مصدر خارجي. الاستيراد بيحمّل الملفات المعروضة لمشروع جديد قابل للتعديل، بدون توقيع أو تثبيت. راجع مصادر الإضافات وكل الخيارات أولاً، وبعدين اختار شهادتك بنفسك."))
                .font(.footnote).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 12) {
                recipeURLField("mirsa://recipe#…", text: $link)
                HStack {
                    Button(personalText("Review link", "راجع الرابط")) {
                        do { recipe = try SigningRecipe.decodeLink(link.trimmingCharacters(in: .whitespacesAndNewlines)); message = nil; restored = nil }
                        catch { recipe = nil; message = error.localizedDescription }
                    }.frame(maxWidth: .infinity, minHeight: 44)
                    Button { pickingFile = true } label: {
                        Label(personalText("Choose file", "اختار ملف"), systemImage: "folder")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                }.buttonStyle(.bordered).tint(MirsaPalette.accentSoft)
            }.padding(16).appsGlass(cornerRadius: 22).disabled(restorer.running)
            if let recipe {
                SigningRecipePreview(recipe: recipe)
                if restored == nil {
                    Button { restore(recipe) } label: {
                        Label(personalText("Download and restore settings", "حمّل ورجّع الإعدادات"), systemImage: "arrow.down.doc")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 48)
                    }.buttonStyle(.borderedProminent).tint(MirsaPalette.accent).disabled(restorer.running)
                        .accessibilityIdentifier("mirsa.recipe.restore")
                }
            }
            if restorer.running { ProgressView(restorer.progress).tint(MirsaPalette.accentSoft) }
            if let message { Text(message).font(.footnote).foregroundStyle(MirsaPalette.warning) }
            if let restored {
                Text(restorer.progress).font(.footnote).foregroundStyle(MirsaPalette.success)
                NavigationLink { PersonalProjectDetailView(app: restored) } label: {
                    Label(personalText("Open signing settings", "افتح إعدادات التوقيع"), systemImage: "slider.horizontal.3")
                        .frame(maxWidth: .infinity, minHeight: 48)
                }.buttonStyle(.borderedProminent).tint(MirsaPalette.accent)
            }
        }
        .interactiveDismissDisabled(restorer.running)
        .onAppear { if recipe == nil { recipe = initialRecipe }; if message == nil { message = initialError } }
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.json, .data]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                guard url.isFileURL else { throw SigningRecipe.Failure.invalid }
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true,
                      let size = values.fileSize, size > 0, size <= SigningRecipe.maximumBytes else { throw SigningRecipe.Failure.invalid }
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                recipe = try SigningRecipe.decode(file.read(upToCount: SigningRecipe.maximumBytes + 1) ?? Data())
                restored = nil; message = nil
            } catch { recipe = nil; message = error.localizedDescription }
        }
    }
    private func restore(_ recipe: SigningRecipe) {
        guard !restorer.running else { return }
        Task { @MainActor in
            do { restored = try await restorer.restore(recipe); message = nil }
            catch { message = error.localizedDescription }
        }
    }
}

private func recipeURLField(_ placeholder: String, text: Binding<String>) -> some View {
    TextField(placeholder, text: text, axis: .vertical)
        .font(.footnote.monospaced()).lineLimit(1...4)
        .keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
        .padding(12).background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
        .environment(\.layoutDirection, .leftToRight)
}

private struct SigningRecipePreview: View {
    let recipe: SigningRecipe
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(personalText("Recipe contents", "محتويات الوصفة"), systemImage: "list.bullet.rectangle")
                .font(.headline).foregroundStyle(MirsaPalette.accentSoft)
            Text(recipe.sourceIPAURL).font(.caption.monospaced()).textSelection(.enabled)
            ForEach(recipe.addonURLs, id: \.self) { url in
                Label(url, systemImage: "puzzlepiece.extension").font(.caption.monospaced()).textSelection(.enabled)
            }
            Divider().overlay(Color.white.opacity(0.1))
            LabeledContent(personalText("Name", "الاسم"), value: recipe.options.name)
            LabeledContent(personalText("Bundle ID", "معرّف التطبيق"), value: recipe.options.bundleID)
            LabeledContent(personalText("Version", "الإصدار"), value: recipe.options.version)
            LabeledContent(personalText("Minimum iOS", "أقل إصدار iOS"), value: recipe.options.minimumOS)
            LabeledContent(personalText("Output", "ملف الإخراج"), value: recipe.options.outputFilename + "." + recipe.options.exportExtension)
            LabeledContent(personalText("Game mode", "وضع الألعاب"), value: recipe.options.gameMode)
            ForEach(recipe.options.flags.keys.sorted(), id: \.self) { key in
                LabeledContent(recipeFlagLabel(key), value: recipe.options.flags[key] == true ? personalText("On", "مفعّل") : personalText("Off", "متوقف"))
            }
            Text(personalText("No accounts, certificate files, passwords, device identifiers or private local files are included.", "ما فيها حسابات أو ملفات شهادات أو كلمات سر أو معرّفات جهاز أو ملفات محلية خاصة."))
                .font(.caption).foregroundStyle(.secondary)
        }.font(.footnote).padding(16).appsGlass(cornerRadius: 22)
    }
    private func recipeFlagLabel(_ key: String) -> String {
        let arabic = ["fileSharing": "مشاركة الملفات", "removeURLSchemes": "إزالة مخططات الروابط", "removeEmbeddedProfile": "إزالة البروفايل المضمّن",
            "removeWatchApp": "إزالة تطبيق الساعة", "removeExtensions": "إزالة ملحقات التطبيق", "removeAppClips": "إزالة App Clips",
            "translateArabic": "التعريب", "appLock": "قفل التطبيق", "longShot": "لقطة طويلة", "keyboardBar": "شريط لوحة المفاتيح",
            "listMotion": "حركة القوائم", "adBlock": "حجب الإعلانات", "inspector": "الفاحص", "liveEdit": "التعديل المباشر",
            "backgroundNotifications": "إشعارات الخلفية", "backgroundAudio": "صوت بالخلفية", "backgroundLocation": "الموقع بالخلفية",
            "linkedDeviceNotifications": "نسخة الجهاز المرتبط", "strictProfile": "مطابقة البروفايل", "fixDarkIcon": "إصلاح الأيقونة الداكنة",
            "fixWhiteIcon": "إصلاح الأيقونة البيضاء", "newTweaksFirst": "الإضافات الجديدة أولاً", "directInjection": "الحقن المباشر",
            "executablePreflight": "فحص الملفات التنفيذية", "signTestCopy": "نسخة تجربة منفصلة"]
        return personalText(key, arabic[key] ?? key)
    }
}

/// Deep links contain only inline JSON. Opening one never issues a network request.
struct SigningRecipeIncoming: Identifiable {
    let id = UUID()
    let recipe: SigningRecipe?
    let error: String?
    init(url: URL) {
        do { recipe = try SigningRecipe.decodeLink(url.absoluteString); error = nil }
        catch { recipe = nil; self.error = error.localizedDescription }
    }
}
