import SwiftUI
import UniformTypeIdentifiers
import PhotosUI
import ImageIO

struct PersonalProjectDetailView: View {
    let app: PersonalLibraryApp
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var library = PersonalAppsLibrary.shared
    @StateObject private var tweaks = IPATweakLibrary.shared
    @State private var storedDraft = PersonalProjectDraft()
    @State private var draftTicket: PersonalProjectMutationFence.Ticket?
    /// Every writeback, including nested field bindings and menu actions, must
    /// still belong to the generation that supplied this editor's baseline.
    private var draft: PersonalProjectDraft {
        get { storedDraft }
        nonmutating set {
            do {
                guard let draftTicket else { throw PersonalProjectMutationFence.AccessError.unavailable }
                let projectLease = try library.mutationFence.begin(draftTicket)
                defer { library.mutationFence.end(projectLease) }
                let ownership = PortableBackup43Ownership.shared
                let rootLease = try ownership.beginMutation()
                defer { ownership.endMutation(rootLease) }
                storedDraft = newValue
            } catch { message = error.localizedDescription }
        }
    }
    private func draftBinding<Value>(_ keyPath: WritableKeyPath<PersonalProjectDraft, Value>) -> Binding<Value> {
        Binding(get: { draft[keyPath: keyPath] }, set: { value in
            var updated = draft
            updated[keyPath: keyPath] = value
            draft = updated
        })
    }
    @AppStorage(InjectionDefaults.methodKey) private var globalInjectionMethod = InjectionMethod.direct.rawValue
    @State private var loaded = false
    @StateObject private var keyboard = MirsaKeyboardVisibility()
    @State private var identities: [PersonalIdentityVault.SavedIdentity] = []
    @State private var selectedID: String?
    @State private var showCertificates = false
    @StateObject private var soundEditor = SigningSoundEditorModel()
    @State private var soundProjectTicket: PersonalProjectMutationFence.Ticket?
    @State private var showSounds = false
    @State private var pickingTweak = false
    @State private var configBusy = false
    @StateObject private var intake = PersonalProjectIntake()
    @ObservedObject var signing = PersonalSigningOperation.shared
    @State private var consumedResult: UUID?
    private var projectPolicy: PersonalProjectPolicy? {
        guard library.loadError == nil else { return nil }
        return library.apps.first(where: { $0.id == app.id })?.projectPolicy
    }
    private var projectEditable: Bool { projectPolicy?.allowsMutation == true }
    private var busy: Bool { !loaded || intake.queued || tweaks.importing || configBusy || signing.running || soundEditor.busy }
    @State private var message: String?
    @State private var resultAlert: String?
    @State private var collisionPromptNames: [String]?
    // #44: the result alert offers the direct-injection retry when signing
    // failed on the LoadControl eager graph while direct injection is off.
    @State private var eagerRetryOffered = false
    @State private var output: URL?
    @State private var sharing = false
    @State private var icon: UIImage?
    @State private var iconPhoto: PhotosPickerItem?
    @State private var pickingIconPhoto = false
    @State private var pickingIcon = false
    @State private var extensionCount: Int?
    @State private var deps: [String]?
    @State private var existingLibraries: [ExistingProjectLibrary] = []
    @State private var showDeps = false
    @State private var pickingEntitlements = false
    @State private var preflightReview: String?
    @State private var preflightAttempt = PersonalPreflightAttempt()
    @State private var preflightTask: Task<Void, Never>?
    @StateObject private var draftWriter = PersonalProjectDraftWriter()
    @State private var draftDestination: URL?
    /// Suppress the next change caused by a disk refresh, not the user's next edit.
    @State private var restoredDraftBaseline: PersonalProjectDraft?
    @State private var scrolling = false
    @State private var workspace: ProjectFolderLocation?
    @State private var showProjectLogs = false
    @State private var showInstallLog = false
    /// Linked-device steps sheet (patch #10) for the attempt that just finished.
    @State private var linkedStepsPlan: LinkedDeviceNotifications.Plan?
    @StateObject private var versionArchive = MirsaVersionArchive.shared

    private enum ProjectInputKind { case tweak, iconFile, iconPhoto, entitlements }
    @State private var tweakInputTicket: PersonalProjectMutationFence.Ticket?
    @State private var iconInputTicket: PersonalProjectMutationFence.Ticket?
    @State private var entitlementsInputTicket: PersonalProjectMutationFence.Ticket?

    /// A provider/Photos picker can outlive a lock/unlock or restore. Capture
    /// its generation when opening it, not when the delayed selection arrives.
    private func openProjectInput(_ kind: ProjectInputKind) {
        do {
            let ticket = try library.mutationTicket(for: app.id)
            switch kind {
            case .tweak: tweakInputTicket = ticket; pickingTweak = true
            case .iconFile: iconInputTicket = ticket; pickingIcon = true
            case .iconPhoto: iconInputTicket = ticket; pickingIconPhoto = true
            case .entitlements: entitlementsInputTicket = ticket; pickingEntitlements = true
            }
        } catch { message = error.localizedDescription }
    }

    private func withProjectInput(_ ticket: PersonalProjectMutationFence.Ticket?,
                                  _ work: () throws -> Void) throws {
        guard let ticket else { throw PersonalProjectMutationFence.AccessError.stale }
        let lease = try library.mutationFence.begin(ticket)
        defer { library.mutationFence.end(lease) }
        let root = PortableBackup43Ownership.shared
        let rootLease = try root.beginMutation()
        defer { root.endMutation(rootLease) }
        try work()
    }

    private var configOnly: Bool { selected == nil }
    private var selected: PersonalIdentityVault.SavedIdentity? {
        identities.first { $0.id == selectedID } ?? identities.first
    }
    private func tweak(_ id: UUID) -> IPATweak? { tweaks.items.first { $0.id == id } }

    private var editorImportPresentation: some View {
        classicPage
        .preferredColorScheme(MirsaPalette.scheme)
        .environment(\.layoutDirection, .leftToRight)
        .sheet(isPresented: $showCertificates, onDismiss: { Task { await reloadIdentities() } }) { PersonalCertificateManagerView() }
        .sheet(isPresented: $showSounds) {
            SigningSoundEditor(ipa: library.url(app), model: soundEditor,
                               recipe: draft.soundReplacements ?? [],
                               projectTicket: soundProjectTicket,
                               onSave: { recipe in
                                   guard let soundProjectTicket,
                                         let lease = try? library.mutationFence.begin(soundProjectTicket) else { return }
                                   defer { library.mutationFence.end(lease) }
                                   draft.soundReplacements = recipe
                               })
                .presentationBackground { AuroraBackground().ignoresSafeArea(edges: .bottom) }
        }
        .sheet(isPresented: $pickingTweak) {
            DocumentPickerView(allowedContentTypes: ["zip", "dylib", "deb", "framework"].compactMap { UTType(filenameExtension: $0) } + [.data]) { url in
                // Capture BEFORE intake. A lock/unlock or restore while the
                // import awaits must never authorize an old callback anew.
                let ticket: PersonalProjectMutationFence.Ticket
                do {
                    guard let original = tweakInputTicket else { throw PersonalProjectMutationFence.AccessError.stale }
                    try withProjectInput(original) {}
                    ticket = original
                }
                catch { message = error.localizedDescription; return }
                intake.beginImport(url, library: tweaks) { result in
                    guard let lease = try? library.mutationFence.begin(ticket) else { return }
                    defer { library.mutationFence.end(lease) }
                    let ownership = PortableBackup43Ownership.shared
                    guard let rootLease = try? ownership.beginMutation() else { return }
                    defer { ownership.endMutation(rootLease) }
                    switch result {
                    case .success(let imported):
                        if !draft.tweakIDs.contains(imported.id) { draft.tweakIDs.append(imported.id); maybeLoadTargets() }
                    case .failure(let error): message = error.localizedDescription
                    }
                }
            }
        }
        .sheet(item: $tweaks.pendingImport, onDismiss: { tweaks.finishImportSelection(nil) }) { choice in
            IPATweakImportSelectionView(choice: choice) { tweaks.finishImportSelection($0) }
        }
        .fileImporter(isPresented: $pickingIcon, allowedContentTypes: [.image]) { result in
            do {
                let url = try result.get()
                guard let ticket = iconInputTicket else { throw PersonalProjectMutationFence.AccessError.stale }
                let projectLease = try library.mutationFence.begin(ticket)
                let rootLease: PortableBackup43Ownership.MutationLease
                do { rootLease = try PortableBackup43Ownership.shared.beginMutation() }
                catch { library.mutationFence.end(projectLease); throw error }
                Task {
                    defer {
                        PortableBackup43Ownership.shared.endMutation(rootLease)
                        library.mutationFence.end(projectLease)
                    }
                    do {
                        let data = try await Task.detached(priority: .userInitiated) { () -> Data in
                            let scoped = url.startAccessingSecurityScopedResource()
                            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                            guard ((try url.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? Int.max) <= 16 * 1024 * 1024 else {
                                throw SideloadError.message("Choose an image smaller than 16 MB.")
                            }
                            return try Data(contentsOf: url)
                        }.value
                        try Task.checkCancellation()
                        try setProjectIcon(data)
                    } catch { message = error.localizedDescription }
                }
            } catch { message = error.localizedDescription }
        }
        // Keep the presenter on the editor, not inside the transient Menu.
        .photosPicker(isPresented: $pickingIconPhoto, selection: $iconPhoto, matching: .images)
        .onChange(of: iconPhoto) { _, selection in
            guard let selection else { return }
            let projectLease: PersonalProjectMutationFence.Lease
            let rootLease: PortableBackup43Ownership.MutationLease
            do {
                guard let iconInputTicket else { throw PersonalProjectMutationFence.AccessError.stale }
                projectLease = try library.mutationFence.begin(iconInputTicket)
                do { rootLease = try PortableBackup43Ownership.shared.beginMutation() }
                catch { library.mutationFence.end(projectLease); throw error }
            } catch { message = error.localizedDescription; iconPhoto = nil; return }
            Task {
                defer {
                    PortableBackup43Ownership.shared.endMutation(rootLease)
                    library.mutationFence.end(projectLease)
                    iconPhoto = nil
                }
                do {
                    if let data = try await selection.loadTransferable(type: Data.self) {
                        try Task.checkCancellation()
                        try setProjectIcon(data)
                    }
                } catch { message = error.localizedDescription }
            }
        }
        .sheet(isPresented: $pickingEntitlements) {
            DocumentPickerView(allowedContentTypes: [.propertyList, .xml, .data]) { url in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 64 * 1024,
                      let data = try? Data(contentsOf: url),
                      (try? PropertyListSerialization.propertyList(from: data, format: nil)) is [String: Any] else {
                    message = personalText("Invalid or too large entitlements file (max 64 KB plist).", "ملف Entitlements غير صالح أو كبير (الحد 64KB)."); return
                }
                do {
                    try withProjectInput(entitlementsInputTicket) {
                        draft.customEntitlements = data
                        draft.customEntitlementsName = url.lastPathComponent
                    }
                } catch { message = error.localizedDescription }
            }
        }
    }

    private var editorResultPresentation: some View {
        editorImportPresentation
        .sheet(isPresented: $sharing, onDismiss: cleanOutput) {
            if let output { PersonalSignedShare(url: output) }
        }
        .sheet(isPresented: Binding(get: { bundleManager != nil }, set: { if !$0 { bundleManager = nil } })) {
            if let manager = bundleManager {
                NavigationStack {
                    BundleFileBrowserView(manager: manager, onChange: { [ticket = bundleProjectTicket] in
                        guard let ticket, let lease = try? library.mutationFence.begin(ticket) else { return }
                        defer { library.mutationFence.end(lease) }
                        draft.bundleOverlay = manager.overlay.isEmpty ? nil : manager.overlay
                    })
                }
            }
        }
        .sheet(item: $workspace) { location in
            PersonalProjectFolderBrowser(root: location.url, title: draft.name, sources: projectSources, originalFileName: app.originalFileName)
        }
        .sheet(isPresented: $showProjectLogs) {
            NavigationStack {
                ScrollView { MirsaTelemetryView(bundleID: app.bundleID).padding() }
                    .background(AuroraBackground().ignoresSafeArea(edges: .bottom)).navigationTitle(draft.name)
                    .toolbar { ToolbarItem(placement: .topBarLeading) {
                        Button(personalText("Close", "إغلاق")) { showProjectLogs = false }
                    } }
            }.presentationBackground { AuroraBackground().ignoresSafeArea(edges: .bottom) }
                .preferredColorScheme(MirsaPalette.scheme).environment(\.layoutDirection, .leftToRight)
        }
        .sheet(item: $linkedStepsPlan) { plan in
            LinkedDeviceStepsView(plan: plan)
                .preferredColorScheme(MirsaPalette.scheme).environment(\.layoutDirection, .leftToRight)
        }
        .alert(personalText("Executable advisory", "تنبيه الملفات التنفيذية"), isPresented: Binding(get: { preflightReview != nil }, set: { if !$0 { preflightReview = nil } }), presenting: preflightAttempt.reviewID) { attempt in
            Button(personalText("Sign anyway this time", "وقّع رغم التنبيه هالمرة")) {
                sign(preflightContinuation: attempt)
            }
            Button(personalText("Cancel", "إلغاء"), role: .cancel) { cancelPreflight() }
        } message: { _ in Text(preflightReview ?? "") }
        .alert(personalText("Result", "النتيجة"), isPresented: Binding(get: { resultAlert != nil }, set: { if !$0 { resultAlert = nil; eagerRetryOffered = false } })) {
            Button(personalText("OK", "تمام")) { resultAlert = nil; eagerRetryOffered = false }
            // #44: LoadControl eager failure with direct injection off —
            // enable it and sign again right away.
            if eagerRetryOffered {
                Button(personalText("Enable it and retry", "شغّلو وجرّب")) { enableDirectInjectionAndRetry() }
            }
        } message: { Text(resultAlert ?? "") }
        .alert(InjectionCollisionPlan.promptTitle(), isPresented: Binding(get: { collisionPromptNames != nil }, set: { if !$0 { collisionPromptNames = nil } })) {
            Button(InjectionCollisionPlan.replaceButtonTitle()) {
                collisionPromptNames = nil
                sign(skipPreflight: true, confirmedCollisionReplace: true)
            }
            Button(InjectionCollisionPlan.cancelButtonTitle(), role: .cancel) {
                collisionPromptNames = nil
            }
        } message: {
            Text(InjectionCollisionPlan.promptMessage(names: collisionPromptNames ?? []))
        }
    }

    var body: some View {
        editorResultPresentation
        .task { await load(); await inspect(); consumeSigningResult() }
        .onReceive(NotificationCenter.default.publisher(for: .mirsaProjectAttached)) { note in
            guard note.object as? UUID == app.id else { return }
            do {
                let attached = try ProjectAttachmentStore.draft(app)
                restoredDraftBaseline = attached
                draftTicket = try? library.mutationTicket(for: app.id)
                storedDraft = attached
            }
            catch { message = OpenInAttachmentText.failed }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mirsaPortableRestored43)) { _ in
            reloadRestoredDraft()
        }
        .onChange(of: projectPolicy) { _ in reloadRestoredDraft() }
        .onChange(of: signing.state?.running) { _ in consumeSigningResult() }
        .onChange(of: draft) { _ in
            cancelReplacementDiscovery()
            if draft == restoredDraftBaseline {
                restoredDraftBaseline = nil
                return
            }
            restoredDraftBaseline = nil
            if loaded, let destination = draftDestination {
                // Revision metadata and delayed persistence share one generation.
                guard let draftTicket,
                      let projectLease = try? library.mutationFence.begin(draftTicket) else { return }
                defer { library.mutationFence.end(projectLease) }
                let ownership = PortableBackup43Ownership.shared
                guard let rootLease = try? ownership.beginMutation() else { return }
                defer { ownership.endMutation(rootLease) }
                guard draftWriter.schedule(draft, to: destination, project: app.id) else { return }
                let key = "mirsa.project.revision." + app.id.uuidString
                let revision = try? PersonalInjectionProof.revision(draft)
                if UserDefaults.standard.string(forKey: key) != revision {
                    UserDefaults.standard.set(revision, forKey: key)
                    // A project-level link must never represent a newer, unsigned draft.
                    UserDefaults.standard.removeObject(forKey: "mirsa.project.signed." + app.id.uuidString)
                }
            }
        }
        .onChange(of: scenePhase) { phase in if phase != .active { draftWriter.flush() } }
        .onChange(of: app.id) { _ in cancelReplacementDiscovery(); invalidateChangedTargets() }
        .onChange(of: library.url(app)) { _ in cancelReplacementDiscovery(); invalidateChangedTargets() }
        .onChange(of: visibleComponents().map { $0.id + "|" + $0.url.path }) { _ in cancelReplacementDiscovery(); invalidateChangedTargets() }
        .onDisappear { cancelTargetDiscovery(); cancelPreflight(); cancelReplacementDiscovery(); draftWriter.flush(); if !sharing { cleanOutput() } }
    }

