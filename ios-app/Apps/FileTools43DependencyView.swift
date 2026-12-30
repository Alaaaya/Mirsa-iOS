import SwiftUI

struct FileTools43DependencyView: View {
    let manager: BundleFileManager
    let entry: BundleEntry
    var onChange: () -> Void = {}
    @State private var bytes = Data()
    @State private var slices: [FileTools43MachO.Slice] = []
    @State private var sliceIndex = 0
    @State private var command: Int?
    @State private var path = ""
    @State private var kind: FileTools43MachO.Kind = .load
    @State private var form = false
    @State private var failure: String?
    @State private var confirmRemoval = false
    @State private var original = Data()
    @State private var pendingRemoval: Int?
    var body: some View {
        List {
            Section {
                Text(MirsaTr.ft("Changes affect only this staged copy. Sign the project again to use them. Adding or growing a path requires verified header padding."))
                    .font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
                if let failure { Text(failure).foregroundStyle(.red).textSelection(.enabled) }
            }
            if !slices.isEmpty {
                Picker(MirsaTr.ft("Architecture"), selection: $sliceIndex) {
                    ForEach(slices) { slice in Text("\(slice.id + 1) · " + String(format: "CPU 0x%X", slice.cpu)).tag(slice.id) }
                }
                .onChange(of: sliceIndex) { _ in command = nil; pendingRemoval = nil }
                if slices.indices.contains(sliceIndex) {
                    Section(MirsaTr.ft("Libraries")) {
                        ForEach(slices[sliceIndex].dependencies) { dependency in
                            Button {
                                command = dependency.id; path = dependency.path; kind = dependency.kind; form = true
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(dependency.path).font(.footnote.monospaced()).foregroundStyle(.primary)
                                    Text(dependency.kind.rawValue).font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                                }
                            }
                            .swipeActions {
                                Button(role: .destructive) { pendingRemoval = dependency.id; confirmRemoval = true } label: { Label(MirsaTr.ft("Remove"), systemImage: "trash") }
                            }
                        }
                        Button(MirsaTr.ft("Add dependency")) { command = nil; path = ""; kind = .load; form = true }
                    }
                }
            }
        }
        .mirsaListBackground()
        .navigationTitle(MirsaTr.ft("Edit dependencies"))
        .environment(\.layoutDirection, .leftToRight)
        .sheet(isPresented: $form) {
            NavigationStack {
                Form {
                    TextField(MirsaTr.ft("Library path"), text: $path, axis: .vertical)
                        .font(.footnote.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
                    Picker(MirsaTr.ft("Type"), selection: $kind) {
                        ForEach(FileTools43MachO.Kind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    if let failure { Text(failure).foregroundStyle(.red) }
                }
                .navigationTitle(MirsaTr.ft("Dependency"))
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(MirsaTr.ft("Cancel")) { form = false } }
                    ToolbarItem(placement: .confirmationAction) { Button(MirsaTr.ft("Apply")) { apply(command: command, path: path) } }
                }
            }
        }
        .confirmationDialog(MirsaTr.ft("Remove dependency?"), isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button(MirsaTr.ft("Remove"), role: .destructive) {
                if let pendingRemoval { apply(command: pendingRemoval, path: nil) }
            }
        } message: { Text(MirsaTr.ft("Removing a required library can prevent the app from opening.")) }
        .onAppear(perform: load)
    }
    private func load() {
        do {
            bytes = try manager.readData(entry.path)
            original = bytes
            slices = try FileTools43MachO.inspect(bytes)
            failure = nil
        } catch { failure = error.localizedDescription }
    }
    private func apply(command: Int?, path: String?) {
        do {
            // Refuse to overwrite another editor's staged changes.
            guard try manager.readData(entry.path) == original else {
                throw FileTools43Safety.Failure(message: "The file changed in another editor. Reopen it before editing.")
            }
            let changed = try FileTools43MachO.edit(bytes, slice: sliceIndex, command: command, path: path, kind: kind)
            try manager.stageWriteRaw(entry.path, data: changed)
            onChange()
            bytes = changed; original = changed
            slices = try FileTools43MachO.inspect(changed)
            failure = nil; form = false
        } catch { failure = error.localizedDescription }
    }
}
