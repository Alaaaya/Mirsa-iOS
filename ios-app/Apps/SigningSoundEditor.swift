import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

@MainActor final class SigningSoundEditorModel: ObservableObject {
    @Published var workspace: SigningSoundWorkspace?
    @Published var busy = false
    @Published var message: String?
    @Published var revision = 0
    @Published var preparingOnlineVoice = false
    @Published var onlineVoiceProgress = 0.0
    @Published var previewGenerating = false
    @Published var previewProgress = 0.0
    @Published var voices: [SigningSoundVoicePolicy.Voice] = []
    @Published var voiceLanguage = SigningSoundSpeech.uiLanguage
    @Published var selectedVoiceIdentifier: String?
    static let onlineVoiceIdentifier = "mirsa-online"
    private var task: Task<Void, Never>?
    private var player: AVAudioPlayer?
    private var previewTask: Task<Void, Never>?
    private var previewGenerationID: UUID?
    private var previewURL: URL?
    private let speech = SigningSoundSpeech()
    private var onSave: (([SigningSoundReplacement]) -> Void)?
    private var projectTicket: PersonalProjectMutationFence.Ticket?
    private struct Mutation {
        let project: PersonalProjectMutationFence.Lease?
        let root: PortableBackup43Ownership.MutationLease
    }
    /// Retained by the actual operation, not by the presenting sheet.
    private func beginMutation() throws -> Mutation {
        let project = try projectTicket.map { try PersonalProjectMutationFence.shared.begin($0) }
        do {
            return Mutation(project: project, root: try PortableBackup43Ownership.shared.beginMutation())
        } catch {
            if let project { PersonalProjectMutationFence.shared.end(project) }
            throw error
        }
    }
    private func endMutation(_ mutation: Mutation) {
        PortableBackup43Ownership.shared.endMutation(mutation.root)
        if let project = mutation.project { PersonalProjectMutationFence.shared.end(project) }
    }
    func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        let mutation: Mutation
        do { mutation = try beginMutation() }
        catch { message = error.localizedDescription; return }
        stopVoicePreview()
        busy = true; message = nil
        task = Task {
            defer { endMutation(mutation); busy = false; preparingOnlineVoice = false }
            do { try await operation(); try Task.checkCancellation(); revision += 1 }
            catch is CancellationError { }
            catch { message = error.localizedDescription }
        }
    }
    func load(_ ipa: URL, recipe: [SigningSoundReplacement] = [],
              projectTicket: PersonalProjectMutationFence.Ticket? = nil,
              onSave: (([SigningSoundReplacement]) -> Void)? = nil) {
        guard !busy else { return }
        if self.projectTicket != projectTicket { workspace = nil }
        self.projectTicket = projectTicket
        self.onSave = onSave
        guard workspace == nil else { return }
        perform { [self] in
            let worker = Task.detached {
                let workspace = try SigningSoundWorkspace.open(ipa)
                try workspace.restore(recipe)
                return workspace
            }
            let opened = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            try Task.checkCancellation()
            workspace = opened
        }
    }
    /// Continues the streamed listing; each page is bounded and cancellable.
    func loadMore() {
        guard let workspace else { return }
        perform {
            let worker = Task.detached { try workspace.loadMore() }
            _ = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
        }
    }
    func play(_ url: URL) {
        speech.stopPreview()
        do {
            player?.stop()
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            player = try AVAudioPlayer(contentsOf: url)
            guard player?.play() == true else { throw SigningSoundWorkspace.fail(.invalid) }
        } catch { message = error.localizedDescription }
    }
    func replace(_ entry: SigningSoundWorkspace.Entry, source: URL) {
        guard let workspace else { return }
        let persist = onSave != nil
        perform { [self] in
            let worker = Task.detached {
                let access = source.startAccessingSecurityScopedResource()
                defer { if access { source.stopAccessingSecurityScopedResource() } }
                try workspace.replace(entry, with: source, persist: persist)
            }
            try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            try await publishSelection(workspace)
        }
    }
    func refreshVoices(text: String) {
        stopVoicePreview()
        let language = SigningSoundSpeech.textLanguage(text)
        let available = SigningSoundSpeech.availableVoices()
        let matching = SigningSoundVoicePolicy.voices(available, language: language)
        let keepOnline = (language == voiceLanguage && selectedVoiceIdentifier == Self.onlineVoiceIdentifier)
            || UserDefaults.standard.string(forKey: SigningSoundVoicePolicy.preferenceKey(language)) == Self.onlineVoiceIdentifier
        voiceLanguage = language
        voices = matching
        if keepOnline { selectedVoiceIdentifier = Self.onlineVoiceIdentifier }
        else {
            selectedVoiceIdentifier = SigningSoundVoicePolicy.selected(available, language: language, defaults: .standard)?.id
        }
    }
    func selectVoice(_ identifier: String) {
        stopVoicePreview()
        if identifier == Self.onlineVoiceIdentifier {
            selectedVoiceIdentifier = identifier
            UserDefaults.standard.set(identifier, forKey: SigningSoundVoicePolicy.preferenceKey(voiceLanguage))
            return
        }
        guard voices.contains(where: { $0.id == identifier }) else { return }
        selectedVoiceIdentifier = identifier
        SigningSoundVoicePolicy.remember(identifier, available: voices, language: voiceLanguage, defaults: .standard)
    }
    func previewVoice(_ identifier: String, text: String) {
        guard !busy else { return }
        stopVoicePreview()
        message = nil
        do { try speech.preview(text, identifier: identifier) }
        catch { message = error.localizedDescription }
    }
    /// Preview never changes the selected voice, sound replacement or saved recipe.
    func previewMirsaVoice(text: String) {
        guard !busy else { return }
        stopVoicePreview()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.unicodeScalars.count <= 500 else {
            message = SigningSoundText.text(.textLimit); return
        }
        let id = UUID()
        previewGenerationID = id
        previewGenerating = true
        previewProgress = 0
        message = nil
        previewTask = Task { [self] in
            defer {
                if previewGenerationID == id { previewGenerating = false; previewTask = nil }
            }
            do {
                let generated = try await SigningSoundOnlineVoice.generate(text: text) { [weak self] value in
                    guard self?.previewGenerationID == id else { return }
                    self?.previewProgress = value
                }
                guard !Task.isCancelled, previewGenerationID == id else {
                    try? FileManager.default.removeItem(at: generated)
                    return
                }
                previewURL = generated
                play(generated)
            } catch is CancellationError { }
            catch {
                guard !Task.isCancelled, previewGenerationID == id else { return }
                if let failure = error as? URLError,
                   failure.code == .notConnectedToInternet || failure.code == .networkConnectionLost {
                    message = SigningSoundText.text(.onlineUnavailable)
                } else { message = SigningSoundText.text(.onlineFailed) }
            }
        }
    }
    func stopVoicePreview() {
        previewGenerationID = nil
        previewTask?.cancel(); previewTask = nil
        previewGenerating = false; previewProgress = 0
        speech.stopPreview(); player?.stop()
        if let previewURL { try? FileManager.default.removeItem(at: previewURL) }
        previewURL = nil
    }
    func cancelOnlineVoice() {
        guard preparingOnlineVoice else { return }
        task?.cancel()
    }
    func generate(_ entry: SigningSoundWorkspace.Entry, text: String) {
        guard let workspace else { return }
        guard !busy, let identifier = selectedVoiceIdentifier else { return }
        let persist = onSave != nil
        perform { [self] in
            let generated: URL
            if identifier == Self.onlineVoiceIdentifier {
                preparingOnlineVoice = true
                onlineVoiceProgress = 0
                do {
                    generated = try await SigningSoundOnlineVoice.generate(text: text, targetDuration: min(entry.seconds, 60)) { [weak self] value in
                        self?.onlineVoiceProgress = value
                    }
                } catch is CancellationError { throw CancellationError() }
                catch let error as URLError where error.code == .notConnectedToInternet || error.code == .networkConnectionLost {
                    throw SigningSoundWorkspace.fail(.onlineUnavailable)
                } catch let error as SigningSoundOnlineVoice.Failure {
                    switch error {
                    case .invalidInput: throw SigningSoundWorkspace.fail(.textLimit)
                    case .invalidResult: throw SigningSoundWorkspace.fail(.invalid)
                    default: throw SigningSoundWorkspace.fail(.onlineFailed)
                    }
                } catch { throw SigningSoundWorkspace.fail(.onlineFailed) }
            } else {
                generated = try await speech.generate(text, voiceIdentifier: identifier, inside: workspace.root)
            }
            defer { try? FileManager.default.removeItem(at: generated) }
            try Task.checkCancellation()
            let worker = Task.detached { try workspace.replace(entry, with: generated, persist: persist) }
            try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            try await publishSelection(workspace)
        }
    }
    func stop() { task?.cancel(); stopVoicePreview(); speech.cancel() }
    private func publishSelection(_ workspace: SigningSoundWorkspace) async throws {
        guard let onSave else { return }
        let recipe = try await Task.detached { try workspace.recipe() }.value
        try Task.checkCancellation()
        onSave(recipe)
    }
    func reset(_ entry: SigningSoundWorkspace.Entry) {
        guard let workspace else { return }
        perform { [self] in
            workspace.reset(entry)
            try await publishSelection(workspace)
        }
    }
    /// Retained by the shared pending-import handoff, never interpreted as install success here.
    func selectionWorkspace(original: URL, recipe: [SigningSoundReplacement]) async throws -> SigningSoundWorkspace? {
        guard !recipe.isEmpty else { return nil }
        let mutation = try beginMutation()
        defer { endMutation(mutation) }
        if let workspace { return workspace }
        return try await Task.detached {
            let opened = try SigningSoundWorkspace.open(original)
            try opened.restore(recipe)
            return opened
        }.value
    }
    func input(original: URL) async throws -> URL {
        guard let workspace, !workspace.selectedReplacements().isEmpty else { return original }
        let mutation = try beginMutation()
        defer { endMutation(mutation) }
        player?.stop()
        let worker = Task.detached { try workspace.signingInput() }
        return try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
    }
}

