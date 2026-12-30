import SwiftUI

/// Class-dump viewer (patch #45): the classes of a Mach-O binary, searchable,
/// each with its header, shareable as one combined .h or as a zip of one .h
/// per class. Encrypted (FairPlay) binaries show a clear message instead.
struct ClassDumpView: View {
    let url: URL
    let title: String
    @State private var result: ClassDump.DumpResult?
    @State private var error: String?
    @State private var query = ""
    @State private var shareURL: URL?
    @State private var sharing = false

    private var filtered: [ClassDump.ObjCClass] {
        guard let result else { return [] }
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return result.classes }
        let lq = q.lowercased()
        return result.classes.filter {
            $0.name.lowercased().contains(lq)
            || $0.methods.contains { $0.name.lowercased().contains(lq) }
            || $0.classMethods.contains { $0.name.lowercased().contains(lq) }
        }
    }

    var body: some View {
        Group {
            if let error {
                ContentUnavailableView {
                    Label(MirsaTr.ft("Class dump unavailable"), systemImage: "list.bullet.rectangle")
                } description: {
                    Text(error).foregroundStyle(MirsaPalette.textSecondary)
                }
            } else if result == nil {
                ProgressView(MirsaTr.ft("Reading classes…"))
            } else if let result {
                List {
                    if result.classes.isEmpty {
                        Text(MirsaTr.ft("No Objective-C classes in this binary.")).foregroundStyle(MirsaPalette.textSecondary)
                    }
                    ForEach(filtered) { cls in
                        NavigationLink { ClassHeaderView(cls: cls, binaryName: title) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(cls.name).font(.system(.footnote, design: .monospaced)).lineLimit(1)
                                    if cls.isSwift {
                                        Text("Swift").font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(Color.purple.opacity(0.25), in: Capsule())
                                    }
                                }
                                Text(MirsaTr.ft("%d methods · %d protocols", cls.methods.count + cls.classMethods.count, cls.protocols.count))
                                    .font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                            }
                        }
                    }
                }
                .searchable(text: $query, prompt: MirsaTr.ft("Search classes and methods"))
            }
        }
        .mirsaListBackground()
        .environment(\.layoutDirection, .leftToRight)
        .navigationTitle(title)
        .toolbar {
            if result != nil {
                Menu {
                    Button { shareCombined() } label: { Label(MirsaTr.ft("Share as .h"), systemImage: "doc") }
                    Button { shareZip() } label: { Label(MirsaTr.ft("Share as .zip"), systemImage: "archivebox") }
                } label: { Image(systemName: "square.and.arrow.up") }
            }
        }
        .sheet(isPresented: $sharing) {
            if let shareURL {
                NavigationStack {
                    ShareLink(item: shareURL) { Label(MirsaTr.ft("Share"), systemImage: "square.and.arrow.up") }
                        .navigationTitle(shareURL.lastPathComponent)
                        .toolbar { ToolbarItem(placement: .topBarLeading) { Button(MirsaTr.ft("Close")) { sharing = false } } }
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        do {
            let r = try await Task.detached { try ClassDump.dump(url) }.value
            result = r
        } catch ClassDump.Failure.encrypted {
            error = MirsaTr.ft("This binary is FairPlay-encrypted, its classes cannot be read.")
        } catch ClassDump.Failure.notMachO {
            error = MirsaTr.ft("Not a Mach-O executable or dylib.")
        } catch {
            self.error = String(describing: error)
        }
    }

    private func shareCombined() {
        guard let result else { return }
        Task {
            do {
                let text = ClassDump.combinedHeader(classes: result.classes, binaryName: title)
                let file = FileManager.default.temporaryDirectory
                    .appendingPathComponent("\(title) headers.h")
                try text.write(to: file, atomically: true, encoding: .utf8)
                shareURL = file; sharing = true
            } catch { self.error = String(describing: error) }
        }
    }

    private func shareZip() {
        guard let result else { return }
        Task {
            do {
                let fm = FileManager.default
                let dir = fm.temporaryDirectory.appendingPathComponent("mirsa-headers-\(UUID().uuidString)", isDirectory: true)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                for cls in result.classes {
                    let file = dir.appendingPathComponent("\(cls.name).h")
                    try ClassDump.header(for: cls, binaryName: title).write(to: file, atomically: true, encoding: .utf8)
                }
                let zip = fm.temporaryDirectory.appendingPathComponent("\(title) headers.zip")
                if fm.fileExists(atPath: zip.path) { try fm.removeItem(at: zip) }
                try BundleZipWriter.write(tree: dir, rootName: "\(title) headers", to: zip)
                try? fm.removeItem(at: dir)
                shareURL = zip; sharing = true
            } catch { self.error = String(describing: error) }
        }
    }
}

private struct ClassHeaderView: View {
    let cls: ClassDump.ObjCClass
    let binaryName: String
    @State private var copied = false

    var body: some View {
        ScrollView {
            Text(ClassDump.header(for: cls, binaryName: binaryName))
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle(cls.name)
        .toolbar {
            Button(copied ? MirsaTr.ft("Copied") : MirsaTr.ft("Copy")) {
                UIPasteboard.general.string = ClassDump.header(for: cls, binaryName: binaryName)
                copied = true
            }
        }
    }
}
