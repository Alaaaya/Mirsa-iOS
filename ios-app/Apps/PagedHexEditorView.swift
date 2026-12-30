import SwiftUI

/// Paged hex editor (patch #45): offset + hex + ASCII, one 4 KiB page in
/// memory at a time — a multi-gigabyte file never loads fully. Text/hex
/// search scans the file in 1 MiB chunks. Editing changes bytes in memory
/// only; Save writes a NEW copy ("<name> edited.<ext>") and hands it to
/// `onSaveCopy` — the original file is never touched.
struct PagedHexEditorView: View {
    let url: URL
    let displayName: String
    /// Called with the edited copy (a temp file). The caller stores it where
    /// it belongs (staged into the bundle, or next to the original file).
    let onSaveCopy: (URL) async throws -> Void
    var onSaved: () -> Void = {}
    @State private var fileSize: Int = 0
    @State private var page = 0
    @State private var pageData = Data()
    @State private var edits: [Int: UInt8] = [:]
    @State private var selected: Int?
    @State private var input = ""
    @State private var query = ""
    @State private var results: [Int] = []
    @State private var resultIndex = 0
    @State private var searching = false
    @State private var jumpText = ""
    @State private var message: String?
    @State private var saving = false
    @State private var searchTask: Task<Void, Never>?
    private let perRow = 16
    private let pageSize = 4096
    @Environment(\.dismiss) private var dismiss