struct SigningSoundEditor: View {
    let ipa: URL
    @ObservedObject var model: SigningSoundEditorModel
    var recipe: [SigningSoundReplacement] = []
    var projectTicket: PersonalProjectMutationFence.Ticket? = nil
    var onSave: (([SigningSoundReplacement]) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var picked: SigningSoundWorkspace.Entry?
    @State private var importing = false
    @State private var voiceEntry: SigningSoundWorkspace.Entry?
    @State private var text = ""
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    Text(SigningSoundText.text(.policy)).font(MirsaFont.caption).foregroundStyle(MirsaPalette.textSecondary).fixedSize(horizontal: false, vertical: true)
                    if model.busy {
                        if model.preparingOnlineVoice {
                            ProgressView(SigningSoundText.text(.onlineProgress), value: model.onlineVoiceProgress)
                                .tint(MirsaPalette.accent)
                            Button(SigningSoundText.text(.cancelVoice)) { model.cancelOnlineVoice() }
                                .font(.footnote).tint(MirsaPalette.accent)
                        }
                        else { ProgressView() }
                    }
                    if let message = model.message { Text(message).font(MirsaFont.caption).foregroundStyle(MirsaPalette.warning).fixedSize(horizontal: false, vertical: true) }
                    if let workspace = model.workspace {
                        if workspace.entries.isEmpty && !workspace.hasMore {
                            Label(SigningSoundText.text(.empty), systemImage: "waveform")
                                .font(MirsaFont.secondary).foregroundStyle(MirsaPalette.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                                .mirsaCard(radius: MirsaRadius.m)
                        }
                        ForEach(workspace.entries) { entry in row(entry, workspace: workspace) }
                        if workspace.skippedCount > 0 {
                            Text(String(format: SigningSoundText.text(.skipped), ProjectDisplayFormat.isolated(ProjectDisplayFormat.decimal(workspace.skippedCount))))
                                .font(MirsaFont.caption).foregroundStyle(MirsaPalette.textTertiary)
                        }
                        if workspace.hasMore && !model.busy {
                            Button { model.loadMore() } label: {
                                Label(SigningSoundText.text(.loadMore), systemImage: "arrow.down.circle")
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(MirsaPalette.accentSoft)
                                    .frame(maxWidth: .infinity).padding(14)
                            }.buttonStyle(.plain).mirsaCard(radius: MirsaRadius.m)
                        }
                    }
                }.padding(20)
            }
            .mirsaListBackground()
            .navigationTitle(SigningSoundText.text(.title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(SigningSoundText.text(.done)) { model.stop(); dismiss() }.disabled(model.busy) } }
        }
        .environment(\.layoutDirection, .leftToRight)
        .preferredColorScheme(MirsaPalette.scheme)
        .interactiveDismissDisabled(model.busy)
        .task { model.load(ipa, recipe: recipe, projectTicket: projectTicket, onSave: onSave) }
        .onDisappear { model.stop() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls): if let url = urls.first, let picked { model.replace(picked, source: url) }
            case .failure(let error): model.message = error.localizedDescription
            }
            picked = nil
        }
        .sheet(item: $voiceEntry, onDismiss: { model.stopVoicePreview() }) { entry in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(SigningSoundText.text(.voiceInfo)).font(.footnote).foregroundStyle(.secondary)
                        if let message = model.message { Text(message).font(.footnote).foregroundStyle(.orange) }
                        TextField(SigningSoundText.text(.text), text: $text, axis: .vertical)
                            .lineLimit(3...7)
                            .padding(14).mirsaCard(radius: MirsaRadius.m)
                        Text("\(text.unicodeScalars.count)/500").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        VStack(spacing: 0) {
                            HStack(spacing: 12) {
                                Button { model.selectVoice(SigningSoundEditorModel.onlineVoiceIdentifier) } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: model.selectedVoiceIdentifier == SigningSoundEditorModel.onlineVoiceIdentifier ? "checkmark.circle.fill" : "circle")
                                        Text(SigningSoundText.text(.mirsaVoice))
                                        Spacer(minLength: 0)
                                        Text(SigningSoundText.text(.onlineOnly)).font(.caption)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain).disabled(model.busy)
                                Button { model.previewMirsaVoice(text: text) } label: {
                                    Image(systemName: "play.circle.fill").font(.title3)
                                }
                                .buttonStyle(.plain).foregroundStyle(MirsaPalette.accent)
                                .accessibilityLabel(SigningSoundText.text(.previewVoice) + " " + SigningSoundText.text(.mirsaVoice))
                                .disabled(!validVoiceText || model.busy || model.previewGenerating)
                            }.padding(14)
                            if model.previewGenerating {
                                VStack(alignment: .leading, spacing: 10) {
                                    ProgressView(SigningSoundText.text(.onlineProgress), value: model.previewProgress)
                                        .tint(MirsaPalette.accent)
                                    Button(SigningSoundText.text(.cancelVoice)) { model.stopVoicePreview() }
                                        .font(.footnote).tint(MirsaPalette.accent)
                                }.padding(14)
                            }
                            ForEach(model.voices) { voice in
                                Divider().overlay(MirsaPalette.accent.opacity(0.15)).padding(.leading, 14)
                                voiceRow(voice)
                            }
                        }.mirsaCard(radius: MirsaRadius.m)
                        if model.voices.isEmpty {
                            Text(SigningSoundText.text(.voiceUnavailable)).font(.footnote).foregroundStyle(.orange)
                        }
                        Label(SigningSoundText.text(.downloadVoices), systemImage: "arrow.down.circle")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button(SigningSoundText.text(.generate)) {
                            model.generate(entry, text: text)
                            voiceEntry = nil
                        }
                        .buttonStyle(.borderedProminent).tint(MirsaPalette.accent)
                        .disabled(!validVoiceText || model.selectedVoiceIdentifier == nil || model.busy || model.previewGenerating)
                    }.padding(20)
                }
                .scrollContentBackground(.hidden)
                .mirsaSheetBackground()
                .navigationTitle(SigningSoundText.text(.voice))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(SigningSoundText.text(.done)) { model.stopVoicePreview(); voiceEntry = nil } } }
            }
            .environment(\.layoutDirection, .leftToRight)
            .preferredColorScheme(MirsaPalette.scheme)
            .presentationDetents([.medium, .large])
            .onAppear { model.refreshVoices(text: text) }
            .onChange(of: text) { _ in model.refreshVoices(text: text) }
            .onChange(of: scenePhase) { phase in
                if phase == .active { model.refreshVoices(text: text) }
                else { model.stopVoicePreview() }
            }
        }
    }
    private var validVoiceText: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.unicodeScalars.count <= 500
    }
    private func voiceRow(_ voice: SigningSoundVoicePolicy.Voice) -> some View {
        HStack(spacing: 12) {
            Button { model.selectVoice(voice.id) } label: {
                HStack(spacing: 10) {
                    Image(systemName: model.selectedVoiceIdentifier == voice.id ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(MirsaPalette.accent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(voice.name).font(.subheadline)
                        Text(voice.language).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if voice.quality > 0 {
                        Text(SigningSoundText.text(voice.quality == 2 ? .premium : .enhanced))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(MirsaPalette.accent)
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button { model.previewVoice(voice.id, text: text) } label: {
                Image(systemName: "play.circle.fill").font(.title3)
            }
            .buttonStyle(.plain).foregroundStyle(MirsaPalette.accent)
            .accessibilityLabel(SigningSoundText.text(.previewVoice) + " " + voice.name)
            .disabled(!validVoiceText || model.busy)
        }.padding(14)
    }
    @ViewBuilder private func row(_ entry: SigningSoundWorkspace.Entry, workspace: SigningSoundWorkspace) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(ProjectDisplayFormat.isolated(entry.id)).font(.subheadline.weight(.semibold)).lineLimit(2).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            DisclosureGroup {
                Text(ProjectDisplayFormat.isolated(entry.format)).font(.caption2).foregroundStyle(.secondary)
            } label: {
                Text(ProjectDisplayFormat.isolated(String(format: "%.2f s", locale: Locale(identifier: "en_US_POSIX"), entry.seconds))).font(.caption).foregroundStyle(.secondary)
            }.tint(.secondary)
            HStack {
                Button { model.play(entry.original) } label: { Label(SigningSoundText.text(.original), systemImage: "play.circle") }
                if let replacement = workspace.replacement(entry) {
                    Button { model.play(replacement) } label: { Label(SigningSoundText.text(.new), systemImage: "play.circle.fill") }
                }
            }.font(.subheadline)
            // Share the already-readable original, not a replacement or a converted preview.
            // The model retains its workspace for the lifetime of this sheet.
            ShareLink(item: entry.original) {
                Label(SigningSoundText.text(.shareAudio), systemImage: "square.and.arrow.up")
                    .font(.subheadline)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(MirsaPalette.accentSoft)
            .accessibilityLabel(SigningSoundText.text(.shareAudio) + " " + entry.original.lastPathComponent)
            .accessibilityIdentifier("app-sound-share-" + entry.id)
            if entry.editable {
                HStack(spacing: 14) {
                    Button(SigningSoundText.text(.choose)) { picked = entry; importing = true }
                    Button(SigningSoundText.text(.voice)) { text = ""; voiceEntry = entry }
                    if workspace.replacement(entry) != nil { Button(SigningSoundText.text(.reset)) { model.reset(entry) } }
                }.font(.caption.weight(.semibold)).foregroundStyle(MirsaPalette.accentSoft).buttonStyle(.plain)
            } else { Text(SigningSoundText.text(.unsupported)).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        .mirsaCard(radius: MirsaRadius.m)
        .disabled(model.busy)
    }
}
