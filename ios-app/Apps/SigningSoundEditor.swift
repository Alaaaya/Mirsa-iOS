import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

@MainActor final class SigningSoundEditorModel: ObservableObject {
    @Published var workspace: SigningSoundWorkspace?
    @Published var busy = false
    @Published var message: String?
    @Published var revision = 0
    private var task: Task<Void, Never>?
    private var player: AVAudioPlayer?
    private let speech = SigningSoundSpeech()
    private var onSave: (([SigningSoundReplacement]) -> Void)?
    func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true; message = nil; player?.stop()
        task = Task {
            defer { busy = false }
            do { try await operation(); try Task.checkCancellation(); revision += 1 }
            catch is CancellationError { }
            catch { message = error.localizedDescription }
        }
    }
    func load(_ ipa: URL, recipe: [SigningSoundReplacement] = [], onSave: (([SigningSoundReplacement]) -> Void)? = nil) {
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
    func play(_ url: URL) {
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
    func generate(_ entry: SigningSoundWorkspace.Entry, text: String) {
        guard let workspace else { return }
        let persist = onSave != nil
        perform { [self] in
            let generated = try await speech.generate(text, inside: workspace.root)
            defer { try? FileManager.default.removeItem(at: generated) }
            try Task.checkCancellation()
            let worker = Task.detached { try workspace.replace(entry, with: generated, persist: persist) }
            try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            try await publishSelection(workspace)
        }
    }
    func stop() { task?.cancel(); speech.cancel(); player?.stop() }
    private func publishSelection(_ workspace: SigningSoundWorkspace) async throws {
        guard let onSave else { return }
        let recipe = try await Task.detached { try workspace.recipe() }.value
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
        if let workspace { return workspace }
        return try await Task.detached {
            let opened = try SigningSoundWorkspace.open(original)
            try opened.restore(recipe)
            return opened
        }.value
    }
    func input(original: URL) async throws -> URL {
        guard let workspace, workspace.entries.contains(where: { workspace.replacement($0) != nil }) else { return original }
        player?.stop()
        let worker = Task.detached { try workspace.signingInput() }
        return try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
    }
}

struct SigningSoundEditor: View {
    let ipa: URL
    @ObservedObject var model: SigningSoundEditorModel
    var recipe: [SigningSoundReplacement] = []
    var onSave: (([SigningSoundReplacement]) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var picked: SigningSoundWorkspace.Entry?
    @State private var importing = false
    @State private var voiceEntry: SigningSoundWorkspace.Entry?
    @State private var text = ""
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    Text(SigningSoundText.text(.policy)).font(.footnote).foregroundStyle(.secondary)
                    if model.busy { ProgressView() }
                    if let message = model.message { Text(message).font(.footnote).foregroundStyle(.orange) }
                    if let workspace = model.workspace {
                        if workspace.entries.isEmpty { ContentUnavailableView(SigningSoundText.text(.empty), systemImage: "waveform") }
                        ForEach(workspace.entries) { entry in row(entry, workspace: workspace) }
                    }
                }.padding(20)
            }
            .background(AuroraBackground().ignoresSafeArea())
            .navigationTitle(SigningSoundText.text(.title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(SigningSoundText.text(.done)) { model.stop(); dismiss() }.disabled(model.busy) } }
        }
        .environment(\.layoutDirection, .leftToRight)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(model.busy)
        .task { model.load(ipa, recipe: recipe, onSave: onSave) }
        .onDisappear { model.stop() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls): if let url = urls.first, let picked { model.replace(picked, source: url) }
            case .failure(let error): model.message = error.localizedDescription
            }
            picked = nil
        }
        .sheet(item: $voiceEntry) { entry in
            NavigationStack {
                Form {
                    Text(SigningSoundText.text(.voiceInfo)).font(.footnote)
                    TextField(SigningSoundText.text(.text), text: $text, axis: .vertical)
                    Button(SigningSoundText.text(.generate)) { model.generate(entry, text: text); voiceEntry = nil }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text.count > 500)
                }
                .navigationTitle(SigningSoundText.text(.voice))
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(SigningSoundText.text(.done)) { voiceEntry = nil } } }
            }.presentationDetents([.medium, .large])
        }
    }
    @ViewBuilder private func row(_ entry: SigningSoundWorkspace.Entry, workspace: SigningSoundWorkspace) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(entry.id).font(.subheadline.weight(.semibold)).lineLimit(3)
            DisclosureGroup {
                Text(entry.format).font(.caption2).foregroundStyle(.secondary)
            } label: {
                Text(String(format: "%.2f s", entry.seconds)).font(.caption).foregroundStyle(.secondary)
            }.tint(.secondary)
            HStack {
                Button { model.play(entry.original) } label: { Label(SigningSoundText.text(.original), systemImage: "play.circle") }
                if let replacement = workspace.replacement(entry) {
                    Button { model.play(replacement) } label: { Label(SigningSoundText.text(.new), systemImage: "play.circle.fill") }
                }
            }.font(.subheadline)
            if entry.editable {
                HStack {
                    Button(SigningSoundText.text(.choose)) { picked = entry; importing = true }
                    Button(SigningSoundText.text(.voice)) { text = ""; voiceEntry = entry }
                    if workspace.replacement(entry) != nil { Button(SigningSoundText.text(.reset)) { model.reset(entry) } }
                }.font(.caption)
            } else { Text(SigningSoundText.text(.unsupported)).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        .mirsaCard(radius: MirsaRadius.m)
        .disabled(model.busy)
    }
}