    // MARK: Classic (default, original design)

    private var classicPage: some View {
        // The action bar owns layout space rather than covering scroll content.
        // Keep the scroll view's actual bounds above the button, including when
        // the keyboard changes the available height.
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    pageHeader
                    if !projectEditable { projectReadOnlyNotice }
                    appCard.disabled(!projectEditable)
                    outputCard.disabled(!projectEditable)
                    tweaksCard.disabled(!projectEditable)
                    settingsCard.disabled(!projectEditable)
                    depsCard.disabled(!projectEditable)
                    certificateCard.disabled(!projectEditable)
                    MirsaVersionArchiveSection(bundleID: app.bundleID)
                    if let message { Text(message).font(.footnote).foregroundStyle(MirsaPalette.textSecondary).textSelection(.enabled).accessibilityIdentifier("project-sign-result-notice") }
                }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 96)
                    .contentShape(Rectangle())
            }.scrollIndicators(.hidden)
                .clipped()
                .accessibilityIdentifier("mirsa.project.editor-scroll")
                .scrollDismissesKeyboard(.interactively)
                .onScrollPhaseChange { _, phase in scrolling = phase != .idle }
            if !keyboard.isVisible { signButton }
        }
        .background { LCPalette.bg.ignoresSafeArea() }
        .fullScreenCover(isPresented: $showInstallLog) {
            ProjectInstallLogView(signing: signing, projectID: app.id, appName: draft.name) { showInstallLog = false }
        }
    }

    private var rtlHeader: Bool {
        let language = AppLanguageStore.snapshot
        return language == .arabic || language == .sorani
    }
    private var pageHeader: some View {
        let back = Button { dismiss() } label: {
            Image(systemName: rtlHeader ? "chevron.right" : "chevron.left").font(.subheadline.weight(.semibold))
                .frame(width: 40, height: 40).background(LCPalette.pill, in: Circle())
        }.buttonStyle(.plain)
        let more = Menu {
            Button { openBundleFiles() } label: {
                Label(bundleLoading ? personalText("Reading app…", "عم أقرأ التطبيق…") : personalText("Bundle files", "ملفات التطبيق"), systemImage: "doc.on.doc")
            }.disabled(bundleLoading || !projectEditable)
            Button { showProjectLogs = true } label: {
                Label(personalText("Launches & crash logs", "التشغيل وسجلات الأعطال"), systemImage: "waveform.path.ecg")
            }
            Button { openWorkspace() } label: {
                Label(personalText("Browse workspace folder", "تصفّح مجلد المشروع"), systemImage: "folder")
            }
        } label: {
            Image(systemName: "ellipsis").font(.subheadline.weight(.semibold)).foregroundStyle(LCPalette.green)
                .frame(width: 44, height: 34).background(LCPalette.updateBG, in: Capsule())
        }.accessibilityIdentifier("mirsa.project.more")
        return HStack {
            if rtlHeader { more; Spacer() } else { back; Spacer() }
            Text(personalText("Project details", "تفاصيل المشروع")).font(.headline)
            if rtlHeader { Spacer(); back } else { Spacer(); more }
        }
    }

    private var projectReadOnlyNotice: some View {
        Label(PersonalProjectPolicyText.readOnly,
              systemImage: projectPolicy?.isArchived == true ? "archivebox" : "lock")
            .font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(14).lcCard()
            .accessibilityIdentifier("mirsa.project.read-only")
    }

    private var signButton: some View {
        Button {
            if signing.state?.projectID == app.id, signing.running { showInstallLog = true } else { sign() }
        } label: {
            HStack(spacing: 8) {
                if let state = signing.state, state.projectID == app.id, state.running {
                    ProgressView().tint(.white)
                    Text("\(Int(state.overallFraction * 100))% · " + personalText("Open log", "افتح السجل")).fontWeight(.semibold).monospacedDigit()
                } else {
                    if configBusy { ProgressView().tint(.white) } else { Image(systemName: "hammer.fill") }
                    Text(configOnly ? personalText("Export configuration only", "تصدير الإعدادات فقط") : personalText("Sign & Install", "توقيع وتثبيت")).fontWeight(.semibold)
                }
            }.foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 50)
                .background(LCPalette.signGreen, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("mirsa.project.sign")
        .disabled(configBusy || (!projectEditable && !(signing.running && signing.state?.projectID == app.id)))
        .padding(.horizontal, 20).padding(.bottom, 8)
    }

    private var appCard: some View {
        HStack(alignment: .top, spacing: 14) {
            iconEditor(size: 72, radius: 16)
            appFields
        }.lcCard()
    }
    /// Project icon with the change menu (Photos / Files / use original).
    private func iconEditor(size: CGFloat, radius: CGFloat, border: Color? = nil, borderWidth: CGFloat = 1) -> some View {
        Group {
            if let preview = draft.iconPNG.flatMap({ MirsaThumbnailCache.image($0, key: "project-draft-icon", maxPixel: size * 3) }) ?? icon { Image(uiImage: preview).resizable().scaledToFill() }
            else { Image(systemName: "app.dashed").font(.title).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.white.opacity(0.08)) }
        }.frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                if let border {
                    RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(border, lineWidth: borderWidth)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Menu {
                    Button { openProjectInput(.iconPhoto) } label: {
                        Label(personalText("Photos", "الصور"), systemImage: "photo")
                    }
                    Button { openProjectInput(.iconFile) } label: { Label(personalText("Files", "الملفات"), systemImage: "folder") }
                    if draft.iconPNG != nil {
                        Button(personalText("Use original icon", "رجّع الأيقونة الأصلية")) { draft.iconPNG = nil }
                    }
                } label: {
                    Image(systemName: "pencil").font(.caption.bold()).padding(7)
                        .background(.regularMaterial, in: Circle())
                }.accessibilityLabel(personalText("Change app icon", "تغيير أيقونة التطبيق"))
                    .disabled(busy)
            }
    }
    /// Name, bundle ID, version, workspace note and the extension info.
    private var appFields: AnyView {
        AnyView(
        VStack(alignment: .leading, spacing: 8) {
            field(personalText("Name", "الاسم"), draftBinding(\.name))
            field(personalText("Bundle ID", "معرّف التطبيق"), draftBinding(\.bundleID), mono: true)
            field(personalText("Version", "الإصدار"), draftBinding(\.version))
            field(personalText("Workspace note", "ملاحظة المشروع"), Binding(get: { draft.workspaceNote ?? "" }, set: { draft.workspaceNote = String($0.prefix(300)) }))
            HStack(spacing: 8) {
                chip("puzzlepiece.extension", extensionCountText)
                chip("arrow.triangle.branch", personalText("Main executable", "الملف الرئيسي"))
            }
            Text(tr("App extensions are parts already inside the app (widgets, share sheet…). They are not tweaks injected by Mirsa.", "إضافات التطبيق هي أجزاء موجودة أصلاً داخل التطبيق (ودجات، المشاركة…). مو إضافات حقنها Mirsa.", ckb: "پێوەکراوەکانی ئەپ ئەو بەشانەن کە پێشتر لەناو ئەپەکەدان (ویجێت، هاوبەشکردن…). ئەوە ئەو زیادکراوانە نین کە Mirsa تێیکردوون.", kmr: "Pêvekên sepanê beşên ku jixwe di nav sepanê de ne (widget, parvekirin…). Ew ne tweakên ku Mirsa danîne ne."))
                .font(.caption2).foregroundStyle(MirsaPalette.textSecondary)
        }
            )
    }
    private var extensionCountText: String {
        extensionCount.map { "\($0) " + tr("app extensions", "إضافات تطبيق", ckb: "پێوەکراوەکانی ئەپ", kmr: "pêvekên sepanê") } ?? "…"
    }

    private func setProjectIcon(_ data: Data) throws {
        guard data.count <= 16 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.doubleValue > 0, height.doubleValue > 0,
              width.doubleValue * height.doubleValue <= 16_777_216,
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1024
              ] as CFDictionary),
              let png = UIImage(cgImage: thumbnail).pngData() else {
            throw SideloadError.message("Choose a valid image up to 4096 × 4096 pixels and 16 MB.")
        }
        draft.iconPNG = png
    }
    private func chip(_ icon: String, _ text: String) -> some View {
        Label(text, systemImage: icon).font(.caption2.weight(.medium)).padding(.horizontal, 8).padding(.vertical, 4)
            .background(LCPalette.versionBG, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
    private func field(_ title: String, _ binding: Binding<String>, mono: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(MirsaPalette.textSecondary)
            TextField(title, text: binding).font(mono ? .footnote.monospaced() : .subheadline)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .padding(10).background(LCPalette.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
    private var outputCard: some View {
        outputContent.lcCard()
    }
    /// Output file name + IPA/TIPA.
    private var outputContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(personalText("Output file name", "اسم ملف الإخراج"), systemImage: "doc.fill").font(.subheadline.weight(.semibold))
            HStack {
                TextField("Mirsa-Signed", text: draftBinding(\.outputFilename)).autocorrectionDisabled().textInputAutocapitalization(.never)
            }.padding(12).background(LCPalette.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Picker("", selection: Binding(get: { draft.exportExtension ?? "ipa" }, set: { draft.exportExtension = $0 })) {
                Text("IPA").tag("ipa"); Text("TIPA").tag("tipa")
            }.pickerStyle(.segmented)
        }
    }
    @AppStorage("mirsa.addons.explainerDismissed") private var addonsExplainerDismissed = false
    @State private var confirmRemoveAll = false
    private var tweaksCard: some View {
        let comps = visibleComponents()
        return VStack(alignment: .leading, spacing: 12) {
            AddonsSectionHeader(
                title: personalText("Injected tweaks", "الإضافات المحقونة"),
                canDeleteAll: !comps.isEmpty,
                importLabel: personalText("Import file", "استيراد ملف"),
                deleteAllLabel: personalText("Remove all", "حذف الكل"),
                onImport: { openProjectInput(.tweak) },
                onDeleteAll: { confirmRemoveAll = true },
                addControl: { addTweakMenu { Label(personalText("Add", "إضافة"), systemImage: "plus") } },
                exportControl: comps.isEmpty ? nil : AnyView(ShareLink(items: comps.map(\.url)) { Image(systemName: "square.and.arrow.up") }),
                exportLabel: personalText("Export", "تصدير"))
            if !addonsExplainerDismissed {
                AddonExplainer(text: personalText("Tap the line under a name to change method, target, order or replace an original plugin.", "اضغط على السطر تحت الاسم لتغيير الطريقة أو الهدف أو الترتيب أو استبدال إضافة أصلية.")) { addonsExplainerDismissed = true }
            }
            tweakNotices
            ForEach(Array(comps.enumerated()), id: \.element.id) { index, comp in
                AddonRow(title: comp.title, subtitle: addonSubtitle(comp), removeLabel: personalText("Remove", "حذف"), onRemove: { removeComponent(comp) }) {
                    addonPopover(comp, index: index, count: comps.count)
                }
            }
        }.lcCard()
        .confirmationDialog(personalText("Remove all injected tweaks?", "حذف كل الإضافات المحقونة؟"), isPresented: $confirmRemoveAll, titleVisibility: .visible) {
            Button(personalText("Remove all", "حذف الكل"), role: .destructive) { visibleComponents().forEach { removeComponent($0) } }
        }
    }
    /// One-line subtitle: staged replacement, otherwise the current injection method.
    private func addonSubtitle(_ comp: TweakComponent) -> String {
        if let staged = draft.originalPluginReplacements?[comp.id] {
            return personalText("Replace on signing", "استبدال عند التوقيع") + " · " + staged.bundledPath
        }
        let current = InjectionMethodStore.method(for: comp.id, methods: draft.injectionMethods, legacyDirect: draft.directInjection)
        if let current {
            switch current {
            case .direct: return personalText("Direct", "مباشر")
            case .load_control: return "LoadControl"
            case .shared_library: return personalText("Shared library", "مكتبة مشتركة")
            case .separate_extension: return personalText("Separate extension", "امتداد منفصل")
            }
        }
        return tr("Invalid saved method. Pick again.", "طريقة محفوظة غير صالحة. اختار من جديد.", ckb: "ڕێگای پاشەکەوتکراو نادروستە. دووبارە هەڵبژێرە.", kmr: "Rêbaza tomarkirî nederbasdar e. Dîsa hilbijêre.")
    }
    private func methodIcon(_ m: InjectionMethod) -> String {
        switch m {
        case .direct: return "link"
        case .load_control: return "square.stack.3d.up"
        case .shared_library: return "books.vertical"
        case .separate_extension: return "puzzlepiece.extension"
        }
    }
    /// Popover content: methods with checkmark, then target/replace/order/share. Behavior unchanged from the old card.
    @ViewBuilder private func addonPopover(_ comp: TweakComponent, index: Int, count: Int) -> some View {
        let current = InjectionMethodStore.method(for: comp.id, methods: draft.injectionMethods, legacyDirect: draft.directInjection)
        let configured = InjectionMethodStore.isConfigured(comp.id, methods: draft.injectionMethods)
        if let staged = draft.originalPluginReplacements?[comp.id] {
            Text(staged.owner + " · " + staged.loadPath).font(.caption2).foregroundStyle(AddonTheme.muted)
            AddonPopoverAction(title: personalText("Undo staged replacement", "تراجع عن الاستبدال المخطّط"), icon: "arrow.uturn.backward") {
                draft.originalPluginReplacements?.removeValue(forKey: comp.id)
            }
        } else {
            AddonPopoverAction(title: personalText("Follow global setting", "حسب الإعداد العام"), icon: !configured && draft.tweakTargets?[comp.id] == nil ? "checkmark" : "gearshape") {
                resetInjectionOverride(comp.id)
            }
            AddonMethodList(options: InjectionMethod.allCases.map {
                let state = injectionCaps.methodState($0, component: comp.id, loading: targetsLoading)
                return AddonMethodOption(id: $0.rawValue, title: $0.title, icon: methodIcon($0), selected: configured && $0 == current, enabled: state.enabled, disabledReason: state.disabledReason)
            }) { option in
                var d = draft.injectionMethods ?? [:]; d[comp.id] = option.id; draft.injectionMethods = d
            }
            if let targetsError, injectionCaps.component(comp.id) == nil {
                Text(targetsError).font(.caption2).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let current {
                switch current {
                case .direct: targetMenu(comp)
                case .load_control: targetMenu(comp, method: .load_control)
                case .separate_extension: extensionPicker(comp)
                case .shared_library: sharedPicker(comp)
                }
            }
            AddonPopoverAction(title: targetsLoading ? tr("Reading app…", "عم أقرأ التطبيق…", ckb: "ئەپەکە دەخوێنرێتەوە…", kmr: "Sepan tê xwendin…") : tr("Reload targets", "إعادة تحميل الأهداف", ckb: "دووبارە بارکردنی ئامانجەکان", kmr: "Armancan ji nû ve bar bike"), icon: "arrow.clockwise", enabled: !targetsLoading) { loadTargets() }
                .onAppear {
                    if injectionCaps.component(comp.id) == nil && !targetsLoading { maybeLoadTargets() }
                }
            replacementControls(comp)
        }
        AddonPopoverDivider()
        AddonPopoverAction(title: personalText("Move up", "تحريك للأعلى"), icon: "arrow.up", enabled: index > 0) { moveComponent(comp.id, -1) }
        AddonPopoverAction(title: personalText("Move down", "تحريك للأسفل"), icon: "arrow.down", enabled: index < count - 1) { moveComponent(comp.id, 1) }
        ShareLink(item: comp.url) {
            Label(personalText("Share", "مشاركة"), systemImage: "square.and.arrow.up").font(.subheadline).foregroundStyle(AddonTheme.ink)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
    }
    /// "Add" menu: import a file or pick one already in the tweak library.
    private func addTweakMenu<MenuLabel: View>(@ViewBuilder label: () -> MenuLabel) -> some View {
        Menu {
            Button { openProjectInput(.tweak) } label: { Label(personalText("Import file", "استيراد ملف"), systemImage: "folder") }
            let rest = tweaks.items.filter { !draft.tweakIDs.contains($0.id) }
            ForEach(rest) { item in
                Button(item.name) { draft.tweakIDs.append(item.id); maybeLoadTargets() }
            }
        } label: { label() }
    }
    /// Pending added/removed warning, already-present libraries and the empty hint.
    @ViewBuilder private var tweakNotices: some View {
        let ids = draft.tweakIDs.filter { tweak($0) != nil }
        let pending = pendingTweakChanges
        if pending.added + pending.removed > 0 {
            Label(MirsaTr.f("pending", pending.added, pending.removed), systemImage: "exclamationmark.circle.fill")
                .font(.caption).foregroundStyle(.yellow)
        }
        if !existingLibraries.isEmpty {
            ExistingLibrariesCard(libraries: existingLibraries, sourceIPA: library.url(app), edits: Binding(get: { draft.existingLibraryEdits ?? [] }, set: { draft.existingLibraryEdits = $0.isEmpty ? nil : $0 }))
                .padding(10).background(LCPalette.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        if ids.isEmpty && existingLibraries.isEmpty {
            Text(tr("No additions. Import ZIP, .dylib, .deb or a .framework folder.", "ما في إضافات. ضيف ZIP أو dylib أو deb أو مجلد framework.", ckb: "زیادکراو نییە. ZIP، dylib، deb یان بوخچەی framework هاوردە بکە.", kmr: "Pêvek tune ne. ZIP, dylib, deb an peldanka framework bîne."))
                .font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
        }
    }
    /// Selected packages not yet signed (added) and signed ones since removed.
    private var pendingTweakChanges: (added: Int, removed: Int) {
        let ids = draft.tweakIDs.filter { tweak($0) != nil }
        let applied = Set(draft.appliedTweakIDs ?? [])
        return (ids.filter { !applied.contains($0) }.count, applied.filter { !ids.contains($0) }.count)
    }
    struct TweakComponent { let id: String; let tweakID: UUID; let title: String; let subtitle: String; let url: URL }
    /// Every selected package expands to one component per dylib/framework root (stable id uuid:path).
    /// Order = persisted componentOrder (still valid) then new components in package order. Excluded ones are hidden.
    private func components(requireAvailable: Bool = false) throws -> [TweakComponent] {
        if requireAvailable { _ = try tweaks.urls(for: Set(draft.tweakIDs)) }
        let excluded = Set(draft.excludedRoots ?? [])
        var all: [TweakComponent] = []
        for id in draft.tweakIDs {
            guard let item = tweak(id) else {
                if requireAvailable { throw SideloadError.message(personalText("A selected addition is unavailable. Import it again.", "إضافة مختارة مو موجودة. استوردها من جديد.")) }
                continue
            }
            if requireAvailable && item.roots.isEmpty {
                throw SideloadError.message(personalText("The selected addition has no usable files.", "الإضافة المختارة ما فيها ملفات قابلة للاستخدام."))
            }
            for root in item.roots {
                let cid = IPATweakLibrary.componentID(item, root)
                if excluded.contains(cid) { continue }
                let url = IPATweakLibrary.root.appendingPathComponent(item.id.uuidString).appendingPathComponent(root)
                if requireAvailable && !FileManager.default.fileExists(atPath: url.path) {
                    throw SideloadError.message(personalText("A selected file is missing. Import the addition again.", "ملف مختار مو موجود. استورد الإضافة من جديد."))
                }
                all.append(TweakComponent(id: cid, tweakID: id, title: (root as NSString).lastPathComponent, subtitle: item.name, url: url))
            }
        }
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let saved = (draft.componentOrder ?? []).compactMap { byID[$0] }
        let savedSet = Set(saved.map(\.id))
        var seen = Set<String>()
        return (saved + all.filter { !savedSet.contains($0.id) }).filter { seen.insert($0.id).inserted }
    }
    private func visibleComponents() -> [TweakComponent] { (try? components()) ?? [] }
    private func moveComponent(_ id: String, _ delta: Int) {
        var order = visibleComponents().map(\.id)
        guard let i = order.firstIndex(of: id), order.indices.contains(i + delta) else { return }
        order.swapAt(i, i + delta)
        draft.componentOrder = order
    }
    private func removeComponent(_ comp: TweakComponent) {
        var list = draft.excludedRoots ?? []
        list.append(comp.id)
        draft.excludedRoots = list
        draft.componentOrder = (draft.componentOrder ?? []).filter { $0 != comp.id }
        if !visibleComponents().contains(where: { $0.tweakID == comp.tweakID }) {
            draft.tweakIDs.removeAll { $0 == comp.tweakID }
            draft.excludedRoots = (draft.excludedRoots ?? []).filter { !$0.hasPrefix(comp.tweakID.uuidString + ":") }
        }
    }
    @State private var bundleManager: BundleFileManager?
    @State private var bundleProjectTicket: PersonalProjectMutationFence.Ticket?
    @State private var bundleLoading = false
    private var bundleDirs: (original: URL, staging: URL) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MirsaBundleFiles/\(app.id.uuidString)", isDirectory: true)
        return (base.appendingPathComponent("original", isDirectory: true), base.appendingPathComponent("staging", isDirectory: true))
    }
    /// Extracts the project's IPA once (original stays untouched) and opens the staged file manager.
    private func openBundleFiles() {
        guard !bundleLoading else { return }
        let projectLease: PersonalProjectMutationFence.Lease
        let rootLease: PortableBackup43Ownership.MutationLease
        let ticket: PersonalProjectMutationFence.Ticket
        do {
            projectLease = try library.beginMutation(for: app.id)
            do {
                ticket = try library.mutationTicket(for: app.id)
                rootLease = try PortableBackup43Ownership.shared.beginMutation()
            } catch { library.mutationFence.end(projectLease); throw error }
        } catch { message = error.localizedDescription; return }
        let fence = library.mutationFence
        let guardMutation: BundleMutationGuard = {
            let lease = try fence.begin(ticket)
            do { try LocalFileServer43NativeFence.shared.beginMutation() }
            catch { fence.end(lease); throw error }
            return {
                LocalFileServer43NativeFence.shared.endMutation()
                fence.end(lease)
            }
        }
        bundleLoading = true
        let input = library.url(app); let dirs = bundleDirs; let overlay = draft.bundleOverlay ?? BundleOverlay()
        Task {
            defer {
                fence.end(projectLease)
                PortableBackup43Ownership.shared.endMutation(rootLease)
            }
            let result: BundleFileManager? = await Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                do {
                    if !fm.fileExists(atPath: dirs.original.path) {
                        let tmp = dirs.original.deletingLastPathComponent().appendingPathComponent("extract-\(UUID().uuidString)", isDirectory: true)
                        try fm.createDirectory(at: tmp.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try IPAEditorService.run("extract", input: input, output: tmp)
                        try fm.moveItem(at: try IPAEditorService.app(in: tmp), to: dirs.original)
                        try? fm.removeItem(at: tmp)
                    }
                    try fm.createDirectory(at: dirs.staging, withIntermediateDirectories: true)
                    return try BundleFileManager(root: dirs.original, stagingDirectory: dirs.staging, overlay: overlay,
                        mutationGuard: guardMutation)
                } catch { return nil }
            }.value
            bundleLoading = false
            if let result { bundleProjectTicket = ticket; bundleManager = result } else { message = personalText("Could not read the app files.", "ما قدرت أقرأ ملفات التطبيق.") }
        }
    }
    private func reloadButton() -> some View {
        Button { cancelTargetDiscovery(); loadTargets() } label: {
            Label(targetsLoading ? tr("Reading app…", "عم أقرأ التطبيق…", ckb: "ئەپەکە دەخوێنرێتەوە…", kmr: "Sepan tê xwendin…") : tr("Reload targets", "إعادة تحميل الأهداف", ckb: "دووبارە بارکردنی ئامانجەکان", kmr: "Armancan ji nû ve bar bike"), systemImage: "arrow.clockwise")
        }
    }
    @State private var replacementDiscovery = OriginalReplacementDiscovery()
    @State private var replacementTask: Task<Void, Never>?
    @State private var replacementLoading = false
    private func replacementContext(_ componentID: String) -> OriginalReplacementDiscovery.Context? {
        guard loaded, let component = visibleComponents().first(where: { $0.id == componentID }),
              let revision = try? PersonalInjectionProof.revision(draft) else { return nil }
        return .init(projectID: app.id, revision: revision, projectURL: library.url(app),
                     componentID: componentID, sourceURL: component.url)
    }
    private func cancelReplacementDiscovery() {
        replacementTask?.cancel()
        replacementTask = nil
        replacementDiscovery.invalidate()
        replacementLoading = false
    }
    @ViewBuilder private func replacementControls(_ comp: TweakComponent) -> some View {
        if comp.url.pathExtension == "dylib" && draft.originalPluginReplacements?[comp.id] == nil {
            Menu {
                Button(personalText("Find compatible originals", "بحث عن إضافات أصلية متوافقة")) {
                    loadReplacementChoices(comp)
                }.disabled(replacementLoading)
                if let snapshot = replacementDiscovery.completed,
                   snapshot.ticket.context == replacementContext(comp.id) {
                    ForEach(snapshot.records) { record in
                        Button(record.bundledPath + " · " + record.owner + " · " + record.loadPath) {
                            selectReplacement(record, snapshot: snapshot)
                        }.disabled(replacementLoading)
                    }
                }
            } label: {
                Label(personalText("Replace original plugin…", "استبدال إضافة أصلية…"), systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption).frame(minHeight: 44)
            }
        }
    }
    private func loadReplacementChoices(_ comp: TweakComponent) {
        guard let context = replacementContext(comp.id) else { return }
        cancelReplacementDiscovery()
        let ticket = replacementDiscovery.begin(context)
        replacementLoading = true
        let projectLease: PersonalProjectMutationFence.Lease
        do { projectLease = try library.beginMutation(for: app.id) }
        catch { cancelReplacementDiscovery(); message = error.localizedDescription; return }
        let fence = library.mutationFence
        replacementTask = Task {
            defer { fence.end(projectLease) }
            let ownership = PortableBackup43Ownership.shared
            let rootLease: PortableBackup43Ownership.MutationLease
            do { rootLease = try ownership.beginMutation() }
            catch { cancelReplacementDiscovery(); message = error.localizedDescription; return }
            defer { ownership.endMutation(rootLease) }
            let worker = Task.detached(priority: .userInitiated) {
                try OriginalReplacementDiscovery.discover(ticket, hash: RuntimeOriginalIPA.hash) {
                    let stage = FileManager.default.temporaryDirectory.appendingPathComponent("replacement-\(UUID().uuidString)", isDirectory: true)
                    defer { try? FileManager.default.removeItem(at: stage) }
                    try IPAEditorService.run("extract", input: context.projectURL, output: stage)
                    try Task.checkCancellation()
                    let original = try IPAEditorService.app(in: stage)
                    let out = stage.appendingPathComponent("replacement-options.json")
                    try IPAEditorService.run("replacement_candidates", input: original, output: out, libraries: [context.sourceURL])
                    guard let size = try out.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 8 * 1024 * 1024 else {
                        throw SideloadError.message("Replacement inventory exceeds limits.")
                    }
                    return try JSONDecoder().decode([OriginalPluginReplacement].self, from: Data(contentsOf: out))
                }
            }
            do {
                let snapshot = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                guard !Task.isCancelled, replacementDiscovery.finish(snapshot, current: replacementContext(comp.id)) else { return }
                replacementLoading = false
                replacementTask = nil
                if snapshot.records.isEmpty {
                    message = personalText("No compatible original dylib found. Replacement requires thin arm64 code with the same install identity, dependencies and platform metadata. Framework packages are not supported.", "ما لقيت إضافة أصلية متوافقة. لازم dylib بمعمارية arm64 ونفس هوية التحميل والاعتماديات ومعلومات النظام. حزم framework غير مدعومة للاستبدال.")
                }
            } catch {
                guard !Task.isCancelled, replacementDiscovery.accepts(ticket, current: replacementContext(comp.id)) else { return }
                cancelReplacementDiscovery()
                message = error.localizedDescription
            }
        }
    }
    private func selectReplacement(_ record: OriginalPluginReplacement, snapshot: OriginalReplacementDiscovery.Snapshot) {
        let id = snapshot.ticket.context.componentID
        guard !replacementLoading, replacementDiscovery.selectable(record, snapshot: snapshot, current: replacementContext(id)) else { return }
        replacementLoading = true
        let projectLease: PersonalProjectMutationFence.Lease
        do { projectLease = try library.beginMutation(for: app.id) }
        catch { cancelReplacementDiscovery(); message = error.localizedDescription; return }
        let fence = library.mutationFence
        replacementTask = Task {
            defer { fence.end(projectLease) }
            let ownership = PortableBackup43Ownership.shared
            let rootLease: PortableBackup43Ownership.MutationLease
            do { rootLease = try ownership.beginMutation() }
            catch { cancelReplacementDiscovery(); message = error.localizedDescription; return }
            defer { ownership.endMutation(rootLease) }
            let worker = Task.detached(priority: .userInitiated) {
                try OriginalReplacementDiscovery.checkSelection(snapshot, hash: RuntimeOriginalIPA.hash)
            }
            do {
                try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                guard !Task.isCancelled, replacementDiscovery.selectable(record, snapshot: snapshot, current: replacementContext(id)) else { return }
                // Do not reset any other component's persisted replacement.
                var records = draft.originalPluginReplacements ?? [:]
                records[id] = record
                draft.originalPluginReplacements = records
                cancelReplacementDiscovery()
            } catch {
                guard !Task.isCancelled, replacementDiscovery.selectable(record, snapshot: snapshot, current: replacementContext(id)) else { return }
                cancelReplacementDiscovery()
                message = personalText("Project or library changed. Find compatible originals again.", "المشروع أو الإضافة تغيّر. ابحث عن الإضافات المتوافقة من جديد.")
            }
        }
    }

    @ViewBuilder private func methodControls(_ comp: TweakComponent) -> some View {
        let current = InjectionMethodStore.method(for: comp.id, methods: draft.injectionMethods, legacyDirect: draft.directInjection)
        let configured = InjectionMethodStore.isConfigured(comp.id, methods: draft.injectionMethods)
        Menu {
            // Reload is always available: it is the only way to clear stale capabilities.
            reloadButton()
            Button {
                resetInjectionOverride(comp.id)
            } label: {
                Label(personalText("Follow global setting", "حسب الإعداد العام"), systemImage: !configured && draft.tweakTargets?[comp.id] == nil ? "checkmark" : "circle")
            }
            ForEach(InjectionMethod.allCases, id: \.self) { m in
                Button {
                    var d = draft.injectionMethods ?? [:]; d[comp.id] = m.rawValue; draft.injectionMethods = d
                } label: { Label(m.title, systemImage: configured && m == current ? "checkmark" : "circle") }
                .disabled(!injectionCaps.isEnabled(m, component: comp.id))
            }
        } label: {
            Label((!configured && draft.tweakTargets?[comp.id] == nil ? personalText("Follow global setting", "حسب الإعداد العام") + " · " : "") + (current?.title ?? tr("Invalid saved method. Pick again.", "طريقة محفوظة غير صالحة. اختار من جديد.", ckb: "ڕێگای پاشەکەوتکراو نادروستە. دووبارە هەڵبژێرە.", kmr: "Rêbaza tomarkirî nederbasdar e. Dîsa hilbijêre.")), systemImage: "slider.horizontal.3")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("mirsa.injection.method." + comp.id)
        if let current {
            Text(configured ? current.explanation : (draft.tweakTargets?[comp.id] != nil
                ? personalText("Saved custom target; method follows the global setting. Reset to follow the global main-app default.", "هدف مخصص محفوظ؛ طريقة الحقن حسب الإعداد العام. اختار «حسب الإعداد العام» لترجع للملف الرئيسي.")
                : personalText("Uses the global setting on the main executable. Choosing a method here overrides it for this add-on only.", "بيستخدم الإعداد العام على الملف الرئيسي. اختيار طريقة هون بيخصص هالإضافة بس.")))
                .font(.caption2).foregroundStyle(MirsaPalette.textSecondary)
            // Show why each unavailable method is blocked instead of silently disabling it.
            if let reason = injectionCaps.disabledReason(current, component: comp.id, loading: targetsLoading) {
                Text(reason).font(.caption2).foregroundStyle(.orange)
            }
            switch current {
            case .direct: targetMenu(comp)
            case .load_control: targetMenu(comp, method: .load_control)
            case .separate_extension: extensionPicker(comp)
            case .shared_library: sharedPicker(comp)
            }
        } else if let raw = draft.injectionMethods?[comp.id] {
            Text(tr("Unknown saved method \"", "طريقة محفوظة غير معروفة \"", ckb: "ڕێگای پاشەکەوتکراوی نەناسراو \"", kmr: "Rêbaza tomarkirî ya nenas \"") + raw + "\"")
                .font(.caption2).foregroundStyle(.orange)
        }
    }
    @ViewBuilder private func extensionPicker(_ comp: TweakComponent) -> some View {
        let picked = Set(draft.injectionProcessTargets?[comp.id] ?? [])
        let cc = injectionCaps.component(comp.id)
        let extensionIDs = cc?.eligible(.separate_extension) ?? []
        let optionalMain = injectionCaps.mainTarget.map { main in (cc?.eligible(.direct).contains(main.id) == true) ? [main.id] : [] } ?? []
        let eligible = optionalMain + extensionIDs
        Menu {
            ForEach(eligible, id: \.self) { id in
                Button {
                    var all = draft.injectionProcessTargets ?? [:]
                    var cur = all[comp.id] ?? []
                    if let i = cur.firstIndex(of: id) { cur.remove(at: i) } else { cur.append(id) }
                    all[comp.id] = cur.isEmpty ? nil : cur
                    draft.injectionProcessTargets = all.isEmpty ? nil : all
                } label: { Label(injectionCaps.label(id), systemImage: picked.contains(id) ? "checkmark.square" : "square") }
            }
        } label: {
            Text(tr("Extensions: ", "الامتدادات: ", ckb: "پێوەکراوەکان: ", kmr: "Pêvek: ") + (picked.isEmpty ? tr("none selected", "ما اخترت", ckb: "هیچ نەهەڵبژێردراوە", kmr: "tu nehatine hilbijartin") : ProjectDisplayFormat.decimal(picked.count)) + " ▾").font(.caption2).foregroundStyle(MirsaPalette.textSecondary)
        }
    }
    @ViewBuilder private func sharedPicker(_ comp: TweakComponent) -> some View {
        let current = draft.injectionSharedTargets?[comp.id]
        let list = injectionCaps.component(comp.id)?.sharedCandidates ?? []
        let matches = list.filter { $0.selectionID == current || $0.id == current }
        let candidate = matches.count == 1 ? matches.first : nil
        Menu {
            ForEach(list, id: \.selectionID) { c in
                Button {
                    var all = draft.injectionSharedTargets ?? [:]; all[comp.id] = c.selectionID; draft.injectionSharedTargets = all
                } label: { Label(c.label + " (" + c.processes.map { injectionCaps.label($0) }.joined(separator: ", ") + ")", systemImage: c.selectionID == candidate?.selectionID ? "checkmark" : "circle") }
            }
        } label: {
            Text(tr("Shared library: ", "المكتبة المشتركة: ", ckb: "کتێبخانەی هاوبەش: ", kmr: "Pirtûkxaneya parvekirî: ") + (candidate?.label ?? tr("none selected", "ما اخترت", ckb: "هیچ نەهەڵبژێردراوە", kmr: "tu nehatine hilbijartin")) + " ▾").font(.caption2).foregroundStyle(MirsaPalette.textSecondary)
        }
        if let candidate {
            Text(tr("Processes: ", "العمليات: ", ckb: "پرۆسەکان: ", kmr: "Pêvajo: ") + candidate.processes.map { injectionCaps.label($0) }.joined(separator: ", "))
                .font(.caption2).foregroundStyle(MirsaPalette.textSecondary)
        }
    }
    private func mainTarget() -> String? { targetList.first { $0.kind == "main" }?.id ?? injectionCaps.mainTarget?.id }
    @ViewBuilder private func targetMenu(_ comp: TweakComponent, method: InjectionMethod = .direct) -> some View {
        let current = draft.tweakTargets?[comp.id]
        let valid = Set(injectionCaps.component(comp.id)?.eligible(method) ?? [])
        let shown = targetList.first { $0.id == current }?.label ?? tr("Main app", "التطبيق الرئيسي", ckb: "ئەپی سەرەکی", kmr: "Sepana sereke")
        Menu {
            reloadButton()
            // Only targets the backend probed as valid for THIS component; stale or unknown ids never appear.
            ForEach(targetList.filter { valid.contains($0.id) }, id: \.id) { t in
                Button { setTarget(comp.id, t) } label: {
                    Label(t.label + " (" + t.kind + ")", systemImage: (current == t.id || (current == nil && t.kind == "main")) ? "checkmark" : "circle")
                }
            }
        } label: { Text(tr("Target: ", "الهدف: ", ckb: "ئامانج: ", kmr: "Armanc: ") + shown + " ▾").font(.caption2).foregroundStyle(MirsaPalette.textSecondary) }
    }
    private func setTarget(_ cid: String, _ t: (id: String, kind: String, label: String)) {
        if draft.injectionMethods?[cid] == nil {
            var methods = draft.injectionMethods ?? [:]
            methods[cid] = InjectionMethodStore.method(for: cid, methods: nil, legacyDirect: draft.directInjection)?.rawValue
            draft.injectionMethods = methods
        }
        var m = draft.tweakTargets ?? [:]
        if t.kind == "main" { m.removeValue(forKey: cid) } else { m[cid] = t.id }
        draft.tweakTargets = m
    }
    private func resetInjectionOverride(_ id: String) {
        var updatedDraft = draft
        InjectionMethodStore.inherit(id, methods: &updatedDraft.injectionMethods, targets: &updatedDraft.tweakTargets,
                                     processes: &updatedDraft.injectionProcessTargets, shared: &updatedDraft.injectionSharedTargets)
        draft = updatedDraft
    }
    private func loadTargets() {
        guard !targetsLoading else { return }
        if targetDiscovery.hasActiveLease {
            targetsLoading = true
            targetsError = personalText("Waiting for the previous target scan…", "عم انتظر فحص الأهداف السابق…")
            let context = targetDiscoveryContext
            targetContext = context
            targetDiscovery.whenLeaseAvailable {
                guard targetContext == context else { return }
                targetsLoading = false
                loadTargets()
            }
            return
        }
        targetsLoading = true
        targetsError = nil
        // Drop old capabilities first so stale ones can never be used while re-inspecting.
        injectionCaps = InjectionCapabilities()
        targetList = []
        let input = library.url(app)
        let comps = visibleComponents()
        let context = targetDiscoveryContext
        targetContext = context
        let projectTicket: PersonalProjectMutationFence.Ticket
        do { projectTicket = try library.mutationTicket(for: app.id) }
        catch { targetsLoading = false; targetsError = error.localizedDescription; return }
        let fence = library.mutationFence
        targetDiscovery.startCancellable(scan: { cancellation in
                let projectLease = try fence.begin(projectTicket)
                defer { fence.end(projectLease) }
                // The scan runs on a detached worker. PortableBackup43Ownership is
                // MainActor-isolated, so hop to the main actor for the lease only.
                let rootLease = try Self.withPortableOwnership { try $0.beginMutation() }
                defer { Self.withPortableOwnership { $0.endMutation(rootLease) } }
                let stage = FileManager.default.temporaryDirectory.appendingPathComponent("targets-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: stage) }
                try Task.checkCancellation()
                // Target inspection is disposable, not a signing snapshot. Avoid
                // pinning/copying/hashing the entire source into the persistent cache.
                try IPAEditorService.run("extract", input: input, output: stage, cancellation: cancellation)
                try Task.checkCancellation()
                let app = try IPAEditorService.app(in: stage)
                let list = try IPAEditorService.targets(app: app, scratch: stage, cancellation: cancellation)
                try Task.checkCancellation()
                guard let main = list.first(where: { $0.kind == "main" })?.id else {
                    throw SideloadError.message(personalText("The app has no main executable.", "التطبيق ما فيه ملف تنفيذي رئيسي."))
                }
                let entries = comps.map { InjectionPlanEntry(id: $0.id, library: $0.url.path, target: main, method: .direct) }
                let caps = try IPAEditorService.injectionCapabilities(app: app, scratch: stage, entries: entries, cancellation: cancellation)
                return (list, caps)
        }, complete: { result in
            guard let callbackLease = try? fence.begin(projectTicket) else {
                targetsLoading = false
                return
            }
            defer { fence.end(callbackLease) }
            guard targetContext == context, targetDiscoveryContext == context else {
                cancelTargetDiscovery()
                maybeLoadTargets()
                return
            }
            targetsLoading = false
            switch result {
            case .success(let loaded):
                targetsError = nil
                targetList = loaded.0; injectionCaps = loaded.1
            case .failure(InjectionTargetDiscovery.Failure.timeout):
                let msg = personalText("Target inspection timed out and was cancelled. Use Reload targets to try again.", "فحص الأهداف طول وأوقفناه. اضغط إعادة تحميل الأهداف لتجرّب مرة تانية.")
                targetsError = msg; message = msg
            case .failure(InjectionTargetDiscovery.Failure.draining):
                targetsError = personalText("The previous scan is still stopping. Retrying automatically…", "الفحص السابق لسه عم يوقف؛ جاري إعادة المحاولة تلقائياً…")
                targetDiscovery.whenLeaseAvailable { maybeLoadTargets() }
            case .failure(let error):
                let msg = tr5("Could not read the app targets: \(error.localizedDescription)", "ما قدرت أقرأ أهداف التطبيق: \(error.localizedDescription)", de: "App-Targets konnten nicht gelesen werden: \(error.localizedDescription)", ckb: "نەتوانرا ئامانجەکانی بەرنامەکە بخوێندرێنەوە: \(error.localizedDescription)", kmr: "Hedefên sepanê nehatin xwendin: \(error.localizedDescription)")
                targetsError = msg; message = msg
            }
        })
    }
    private var loaderOn: Bool { InjectionMethodStore.defaultMethod(direct: draft.directInjection) == .load_control }
    /// Backend-reported capabilities per component, from a clean extraction. Empty until loaded (fail closed).
    @State private var injectionCaps = InjectionCapabilities()
    @State private var targetList: [(id: String, kind: String, label: String)] = []
    @State private var targetsLoading = false
    @State private var targetsError: String?
    @State private var targetDiscovery = InjectionTargetDiscovery()
    @State private var targetContext: String?
    private var targetDiscoveryContext: String {
        func stamp(_ url: URL) -> String {
            let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return url.path + "|" + String(v?.fileSize ?? -1) + "|" + String(v?.contentModificationDate?.timeIntervalSince1970 ?? -1)
        }
        return app.id.uuidString + "|" + stamp(library.url(app)) + "|" +
            visibleComponents().map { $0.id + "|" + stamp($0.url) }.joined(separator: ";")
    }
    private func invalidateChangedTargets() {
        if targetContext != nil && targetContext != targetDiscoveryContext {
            cancelTargetDiscovery()
            maybeLoadTargets()
        }
    }
    /// Runs a MainActor ownership call from the detached target scan without
    /// changing lease lifetime. The scan itself stays off the main actor.
    nonisolated private static func withPortableOwnership<T>(_ body: @MainActor (PortableBackup43Ownership) throws -> T) rethrows -> T {
        if Thread.isMainThread {
            return try MainActor.assumeIsolated { try body(.shared) }
        }
        return try DispatchQueue.main.sync {
            try MainActor.assumeIsolated { try body(.shared) }
        }
    }

    private func cancelTargetDiscovery() {
        targetDiscovery.cancel()
        targetContext = nil
        targetsLoading = false
        targetList = []
        injectionCaps = InjectionCapabilities()
    }
    /// Effective project name/bundle ID for this attempt: the edited draft
    /// values when non-empty, otherwise the library app's own values.
    private var effectiveProjectName: String {
        let trimmed = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? app.name : trimmed
    }
    private var effectiveProjectBundleID: String {
        let trimmed = draft.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? app.bundleID : trimmed
    }
    /// Linked-device plan for the current draft (preview for the steps
    /// button). Nil when the option is off or the app is unsupported.
    private var linkedPlanPreview: LinkedDeviceNotifications.Plan? {
        LinkedDeviceNotifications.plan(for: app, effectiveBundleID: effectiveProjectBundleID,
                                       effectiveName: effectiveProjectName,
                                       enabled: draft.linkedDeviceNotifications ?? false)
    }
    private var backgroundNotificationsSettings: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(get: { draft.backgroundNotifications ?? false }, set: { draft.backgroundNotifications = $0 })) {
                HStack(alignment: .center, spacing: 10) {
                    settingSymbol("bell.badge.fill", color: LCPalette.green)
                    Text(personalText("Background notifications", "إشعارات بالخلفية")).font(.subheadline)
                }
            }.tint(LCPalette.green).accessibilityIdentifier("project-sign-background-notifications")
            Text(personalText("Uses battery and stops if you force-quit the app", "بتاكل بطارية، وبتوقف إذا سكّرت التطبيق من المهام"))
                .font(.caption).foregroundStyle(MirsaPalette.textSecondary).padding(.leading, 32)
                .accessibilityIdentifier("project-sign-background-hint")
            // Linked-device copy (patch #10): runs as "<bundleID>.mirsa" with
            // a "+" display name next to the official app, so the official
            // app keeps delivering notifications. WhatsApp, Telegram and
            // Discord only; other apps show the option disabled with a note.
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: Binding(get: { draft.linkedDeviceNotifications ?? false }, set: { draft.linkedDeviceNotifications = $0 })) {
                    HStack(alignment: .center, spacing: 10) {
                        settingSymbol("link.badge.plus", color: LCPalette.green)
                        Text(LinkedDeviceNotifications.title).font(.subheadline)
                    }
                }.tint(LCPalette.green).disabled(!LinkedDeviceNotifications.isSupported(app.bundleID))
                    .accessibilityIdentifier("project-sign-linked-device-notifications")
                Text(LinkedDeviceNotifications.isSupported(app.bundleID) ? LinkedDeviceNotifications.description : LinkedDeviceNotifications.unsupportedNote)
                    .font(.caption).foregroundStyle(MirsaPalette.textSecondary).padding(.leading, 32)
                    .accessibilityIdentifier("project-sign-linked-device-hint")
                if draft.linkedDeviceNotifications ?? false, let plan = linkedPlanPreview {
                    Button(LinkedDeviceNotifications.stepsButton) { linkedStepsPlan = plan }
                        .font(.subheadline).padding(.leading, 32)
                        .accessibilityIdentifier("project-sign-linked-device-steps")
                }
            }
            if draft.backgroundNotifications ?? false {
                VStack(alignment: .leading, spacing: 10) {
                    toggle(personalText("Silent audio", "صوت صامت"), personalText("Opt in to silent playback, without the microphone. Stops on interruption; may affect the app’s audio.", "موافقة على تشغيل صوت صامت بدون ميكروفون. بيوقف عند المقاطعة، وممكن يأثر على صوت التطبيق."), Binding(get: { draft.backgroundAudio ?? false }, set: { draft.backgroundAudio = $0 }))
                        .accessibilityIdentifier("project-sign-background-audio")
                    toggle(personalText("Significant location changes", "تغيّر الموقع الكبير"), personalText("Opt in to iOS location permission for occasional runtime opportunities. No coordinates saved or sent by Mirsa. Requires Always permission; not continuous.", "موافقة على طلب إذن الموقع من iOS لفرص تشغيل متقطّعة. مرسى ما بيحفظ ولا بيبعت الإحداثيات. بدّه إذن دائماً، ومو تشغيل متواصل."), Binding(get: { draft.backgroundLocation ?? false }, set: { draft.backgroundLocation = $0 }))
                        .accessibilityIdentifier("project-sign-background-location")
                    Text(personalText("Optional methods, both off by default. Without them only observed events can notify. The app asks before activation. Not all apps expose events, and delivery or background survival is not guaranteed. Re-sign with this off to remove it; location can also be disabled in iOS Settings.", "الطريقتين اختياريتين وطافيين بالبداية. بدونهما بس الأحداث المرصودة بتعمل إشعار. التطبيق بيطلب موافقتك قبل التشغيل. مو كل التطبيقات بتكشف أحداثها، ووصول الإشعارات أو البقاء بالخلفية مو مضمون. وقّع من جديد والميزة طافية لإزالتها، وفيك توقف الموقع من إعدادات iOS."))
                        .font(.caption2).foregroundStyle(MirsaPalette.textSecondary)
                }.padding(.leading, 32)
            }
        }
    }
    /// Single signing add-ons entry point. Feature modules provide their own settings.
    private var addonsSettings: some View {
        DisclosureGroup {
            Toggle(LiveEditText.text("live"), isOn: Binding(get: { draft.liveEdit ?? false }, set: { draft.liveEdit = $0 }))
                .tint(LCPalette.green)
                .accessibilityIdentifier("project-sign-live-edit")
            Text(LiveEditText.text("policy")).font(.caption).foregroundStyle(MirsaPalette.textSecondary)
            Toggle(SigningAddonsText.adBlock, isOn: Binding(get: { draft.adBlock ?? false }, set: { draft.adBlock = $0 }))
                .accessibilityIdentifier("project-sign-ad-block")
            Text(SigningAddonsText.adScope).font(.caption).foregroundStyle(MirsaPalette.textSecondary)
            Toggle(SigningAddonsText.inspector, isOn: Binding(get: { draft.inspector ?? false }, set: { draft.inspector = $0 }))
                .accessibilityIdentifier("project-sign-inspector")
            Toggle(SigningAddonsText.appLock, isOn: Binding(get: { draft.appLock ?? false }, set: { draft.appLock = $0 }))
                .accessibilityIdentifier("project-sign-app-lock")
            Toggle(SigningAddonsText.longShot, isOn: Binding(get: { draft.longShot ?? false }, set: { draft.longShot = $0 }))
                .accessibilityIdentifier("project-sign-long-shot")
            Toggle(SigningAddonsText.keyboardBar, isOn: Binding(get: { draft.keyboardBar ?? false }, set: { draft.keyboardBar = $0 }))
                .accessibilityIdentifier("project-sign-keyboard-bar")
            Toggle(SigningAddonsText.listMotion, isOn: Binding(get: { draft.listMotion ?? false }, set: { draft.listMotion = $0 }))
                .accessibilityIdentifier("project-sign-list-motion")
            Text(SigningAddonsText.resign).font(.caption).foregroundStyle(MirsaPalette.textSecondary)
        } label: {
            HStack(spacing: 10) {
                settingSymbol("sparkles.square.filled.on.square", color: MirsaPalette.accent)
                Text(LiveEditText.text("addons")).foregroundStyle(.blue)
            }
        }.disabled(busy)
    }

    private var settingsCard: some View {
        settingsContent.lcCard()
    }
    /// Every project setting toggle, game mode, minimum iOS and custom entitlements.
    private var settingsContent: AnyView {
        AnyView(
        VStack(alignment: .leading, spacing: 12) {
            Label(personalText("Project settings", "إعدادات المشروع"), systemImage: "gearshape.fill").font(.subheadline.weight(.semibold))
            toggle(personalText("Enable Files access", "تمكين الوصول إلى الملفات"), personalText("Shows app documents in Files.", "بيظهر ملفات التطبيق بتطبيق الملفات."), draftBinding(\.fileSharing), symbol: "folder", color: .blue)
            toggle(personalText("Remove URL schemes", "إزالة مخططات URL"), personalText("Deletes the app's custom URL schemes.", "بيحذف مخططات URL تبع التطبيق."), draftBinding(\.removeURLSchemes), symbol: "link", color: .red)
            toggle(PersonalProfileOmissionText.title(AppLanguageStore.snapshot), PersonalProfileOmissionText.subtitle(AppLanguageStore.snapshot), draftBinding(\.removeEmbeddedProfile), symbol: "doc.text", color: .purple)
            toggle(personalText("Remove extensions", "إزالة الإضافات المضمّنة"), personalText("Removes PlugIns before signing.", "بيحذف مجلد PlugIns قبل التوقيع."), Binding(get: { draft.removeExtensions ?? false }, set: { draft.removeExtensions = $0 }), symbol: "puzzlepiece", color: .orange)
            toggle(personalText("Remove App Clips", "إزالة App Clips"), personalText("Removes AppClips before signing.", "بيحذف مجلد AppClips قبل التوقيع."), Binding(get: { draft.removeAppClips ?? false }, set: { draft.removeAppClips = $0 }), symbol: "appclip", color: .blue)
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: Binding(get: { draft.translateArabic ?? ArabicTranslatePrefs.isOn(app.bundleID) }, set: { draft.translateArabic = $0 })) {
                    HStack(alignment: .center, spacing: 10) {
                        settingSymbol("globe", color: LCPalette.green)
                        Text(ArabicTranslateText.rowTitle).font(.subheadline)
                    }
                }.tint(LCPalette.green).disabled(!loaded || configBusy || signing.running).accessibilityIdentifier("project-sign-translate-ar")
                VStack(alignment: .leading, spacing: 2) {
                    Text(personalText("Some texts need internet to translate", "بعض النصوص بتحتاج إنترنت لتترجم")).font(.caption).foregroundStyle(MirsaPalette.textSecondary).accessibilityIdentifier("project-sign-translate-ar-hint")
                    Text(personalText("Text inside images is not translated", "النص يلي جوا الصور ما بيتعرب")).font(.caption).foregroundStyle(MirsaPalette.textSecondary).accessibilityIdentifier("project-sign-translate-ar-hint2")
                    Text(personalText("If on, UI text missing a translation is sent for translation. The original stays unchanged; re-sign with it off to disable.", "إذا شغّلته، نص الواجهة يلي ما إلو ترجمة بينبعت للترجمة. الأصل بيضل متل ما هو، ووقّع من جديد وهو طافي لتعطّله.")).font(.caption2).foregroundStyle(MirsaPalette.textSecondary).accessibilityIdentifier("project-sign-translate-ar-consent")
                }.padding(.leading, 32).frame(maxWidth: .infinity, alignment: .leading)
            }
            addonsSettings
            Button {
                do { soundProjectTicket = try library.mutationTicket(for: app.id); showSounds = true }
                catch { message = error.localizedDescription }
            } label: {
                HStack(spacing: 10) {
                    settingSymbol("waveform", color: MirsaPalette.accent)
                    Text(SigningSoundText.text(.title)).font(.subheadline)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                }.foregroundStyle(.blue).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(busy)
                .accessibilityIdentifier("project-sign-sounds")
            backgroundNotificationsSettings
            toggle(personalText("Strict profile match", "مطابقة صارمة للبروفايل"), personalText("Off: the app keeps its own ID and is signed with your selected profile (compatibility, install not guaranteed). On: reject apps the profile does not cover.", "طافي: التطبيق بيحافظ على معرّفه وبينوقّع ببروفايلك المختار (توافق، التثبيت مو مضمون). شغّال: بيرفض التطبيقات يلي البروفايل ما بيغطيها."), Binding(get: { draft.strictProfile ?? false }, set: { draft.strictProfile = $0 }), symbol: "checkmark.shield", color: .blue)
            toggle(personalText("Remove Watch app", "إزالة تطبيق الساعة"), personalText("Deletes the Watch folder before signing.", "بيحذف مجلد الساعة قبل التوقيع."), draftBinding(\.removeWatchApp), symbol: "applewatch", color: .purple)
            toggle(personalText("Fix white/blank icon", "إصلاح الأيقونة البيضاء"), personalText("Flattens transparent icon PNGs onto black.", "بيحوّل أيقونات PNG الشفافة لخلفية سودا."), Binding(get: { draft.fixWhiteIcon ?? false }, set: { draft.fixWhiteIcon = $0 }), symbol: "photo.fill", color: .gray)
            toggle(personalText("Fix dark icon (iOS 18)", "إصلاح الأيقونة الداكنة (iOS 18)"), personalText("Removes primary dark icon renditions only when a matching default exists. Other assets stay intact.", "بيشيل نسخة الأيقونة الداكنة إذا إلها نسخة افتراضية مطابقة. باقي صور التطبيق بتضل."), Binding(get: { draft.fixDarkIcon ?? false }, set: { draft.fixDarkIcon = $0 }), symbol: "moon", color: .yellow)
            HStack(spacing: 10) {
                settingSymbol("slider.horizontal.3", color: .blue)
                Text(personalText("Injection style", "نمط الحقن")).font(.subheadline)
                Spacer(minLength: 8)
                Picker(personalText("Injection style", "نمط الحقن"), selection: $globalInjectionMethod) {
                    ForEach(InjectionMethod.allCases, id: \.self) { method in
                        Text(method.title).tag(method.rawValue)
                    }
                }.pickerStyle(.menu).labelsHidden()
                    .accessibilityIdentifier("project-global-injection-style")
            }
            Text(personalText("Default for all projects. Per-add-on choices override it.", "افتراضي لكل المشاريع. اختيارك لكل إضافة بيتقدّم عليه."))
                .font(.caption).foregroundStyle(MirsaPalette.textSecondary)
            toggle(personalText("New tweaks first", "الإضافات الجديدة أولاً"), personalText("Injected libraries load before the app's own.", "المكتبات المحقونة بتتحمّل قبل مكتبات التطبيق."), Binding(get: { draft.newTweaksFirst ?? false }, set: { draft.newTweaksFirst = $0 }), symbol: "square.3.layers.3d.top.filled", color: .teal)
            HStack(spacing: 10) {
                settingSymbol("gamecontroller", color: .red)
                Text(personalText("Game Mode", "وضع الألعاب")).font(.subheadline)
                Spacer()
                Picker("", selection: Binding(get: { draft.gameMode ?? .keep }, set: { draft.gameMode = $0 })) {
                    Text(personalText("Keep", "إبقاء")).tag(PersonalGameMode.keep)
                    Text(personalText("On", "تشغيل")).tag(PersonalGameMode.on)
                    Text(personalText("Off", "إيقاف")).tag(PersonalGameMode.off)
                }.pickerStyle(.menu)
            }
            HStack(spacing: 10) {
                settingSymbol("iphone", color: .gray)
                Text(personalText("Minimum iOS", "أدنى إصدار iOS")).font(.subheadline)
                Spacer()
                Picker("", selection: draftBinding(\.minimumOS)) {
                    Text(personalText("Keep", "إبقاء")).tag("")
                    ForEach(["12.0", "13.0", "14.0", "15.0", "16.0", "17.0", "18.0"], id: \.self) { Text($0).tag($0) }
                }.pickerStyle(.menu)
            }
            HStack(spacing: 10) {
                settingSymbol("key", color: .indigo)
                VStack(alignment: .leading, spacing: 2) {
                    Text(personalText("Custom entitlements", "Entitlements مخصّصة")).font(.subheadline)
                    Text(draft.customEntitlementsName ?? personalText("None. Still limited by the profile.", "ما في. وبتبقى محدودة بالبروفايل.")).font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                }
                Spacer()
                if draft.customEntitlements != nil {
                    Button { draft.customEntitlements = nil; draft.customEntitlementsName = nil } label: { Image(systemName: "trash") }
                }
                Button { openProjectInput(.entitlements) } label: { Image(systemName: "square.and.arrow.down") }
            }.buttonStyle(.mirsaPress)
            entitlementPresetControls
            Toggle(personalText("Original package executable advisory before signing", "فحص ملفات الحزمة الأصلية التنفيذية قبل التوقيع"), isOn: Binding(get: { draft.executablePreflight ?? false }, set: { draft.executablePreflight = $0 }))
                .font(.subheadline)
            Text(personalText("Optional. Checks encryption and obvious platform/architecture mismatches only. Not a malware scan. You can sign despite findings.", "اختياري. بيفحص التشفير واختلافات المنصة والمعمارية الواضحة بس. مو فحص برمجيات خبيثة، وفيك توقّع رغم التنبيهات."))
                .font(.caption).foregroundStyle(MirsaPalette.textSecondary)
        }
            )
    }
    private var entitlementPresetControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(personalText("Requested signing entitlements", "صلاحيات مطلوبة عند التوقيع")).font(.subheadline.weight(.semibold))
            presetToggle(personalText("Debugger attachment", "إرفاق مصحّح الأخطاء"), \.debugger)
            presetToggle(personalText("Increased memory limit", "زيادة حد الذاكرة"), \.increasedMemory)
            presetToggle(personalText("Increased debugging memory", "زيادة ذاكرة تصحيح الأخطاء"), \.debuggingMemory)
            presetToggle(personalText("Communication notifications", "إشعارات التواصل"), \.communicationNotifications)
            Text(personalText("Requests, not guarantees. The profile and iOS decide what is allowed. Debugging memory is for development. Presets override matching custom keys only while enabled.", "هاي طلبات مو ضمان. البروفايل وiOS بيحددوا المسموح. ذاكرة التصحيح للتطوير. الخيارات المفعّلة بس بتتقدّم على نفس المفاتيح بالملف المخصص."))
                .font(.caption).foregroundStyle(MirsaPalette.textSecondary)
        }
    }
    private func presetToggle(_ title: String, _ key: WritableKeyPath<SigningTools43EntitlementPresets, Bool>) -> some View {
        Toggle(title, isOn: Binding(get: {
            (draft.signingEntitlementPresets ?? SigningTools43EntitlementPresets())[keyPath: key]
        }, set: { value in
            var presets = draft.signingEntitlementPresets ?? SigningTools43EntitlementPresets()
            presets[keyPath: key] = value
            draft.signingEntitlementPresets = presets
        })).font(.subheadline)
    }
    private func settingSymbol(_ name: String, color: Color) -> some View {
        Image(systemName: name).font(.body).foregroundStyle(color)
            .frame(width: 22).accessibilityHidden(true)
    }
    private func toggle(_ title: String, _ sub: String, _ value: Binding<Bool>, symbol: String? = nil, color: Color = .secondary) -> some View {
        Toggle(isOn: value) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 10) {
                    if let symbol { settingSymbol(symbol, color: color) }
                    Text(title).font(.subheadline)
                }
                Text(sub).font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                    .padding(.leading, symbol == nil ? 0 : 32)
            }
        }.tint(LCPalette.green)
    }
    private var depsCard: some View {
        depsContent.lcCard()
    }
    /// Main binary dependencies (collapsible).
    private var depsContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.easeOut(duration: 0.25)) { showDeps.toggle() } } label: {
                HStack {
                    Label(personalText("Main binary dependencies", "اعتماديات الملف الرئيسي"), systemImage: "link").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(deps.map { ProjectDisplayFormat.decimal($0.count) } ?? "…").foregroundStyle(MirsaPalette.textSecondary)
                    Image(systemName: showDeps ? "chevron.up" : "chevron.down")
                }
            }.buttonStyle(.mirsaPress)
            if showDeps { LazyVStack(alignment: .leading, spacing: 8) { ForEach(deps ?? [], id: \.self) { Text($0).font(.caption2.monospaced()).foregroundStyle(MirsaPalette.textSecondary).lineLimit(2) } } }
        }
    }
    private var projectSources: [ProjectBrowserSource] {
        var result: [ProjectBrowserSource] = []
        func add(_ title: String, _ url: URL, kind: ProjectBrowserSource.Kind = .generic) {
            let root = url.deletingLastPathComponent()
            guard FileManager.default.fileExists(atPath: url.path),
                  (try? PersonalProjectFolder.validated(url, in: root)) != nil else { return }
            result.append(ProjectBrowserSource(title: title, url: url, kind: kind))
        }
        add(MirsaTr.lit("Original IPA"), library.url(app), kind: .originalIPA)
        add(MirsaTr.lit("Project configuration"), library.draftURL(app), kind: .configuration)
        add(MirsaTr.lit("Project icon"), library.iconURL(app), kind: .icon)
        add(MirsaTr.lit("Extracted app"), bundleDirs.original, kind: .extractedApp)
        add(MirsaTr.lit("Staged changes"), bundleDirs.staging, kind: .stagedChanges)
        for id in draft.tweakIDs {
            if let item = tweak(id) {
                add(item.name, IPATweakLibrary.root.appendingPathComponent(id.uuidString), kind: .tweak)
            }
        }
        let signedBase = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MirsaSignedExports")
        if let relative = UserDefaults.standard.string(forKey: "mirsa.project.signed." + app.id.uuidString),
           let signed = try? PersonalProjectFolder.validated(signedBase.appendingPathComponent(relative), in: signedBase) {
            add(MirsaTr.lit("Signed IPA"), signed, kind: .signedIPA)
        }
        if let output { add(MirsaTr.lit("Exported IPA"), output, kind: .exportedIPA) }
        if let state = signing.state, state.projectID == app.id, let file = state.result?.url {
            add(MirsaTr.lit("Signed IPA"), file, kind: .signedIPA)
        }
        return result
    }
    private func openWorkspace() {
        draftWriter.flush()
        // Logical view of existing project files. Browsing never creates or migrates an empty UUID folder.
        workspace = ProjectFolderLocation(url: library.url(app).deletingLastPathComponent())
    }
    private func inspect() async {
        let projectLease: PersonalProjectMutationFence.Lease
        let rootLease: PortableBackup43Ownership.MutationLease
        do {
            projectLease = try library.beginMutation(for: app.id)
            do { rootLease = try PortableBackup43Ownership.shared.beginMutation() }
            catch { library.mutationFence.end(projectLease); throw error }
        } catch { return }
        defer {
            PortableBackup43Ownership.shared.endMutation(rootLease)
            library.mutationFence.end(projectLease)
        }
        let input = library.url(app)
        let result = await PersonalProjectInspection.shared.inspect(input)
        guard !Task.isCancelled else { return }
        extensionCount = result?.extensions ?? 0
        deps = result?.dependencies ?? []
        existingLibraries = result?.existingLibraries ?? []
    }

    private var certificateCard: some View {
        certificateContent.lcCard()
    }
    /// Certificate selection, warnings, expiry, nested profiles, choose and manage.
    private var certificateContent: AnyView {
        AnyView(
        VStack(alignment: .leading, spacing: 10) {
            Label(personalText("Signing certificate", "شهادة التوقيع"), systemImage: "key.fill").font(.subheadline.weight(.semibold))
            if let selected {
                Text(selected.name).font(.headline).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                if !selected.verification.isVerified {
                    Label(selected.verification.warningText, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Text(tr("Team ID: ", "معرّف الفريق: ") + "\u{2066}\(selected.teamID)\u{2069}").font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                if let expiry = selected.expiry {
                    Text(personalText("Local expiry date: ", "تاريخ الانتهاء المحلي: ") + expiry.formatted(date: .abbreviated, time: .omitted))
                        .font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                }
            } else {
                Text(personalText("No saved certificate yet.", "ما في شهادة محفوظة.")).font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
            }
            ForEach(identities.filter { $0.id != selected?.id }) { identity in
                Toggle(isOn: Binding(get: { (draft.additionalProfileIDs ?? []).contains(identity.id) }, set: { enabled in
                    var ids = draft.additionalProfileIDs ?? []
                    ids.removeAll { $0 == identity.id }
                    if enabled { ids.append(identity.id) }
                    draft.additionalProfileIDs = ids
                })) {
                    Text(personalText("Nested profile", "بروفايل للتطبيقات المضمّنة") + " · " + identity.name).font(.caption)
                }
            }
            if identities.count > 1 {
                Menu {
                    ForEach(identities) { i in Button(i.name + " · " + i.teamID) { try? PersonalIdentityVault.select(i.id); Task { await reloadIdentities() } } }
                } label: { Label(personalText("Choose certificate", "اختيار الشهادة"), systemImage: "checkmark.seal") }
            }
            if selected == nil {
                Label(personalText("No certificate: export will apply the configuration only and the IPA stays UNSIGNED.", "بدون شهادة: التصدير بيطبّق الإعدادات بس والـ IPA بيضل غير موقّع."), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
            Button { showCertificates = true } label: {
                Label(personalText("Manage certificates", "إدارة الشهادات"), systemImage: "slider.horizontal.3")
            }
        }
            )
    }

    /// Called after validated disk publication and native store reload. This is
    /// deliberately synchronous and read-only, including while exclusive holds.
    private func reloadRestoredDraft() {
        guard library.loadError == nil, tweaks.loadError == nil,
              library.apps.contains(where: { $0.id == app.id }) else {
            loaded = false
            draftDestination = nil
            dismiss()
            return
        }
        do {
            let restored = try ProjectAttachmentStore.draft(app)
            restoredDraftBaseline = restored
            draftDestination = library.draftURL(app)
            draftTicket = try? library.mutationTicket(for: app.id)
            storedDraft = restored
            icon = library.icon(for: app)
            bundleManager = nil
            showSounds = false
            workspace = nil
            extensionCount = nil
            deps = nil
            existingLibraries = []
            loaded = true
        } catch {
            loaded = false
            draftDestination = nil
            message = error.localizedDescription
        }
    }

    private func load() async {
        await reloadIdentities()
        icon = library.icon(for: app)
        if let refreshed = await library.ensureIcon(for: app) { icon = refreshed }
        var d = PersonalProjectDraft(name: app.name, bundleID: app.bundleID, version: app.version,
                                     outputFilename: app.name.replacingOccurrences(of: "/", with: "-") + "-signed")
        let draftURL = library.draftURL(app)
        if let saved = await Task.detached(priority: .userInitiated, operation: {
            guard let data = try? Data(contentsOf: draftURL) else { return nil as PersonalProjectDraft? }
            return try? JSONDecoder().decode(PersonalProjectDraft.self, from: data)
        }).value { d = saved }
        #if DEBUG
        if MirsaUITestHarness.active && ProcessInfo.processInfo.arguments.contains("-MirsaProjectThemesFixture") {
            d.tweakIDs = [tweaks.projectThemesScreenshotFixture()]
            // Inert presentation-only identity: never stored in the vault or used to sign.
            let fixture = PersonalIdentityVault.SavedIdentity(
                id: "project-theme-ui", material: .init(p12: Data(), password: "", profile: Data()),
                name: "Mirsa UI Certificate", teamID: "UITESTONLY", bundleID: "*",
                expiry: Date().addingTimeInterval(30 * 86_400), profileType: "Development",
                verification: .unknown, entitlements: [:], devices: [])
            identities = [fixture]
            selectedID = fixture.id
        }
        #endif
        draftDestination = library.draftURL(app)
        restoredDraftBaseline = d
        draftTicket = try? library.mutationTicket(for: app.id)
        storedDraft = d; loaded = true
        maybeLoadTargets()
        #if DEBUG
        if MirsaUITestHarness.active && ProcessInfo.processInfo.arguments.contains("-MirsaRuntimeEncryptedFixture") {
            message = RuntimeArabicPipeline.encryptedFixtureNotice()
        }
        #endif
    }
    /// Same offMain pattern as the certificate manager: listing identities
    /// decodes every saved P12, which froze this screen on open. (#53, audit b-10)
    private func reloadIdentities() async {
        do {
            let (all, id) = try await PersonalIdentityVault.offMain {
                (try PersonalIdentityVault.savedIdentities(), try PersonalIdentityVault.selectedID())
            }
            identities = all
            selectedID = id
        } catch { message = error.localizedDescription }
    }
    /// Auto-load targets when tweaks are configured but no capabilities were
    /// loaded yet — the manual reload was hidden inside a method menu. (#53, audit b-11)
    /// Only the first time: loadTargets clears caps while re-inspecting.
    /// Skipped under the UI test harness (fixtures present a static screen).
    private func maybeLoadTargets() {
        #if DEBUG
        if MirsaUITestHarness.active { return }
        #endif
        let comps = visibleComponents()
        let missingComponent = comps.contains { injectionCaps.component($0.id) == nil }
        if injectionCaps.mainTarget == nil || targetContext != targetDiscoveryContext || missingComponent {
            loadTargets()
        }
    }
    /// Names the failing tweak, method and target for a plan error. (#53, audit b-12)
    private func planMessage(component: TweakComponent, error: InjectionMethodStore.PlanError) -> String {
        let name = "\(component.subtitle) (\(component.title))"
        switch error {
        case .unsupported(let m):
            return tr5("«\(name)»: the \(m.title) method is not supported for this target. Reload targets and pick the method again.",
                                "«\(name)»: طريقة \(m.title) مو مدعومة لهالهدف. أعد تحميل الأهداف واختار الطريقة مرة تانية.", de: "«\(name)»: Die Methode \(m.title) wird für dieses Ziel nicht unterstützt. Ziele neu laden und die Methode erneut auswählen.", ckb: "«\(name)»: ڕێگەی \(m.title) بۆ ئەم ئامانجە پشتگیری نەکراوە. ئامانجەکان باربکەرەوە و ڕێگاکە دووبارە هەڵبژێرەوە.", kmr: "«\(name)»: rêbaza \(m.title) ji bo vê armancê nayê piştgirîkirin. Armancan ji nû ve bar bike û rêbazê dîsa hilbijêre.")
        case .staleTarget(let t):
            return tr5("«\(name)»: target \(t) is no longer available. Reload targets and pick again.",
                                "«\(name)»: الهدف \(t) ما عاد موجود. أعد تحميل الأهداف واختار من جديد.", de: "«\(name)»: Ziel \(t) ist nicht mehr verfügbar. Ziele neu laden und erneut auswählen.", ckb: "«\(name)»: ئامانجی \(t) چیتر بەردەست نییە. ئامانجەکان باربکەرەوە و دووبارە هەڵبژێرەوە.", kmr: "«\(name)»: armanca \(t) êdî ne berdest e. Armancan ji nû ve bar bike û dîsa hilbijêre.")
        case .missingSelection(let m):
            return tr5("«\(name)»: the \(m.title) method needs a selection first.",
                                "«\(name)»: طريقة \(m.title) بدها اختيار أولاً.", de: "«\(name)»: Die Methode \(m.title) erfordert zuerst eine Auswahl.", ckb: "«\(name)»: ڕێگەی \(m.title) پێویستی بە هەڵبژاردنێکە سەرەتا.", kmr: "«\(name)»: rêbaza \(m.title) pêşî hewceyî hilbijartinekê ye.")
        case .duplicateProcess(let p):
            return tr5("«\(name)»: process \(p) is selected twice.",
                                "«\(name)»: العملية \(p) مختارة مرتين.", de: "«\(name)»: Prozess \(p) ist doppelt ausgewählt.", ckb: "«\(name)»: پڕۆسەی \(p) دووجار هەڵبژێردراوە.", kmr: "«\(name)»: pêvajoya \(p) du caran hatiye hilbijartin.")
        case .unknownMethod(let raw):
            return tr5("«\(name)»: unknown injection method «\(raw)». Pick the method again.",
                                "«\(name)»: طريقة حقن مو معروفة «\(raw)». اختار الطريقة مرة تانية.", de: "«\(name)»: Unbekannte Injektionsmethode «\(raw)». Wähle die Methode erneut aus.", ckb: "«\(name)»: ڕێگەی دەرزیلێدانی نادیار «\(raw)». ڕێگاکە دووبارە هەڵبژێرەوە.", kmr: "«\(name)»: rêbaza derzîlêdanê ya nenas «\(raw)». Rêbazê dîsa hilbijêre.")
        }
    }
    private func cleanOutput() {
        if let output, output != signing.state?.result?.url { MirsaManagedTmp.end(output.deletingLastPathComponent()) }
        output = nil
    }

    /// Only the optional scan belongs to this screen. Global signing is deliberately
    /// not canceled when navigation or an install-log presentation hides the editor.
    private func cancelPreflight() {
        guard preflightAttempt.isPending else { return }
        preflightAttempt.cancel()
        preflightTask?.cancel()
        preflightTask = nil
        preflightReview = nil
        configBusy = false
    }

    private func sign(preflightContinuation: UUID? = nil, skipPreflight: Bool = false, confirmedCollisionReplace: Bool = false) {
        // A continuation must consume its own completed attempt exactly once.
        // Check before readiness/UI updates so stale alert actions are inert.
        if let attempt = preflightContinuation {
            guard !configBusy, !signing.running,
                  preflightAttempt.consume(attempt) else { return }
            preflightReview = nil
        } else {
            guard !preflightAttempt.isPending else { return }
        }
        let ownership = PortableBackup43Ownership.shared
        let mutation: PortableBackup43Ownership.MutationLease
        let projectLease: PersonalProjectMutationFence.Lease
        do {
            projectLease = try library.beginMutation(for: app.id)
            do { mutation = try ownership.beginMutation() }
            catch { library.mutationFence.end(projectLease); throw error }
        } catch { message = error.localizedDescription; return }
        let fence = library.mutationFence
        var mutationTransferred = false
        defer {
            if !mutationTransferred {
                ownership.endMutation(mutation)
                fence.end(projectLease)
            }
        }
        do { try intake.requireReady(loaded: loaded, library: tweaks) }
        catch { message = error.localizedDescription; return }
        guard !configBusy, !signing.running else { return }
        if !skipPreflight && preflightContinuation == nil && (draft.executablePreflight ?? false) {
            guard let attempt = preflightAttempt.begin() else { return }
            configBusy = true
            let input = library.url(app)
            mutationTransferred = true
            preflightTask = Task { @MainActor in
                defer { ownership.endMutation(mutation); fence.end(projectLease) }
                let scan = Task.detached(priority: .userInitiated) {
                    do {
                        let report = try SigningTools43Preflight.scan(ipa: input)
                        return report.needsReview ? report.summary : nil
                    } catch {
                        return personalText("The optional executable scan could not complete. No safety conclusion is available.", "الفحص الاختياري ما اكتمل. ما في نتيجة أمان مضمونة.") + "\n" + error.localizedDescription
                    }
                }
                let review: String? = await withTaskCancellationHandler {
                    await scan.value
                } onCancel: {
                    scan.cancel()
                }
                guard !Task.isCancelled,
                      preflightAttempt.complete(attempt, needsReview: review != nil) else { return }
                preflightTask = nil
                configBusy = false
                if let review { preflightReview = review }
                else { sign(preflightContinuation: attempt) }
            }
            return
        }
        draftWriter.flush()
        let material = selected?.material
        cleanOutput(); message = nil
        var options = PersonalProjectOptions()
        options.soundReplacements = draft.soundReplacements ?? []
        options.displayName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        options.bundleID = draft.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        options.version = draft.version.trimmingCharacters(in: .whitespacesAndNewlines)
        options.outputFilename = draft.outputFilename
        options.fileSharing = draft.fileSharing
        options.removeURLSchemes = draft.removeURLSchemes
        options.removeEmbeddedProfile = draft.removeEmbeddedProfile
        options.removeWatchApp = draft.removeWatchApp
        options.removeExtensions = draft.removeExtensions ?? false
        options.removeAppClips = draft.removeAppClips ?? false
        options.applyTranslationChoice(from: draft, originalBundleID: app.bundleID)
        options.appLock = draft.appLock ?? false
        options.longShot = draft.longShot ?? false
        options.keyboardBar = draft.keyboardBar ?? false
        options.listMotion = draft.listMotion ?? false
        options.adBlock = draft.adBlock ?? false
        options.inspector = draft.inspector ?? false
        options.liveEdit = draft.liveEdit ?? false
        options.backgroundNotifications = draft.backgroundNotifications ?? false
        options.backgroundMethods = []
        if draft.backgroundAudio ?? false { options.backgroundMethods.append(.audio) }
        if draft.backgroundLocation ?? false { options.backgroundMethods.append(.significantLocation) }
        // Linked-device copy (patch #10): the signed copy runs as
        // "<bundleID>.mirsa" with a "+" display name, next to the official
        // app. Off by default; when off, nothing below changes behaviour.
        // Translation keeps working: the server's translation store is
        // keyed by the base bundle ID (see backend/runtime-translate/
        // schema.sql mirsa_runtime_store_bundle), so the .mirsa copy shares
        // the original app's dictionary and reviewed translations.
        let linkedPlan = linkedPlanPreview
        if let linkedPlan {
            options.bundleID = linkedPlan.linkedBundleID
            options.displayName = linkedPlan.linkedName
            options.linkedDeviceNotifications = true
        }
        options.strictProfile = draft.strictProfile ?? false
        options.gameMode = draft.gameMode ?? .keep
        options.fixDarkIcon = draft.fixDarkIcon ?? false
        options.fixWhiteIcon = draft.fixWhiteIcon ?? false
        options.newTweaksFirst = draft.newTweaksFirst ?? false
        // The global default must not depend on stale/unselected override keys.
        // Explicit plan entries carry their own method and override this fallback.
        options.useLoader = InjectionMethodStore.defaultMethod(direct: draft.directInjection) == .load_control
        options.existingLibraryEdits = draft.existingLibraryEdits ?? []
        options.iconPNG = draft.iconPNG
        do {
            options.customEntitlements = try (draft.signingEntitlementPresets ?? SigningTools43EntitlementPresets()).merging(custom: draft.customEntitlements)
        } catch { message = error.localizedDescription; return }
        options.exportExtension = draft.exportExtension ?? "ipa"
        options.additionalProfiles = identities.filter { (draft.additionalProfileIDs ?? []).contains($0.id) }.map { $0.material.profile }
        let minimum = draft.minimumOS.trimmingCharacters(in: .whitespacesAndNewlines)
        options.minimumOS = minimum.isEmpty ? nil : minimum
        var explicitCollisionURLs: [URL] = []
        do {
            if let overlay = draft.bundleOverlay, !overlay.isEmpty {
                options.bundleOverlay = overlay; options.bundleBlobs = bundleDirs.staging; options.bundleOriginal = bundleDirs.original
            }
            let comps = try components(requireAvailable: true)
            explicitCollisionURLs = comps.filter { draft.originalPluginReplacements?[$0.id] == nil }.map(\.url)
            options.libraries = comps.map(\.url)
            options.selectedComponentIDs = comps.map(\.id)
            options.draftRevision = try PersonalInjectionProof.revision(draft)
            let targets = draft.tweakTargets ?? [:]
            let methods = draft.injectionMethods ?? [:]
            if comps.contains(where: { targets[$0.id] != nil || methods[$0.id] != nil || draft.originalPluginReplacements?[$0.id] != nil }) {
                guard injectionCaps.mainTarget != nil || comps.allSatisfy({ draft.originalPluginReplacements?[$0.id] != nil }) else { message = personalText("Load targets first.", "حمّل الأهداف أولاً."); return }
                // #53: name the failing tweak + method + target instead of one
                // generic sentence for every PlanError (audit b-12).
                var entries: [InjectionPlanEntry] = []
                for c in comps {
                    if let replacement = draft.originalPluginReplacements?[c.id] {
                        entries.append(InjectionPlanEntry(id: c.id, library: c.url.path, target: replacement.owner, method: .direct, replacement: replacement))
                        continue
                    }
                    do {
                        entries.append(try InjectionMethodStore.entry(id: c.id, library: c.url.path, tweakTarget: targets[c.id], methods: draft.injectionMethods, legacyDirect: draft.directInjection,
                                                                       processTargets: draft.injectionProcessTargets, sharedTargets: draft.injectionSharedTargets, caps: injectionCaps))
                    } catch let plan as InjectionMethodStore.PlanError {
                        message = planMessage(component: c, error: plan)
                        return
                    }
                }
                options.injections = entries
                options.injectionOrder = comps.map(\.id)
            }
        } catch { message = error.localizedDescription; return }
        if confirmedCollisionReplace {
            options.replaceCollisions = true
        } else {
            let collided = InjectionCollisionPlan.preflightCollisions(
                existingLibraries: existingLibraries,
                edits: options.existingLibraryEdits,
                explicitAddonURLs: explicitCollisionURLs,
                builtInNames: options.builtInCollisionCandidates()
            )
            if !collided.isEmpty {
                collisionPromptNames = collided
                return
            }
        }
        UserDefaults.standard.set(options.draftRevision, forKey: "mirsa.project.revision." + app.id.uuidString)
        let selectedTweakIDs = draft.tweakIDs
        let input = library.url(app)
        let signingOptions = options
        if let material {
            showInstallLog = true
            signing.start(projectID: app.id, title: app.name, input: input, material: material,
                          pairingPath: PairingController.pairingFilePath(), options: signingOptions, selectedTweakIDs: selectedTweakIDs,
                          linkedPlan: linkedPlan)
            return
        }
        configBusy = true
        mutationTransferred = true
        Task {
            defer { ownership.endMutation(mutation); fence.end(projectLease) }
            do {
                output = try await Task.detached(priority: .userInitiated) {
                    try PersonalCertificateSigner.exportConfigurationOnly(ipa: input, options: signingOptions)
                }.value
                draft.appliedTweakIDs = selectedTweakIDs
                message = personalText("Configuration applied. This IPA is NOT signed.", "انطبقت الإعدادات. هاد الـ IPA غير موقّع.")
                if let notice = ArabicLocalizationPipeline.lastNotice { message = (message ?? "") + "\n" + notice }
                sharing = true
            } catch {
                // #44: same translated eager-dependency message as the
                // signed path (no retry button here — the message is inline).
                if let collision = error as? SigningCollisionError {
                    collisionPromptNames = collision.names.isEmpty ? [""] : collision.names
                    message = collision.localizedDescription
                } else if let collided = InjectionCollisionPlan.collidingNames(from: error.localizedDescription) {
                    collisionPromptNames = collided.isEmpty ? [""] : collided
                    message = InjectionCollisionPlan.promptMessage(names: collided)
                } else {
                    message = eagerDependencyMessage(for: error.localizedDescription) ?? error.localizedDescription
                }
            }
            configBusy = false
        }
    }

    // #44: the LoadControl eager-graph failure ("Unresolved or ambiguous
    // eager dependency: <load path>"). Returns the missing library's display
    // name, "" when the error carries no name (older build), nil when the
    // error is not that failure at all.
    private func eagerDependencyLibrary(in text: String?) -> String? {
        guard let text, text.contains("Unresolved or ambiguous eager dependency") else { return nil }
        guard let range = text.range(of: "Unresolved or ambiguous eager dependency: ") else { return "" }
        let raw = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "" : URL(fileURLWithPath: raw).lastPathComponent
    }

    // #44: the user-facing text for that failure. With direct injection off
    // it tells the user to turn it on (the alert adds the retry button);
    // with it already on it shows the translated error with the library name.
    private func eagerDependencyMessage(for text: String?) -> String? {
        guard let library = eagerDependencyLibrary(in: text) else { return nil }
        if loaderOn {
            return tr("This tweak didn't work with LoadControl. Choose Direct for this add-on and try again.",
                      "هالإضافة ما اشتغلت مع LoadControl. اختار «مباشر» لهالإضافة وجرّب مرة تانية.",
                      ckb: "ئەم تویکە لەگەڵ LoadControl کار ناکات. بۆ ئەم تویکە «ڕاستەوخۆ» هەڵبژێرە و دووبارە هەوڵ بدەرەوە.",
                      kmr: "Ev tweak bi LoadControl re nexebitî. Ji bo vê tweakê «Rasterast» hilbijêre û dîsa biceribîne.")
        }
        if library.isEmpty {
            return tr("Signing failed: an unresolved dependency.",
                      "فشل التوقيع: في اعتمادية ما انحلّت.",
                      ckb: "واژۆکردن سەرکەوتوو نەبوو: پێداویستییەک چارەسەر نەکرا.",
                      kmr: "Îmzekirin têk çû: girêdayîtiyek nehat çareserkirin.")
        }
        return tr5("Signing failed: unresolved dependency \(library).",
                  "فشل التوقيع: في اعتمادية ما انحلّت: \(library).",
                  de: "Signieren fehlgeschlagen: ungelöste Abhängigkeit \(library).", ckb: "واژۆکردن سەرکەوتوو نەبوو: پێداویستییەک چارەسەر نەکرا: \(library).",
                  kmr: "Îmzekirin têk çû: girêdayîtiyek nehat çareserkirin: \(library).")
    }

    // #44: the alert's retry — turn direct injection on and sign again.
    // sign() flushes the draft first, so the new toggle is what runs.
    private func enableDirectInjectionAndRetry() {
        resultAlert = nil
        eagerRetryOffered = false
        // Retry changes only this project's inherited LoadControl components,
        // never Settings or another project's choices.
        var methods = draft.injectionMethods ?? [:]
        for component in visibleComponents() where methods[component.id] == nil {
            methods[component.id] = InjectionMethod.direct.rawValue
        }
        draft.injectionMethods = methods
        draft.directInjection = true
        sign()
    }

    private func consumeSigningResult() {
        guard let state = signing.state, state.projectID == app.id, !state.running,
              consumedResult != state.id else { return }
        consumedResult = state.id
        eagerRetryOffered = false
        guard state.shouldPresentResultAlert else {
            // Opening itms-services is a system handoff, never verified installation.
            // Keep this inline in the bottom bar instead of showing a success/failure modal.
            resultAlert = nil
            message = ArabicLocalizationPipeline.lastNotice
            // A linked-device copy installed via handoff still needs its
            // linking steps (the install log cover may still be up; the
            // sheet presents once it is dismissed).
            if let linked = state.linkedPlan { linkedStepsPlan = linked }
            return
        }
        guard let result = state.result else {
            let text = state.error?.trimmingCharacters(in: .whitespacesAndNewlines)
            if !state.collisionNames.isEmpty {
                collisionPromptNames = state.collisionNames
                message = InjectionCollisionPlan.promptMessage(names: state.collisionNames)
                resultAlert = nil; return
            }
            if let collided = InjectionCollisionPlan.collidingNames(from: text ?? "") {
                collisionPromptNames = collided.isEmpty ? [""] : collided
                message = InjectionCollisionPlan.promptMessage(names: collided)
                resultAlert = nil; return
            }
            // #44: LoadControl eager failure — translated message, and the
            // retry button when direct injection is off.
            if let eager = eagerDependencyMessage(for: text) {
                message = eager
                eagerRetryOffered = loaderOn
            } else {
                message = (text?.isEmpty == false) ? text : personalText("Signing stopped before it finished. Try again.", "توقف التوقيع قبل ما يكتمل. جرّب من جديد.")
            }
            resultAlert = message; return
        }
        guard let ticket = state.projectMutationTicket,
              let projectLease = try? library.mutationFence.begin(ticket) else { return }
        defer { library.mutationFence.end(projectLease) }
        output = result.url
        library.markSigned(app)
        draft.appliedTweakIDs = state.selectedTweakIDs
        // Patch #66 — "Install after signing": the OTA install handoff
        // already happened inside the signing operation, so there is no
        // confirmation to wait for: skip the result alert and the share
        // sheet and just say the install was handed off to iOS.
        // "Delete after install" removes the signed IPA once it has been
        // handed off (the retained archive and the pack output).
        let autoInstall = MirsaSigningSettings.installAfterSigning
        if result.installed { message = personalText("Signed and installed.", "تم التوقيع والتثبيت.") }
        else if autoInstall {
            message = personalText("Signed. Installation was handed off to iOS.", "تم التوقيع. التثبيت تحوّل لنظام iOS.")
        }
        else {
            message = personalText("Signed locally but install failed: ", "تم التوقيع بس التثبيت فشل: ") + (result.installError ?? "")
                + "\n" + personalText("The signed IPA was kept for sharing.", "الـ IPA الموقّع انحفظ للمشاركة.")
        }
        if result.bundleIdentifierChanged, state.linkedPlan == nil { message = (message ?? "") + "\nتم تغيير المعرّف ليطابق البروفايل" }
        if !result.verification.isVerified { message = (message ?? "") + "\n" + result.verification.warningText }
        if let notice = ArabicLocalizationPipeline.lastNotice { message = (message ?? "") + "\n" + notice }
        if autoInstall {
            sharing = false
            if MirsaSigningSettings.deleteAfterInstall {
                if let archive = state.signedArchive { try? FileManager.default.removeItem(at: archive) }
                MirsaManagedTmp.end(result.url.deletingLastPathComponent())
                output = nil
            }
            // A linked-device copy still shows its linking steps instead
            // of the generic result alert.
            if let linked = state.linkedPlan { linkedStepsPlan = linked } else { resultAlert = nil }
        } else {
            sharing = !result.installed
            // A linked-device copy that installed shows its linking steps
            // instead of the generic result alert (the message stays inline
            // in the bottom bar). On install failure the share sheet opens
            // and the alert stays, as before.
            if let linked = state.linkedPlan, result.installed { linkedStepsPlan = linked } else { resultAlert = message }
        }
    }
}


// BEGIN TESTABLE PREFLIGHT ATTEMPT
/// Value-only lifecycle gate, owned by the editor's main-actor state. A canceled
/// detached scan may still finish, but its identity can never authorize signing.
struct PersonalPreflightAttempt {
    private enum Phase { case scanning, ready, review }
    private var current: (id: UUID, phase: Phase)?
    var isPending: Bool { current != nil }
    var reviewID: UUID? {
        guard let current, current.phase == .review else { return nil }
        return current.id
    }

    mutating func begin() -> UUID? {
        guard current == nil else { return nil }
        let id = UUID()
        current = (id, .scanning)
        return id
    }

    mutating func complete(_ id: UUID, needsReview: Bool) -> Bool {
        guard current?.id == id, current?.phase == .scanning else { return false }
        current = (id, needsReview ? .review : .ready)
        return true
    }

    mutating func consume(_ id: UUID) -> Bool {
        guard current?.id == id,
              current?.phase == .ready || current?.phase == .review else { return false }
        current = nil
        return true
    }

    mutating func cancel() { current = nil }
}
// END TESTABLE PREFLIGHT ATTEMPT