    private var pageCount: Int { max(1, (fileSize + pageSize - 1) / pageSize) }
    private var pageStart: Int { page * pageSize }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(0..<rowCount, id: \.self) { row in rowView(row).id(row) }
                    }.padding(.horizontal, 8)
                }
                .onChange(of: resultIndex) { _ in
                    if results.indices.contains(resultIndex) {
                        withAnimation { proxy.scrollTo((results[resultIndex] - pageStart) / perRow, anchor: .center) }
                    }
                }
            }
            pageBar
            editBar
            if let message { Text(message).font(.footnote).foregroundStyle(.red).padding(.horizontal) }
        }
        .environment(\.layoutDirection, .leftToRight)
        .navigationTitle(displayName)
        .toolbar {
            Button(MirsaTr.ft("Save a copy")) { saveCopy() }.disabled(edits.isEmpty || saving)
        }
        .onAppear(perform: loadInfo)
    }

    private var rowCount: Int { (pageData.count + perRow - 1) / perRow }

    private var searchBar: some View {
        HStack {
            TextField(MirsaTr.ft("Find hex (e.g. DE AD BE EF) or text"), text: $query)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .font(.system(.footnote, design: .monospaced)).onSubmit(runSearch)
            Button(MirsaTr.ft("Find"), action: runSearch)
            if searching { ProgressView() }
            if !results.isEmpty {
                Text("\(resultIndex + 1)/\(results.count)").font(.caption)
                Button { nextResult() } label: { Image(systemName: "chevron.down") }
            }
        }.padding(8)
    }

    private var pageBar: some View {
        HStack {
            Button { setPage(page - 1) } label: { Image(systemName: "chevron.left") }.disabled(page == 0)
            Text(MirsaTr.ft("Page %d of %d", page + 1, pageCount)).font(.caption).foregroundStyle(MirsaPalette.textSecondary)
            Button { setPage(page + 1) } label: { Image(systemName: "chevron.right") }.disabled(page >= pageCount - 1)
            TextField("0x0", text: $jumpText)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .font(.system(.caption, design: .monospaced)).frame(maxWidth: 90).textFieldStyle(.roundedBorder)
            Button(MirsaTr.ft("Go")) { jump() }
            Spacer()
            Text(ByteCountFormatter.string(fromByteCount: Int64(fileSize), countStyle: .file))
                .font(.caption).foregroundStyle(MirsaPalette.textSecondary)
        }.padding(.horizontal, 8).padding(.vertical, 4)
    }

    private var editBar: some View {
        HStack {
            Text(selected.map { String(format: "0x%X", $0) } ?? MirsaTr.ft("Tap a byte"))
                .font(.system(.footnote, design: .monospaced))
            TextField("hex", text: $input).textInputAutocapitalization(.characters).autocorrectionDisabled()
                .font(.system(.body, design: .monospaced)).frame(maxWidth: 140).textFieldStyle(.roundedBorder)
            Button(MirsaTr.ft("Set")) { apply() }.disabled(selected == nil)
            if !edits.isEmpty {
                Text(MirsaTr.ft("%d edited", edits.count)).font(.caption).foregroundStyle(.orange)
            }
        }.padding(8)
    }

    private func byte(at idx: Int) -> UInt8 {
        if let v = edits[idx] { return v }
        let local = idx - pageStart
        guard local >= 0, local < pageData.count else { return 0 }
        return pageData[local]
    }

    /// Changes the page and loads it right away, so the bytes shown always
    /// belong to the page number on screen.
    private func setPage(_ p: Int) {
        guard p >= 0, p < pageCount, p != page else { return }
        page = p
        loadPage()
    }

    private func rowView(_ row: Int) -> some View {
        let start = pageStart + row * perRow
        return HStack(alignment: .top, spacing: 8) {
            Text(String(format: "%08X", start)).foregroundStyle(MirsaPalette.textSecondary)
            HStack(spacing: 4) {
                ForEach(0..<perRow, id: \.self) { i in
                    let idx = start + i
                    if idx < pageStart + pageData.count {
                        Text(String(format: "%02X", byte(at: idx)))
                            .padding(.horizontal, 1)
                            .background(cellColor(idx))
                            .onTapGesture { selected = idx; input = String(format: "%02X", byte(at: idx)) }
                    } else { Text("  ") }
                }
            }
            Text(asciiRow(start))
        }.font(.system(size: 11, design: .monospaced))
    }

    private func asciiRow(_ start: Int) -> String {
        var s = ""
        for i in 0..<perRow {
            let idx = start + i
            guard idx < pageStart + pageData.count else { break }
            let b = byte(at: idx)
            s.append(b >= 32 && b < 127 ? Character(UnicodeScalar(b)) : ".")
        }
        return s
    }

    private func cellColor(_ idx: Int) -> Color {
        if idx == selected { return Color.accentColor.opacity(0.4) }
        return edits[idx] != nil ? Color.orange.opacity(0.3) : Color.clear
    }

    private func loadInfo() {
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            fileSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
            loadPage()
        } catch { message = String(describing: error) }
    }

    private func loadPage() {
        do {
            let h = try FileHandle(forReadingFrom: url)
            defer { try? h.close() }
            try h.seek(toOffset: UInt64(pageStart))
            pageData = try h.read(upToCount: pageSize) ?? Data()
        } catch { message = String(describing: error) }
    }

    private func apply() {
        guard let i = selected else { return }
        let clean = input.filter { $0.isHexDigit }
        guard !clean.isEmpty, clean.count % 2 == 0, clean.count <= 2 * 64 else {
            message = MirsaTr.ft("Enter 1-64 bytes as hex."); return
        }
        var out: [UInt8] = []
        var it = clean.makeIterator()
        while let a = it.next(), let b = it.next() { out.append(UInt8(String([a, b]), radix: 16)!) }
        guard i + out.count <= fileSize else { message = MirsaTr.ft("Past the end of the file."); return }
        for (k, v) in out.enumerated() { edits[i + k] = v }
        message = nil
    }

    private func jump() {
        let t = jumpText.trimmingCharacters(in: .whitespaces)
        let off: Int?
        if t.lowercased().hasPrefix("0x") { off = Int(t.dropFirst(2), radix: 16) }
        else if t.contains(where: { ("a"..."f").contains($0) || ("A"..."F").contains($0) }) { off = Int(t, radix: 16) }
        else { off = Int(t) }
        guard let off, off >= 0, off < fileSize else { message = MirsaTr.ft("Offset out of range."); return }
        message = nil
        selected = off
        setPage(off / pageSize)
        if off >= pageStart && off < pageStart + pageData.count { input = String(format: "%02X", byte(at: off)) }
    }

    private func needle() -> [UInt8]? {
        let spaced = query.replacingOccurrences(of: " ", with: "")
        if !spaced.isEmpty, spaced.allSatisfy({ $0.isHexDigit }), spaced.count % 2 == 0 {
            var out: [UInt8] = []
            var it = spaced.makeIterator()
            while let a = it.next(), let b = it.next() { out.append(UInt8(String([a, b]), radix: 16)!) }
            return out.isEmpty ? nil : out
        }
        return query.isEmpty ? nil : Array(query.utf8)
    }

    private func runSearch() {
        searchTask?.cancel()
        guard let n = needle() else { return }
        searching = true; results = []; resultIndex = 0
        let url = self.url
        searchTask = Task.detached {
            var found: [Int] = []
            do {
                let h = try FileHandle(forReadingFrom: url)
                defer { try? h.close() }
                let chunkSize = 1 << 20
                var carry = Data()
                var base = 0
                while !Task.isCancelled {
                    guard let chunk = try h.read(upToCount: chunkSize), !chunk.isEmpty else { break }
                    let buf = carry + chunk
                    let arr = [UInt8](buf)
                    if arr.count >= n.count {
                        var i = 0
                        while i <= arr.count - n.count {
                            if arr[i] == n[0] && Array(arr[i..<(i + n.count)]) == n {
                                found.append(base + i)
                                if found.count >= 500 { break }
                            }
                            i += 1
                        }
                    }
                    if found.count >= 500 { break }
                    // Keep the tail so a match split across chunks is found.
                    let keep = min(n.count - 1, arr.count)
                    carry = Data(arr.suffix(keep))
                    base += arr.count - keep
                }
            } catch { }
            let cancelled = Task.isCancelled
            await MainActor.run {
                // Capture the detached task's cancellation before hopping:
                // Task.isCancelled inside this closure would read the
                // MainActor hop's task instead.
                if !cancelled {
                    results = found; resultIndex = 0; searching = false
                    if let f = found.first { goTo(f) }
                    else { message = MirsaTr.ft("Not found.") }
                }
            }
        }
    }

    private func nextResult() {
        guard !results.isEmpty else { return }
        resultIndex = (resultIndex + 1) % results.count
        goTo(results[resultIndex])
    }

    private func goTo(_ off: Int) {
        message = nil
        selected = off
        setPage(off / pageSize)
        if off >= pageStart && off < pageStart + pageData.count { input = String(format: "%02X", byte(at: off)) }
    }

    private func saveCopy() {
        guard !edits.isEmpty else { return }
        saving = true; message = nil
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        let copyName = ext.isEmpty ? "\(stem) edited" : "\(stem) edited.\(ext)"
        let edits = self.edits
        let url = self.url
        Task {
            do {
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(copyName)
                if FileManager.default.fileExists(atPath: tmp.path) { try FileManager.default.removeItem(at: tmp) }
                guard FileManager.default.createFile(atPath: tmp.path, contents: nil) else {
                    throw BundleFileError.conflict("cannot create copy")
                }
                let input = try FileHandle(forReadingFrom: url)
                defer { try? input.close() }
                let output = try FileHandle(forWritingTo: tmp)
                defer { try? output.close() }
                var offset = 0
                while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
                    var bytes = [UInt8](chunk)
                    for i in 0..<bytes.count {
                        if let v = edits[offset + i] { bytes[i] = v }
                    }
                    try output.write(contentsOf: bytes)
                    offset += chunk.count
                }
                try await onSaveCopy(tmp)
                try? FileManager.default.removeItem(at: tmp)
                saving = false
                onSaved()
                dismiss()
            } catch {
                saving = false
                message = String(describing: error)
            }
        }
    }
}
