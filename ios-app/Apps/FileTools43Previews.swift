import SwiftUI
import UIKit
import AVKit
import ImageIO
import SVGWrapper
import AssetCatalogWrapper

struct FileTools43MediaView: View {
    let manager: BundleFileManager
    let entry: BundleEntry
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var dimensions = ""
    @State private var failure: String?
    var body: some View {
        VStack(spacing: 16) {
            if let failure { ContentUnavailableView(MirsaTr.ft("Preview unavailable"), systemImage: "exclamationmark.triangle", description: Text(failure)) }
            else if let image {
                ScrollView([.horizontal, .vertical]) {
                    Image(uiImage: image).resizable().scaledToFit().frame(width: min(image.size.width, 1400), height: min(image.size.height, 1400))
                }
                Text(dimensions).font(.caption.monospaced()).foregroundStyle(MirsaPalette.textSecondary)
            } else if let player {
                VideoPlayer(player: player).frame(minHeight: 200)
            } else { ProgressView() }
        }
        .navigationTitle(entry.name)
        .task { await load() }
        .onDisappear { player?.pause(); player?.replaceCurrentItem(with: nil); player = nil }
    }
    @MainActor
    private func load() async {
        do {
            // Resolve the staged path on the manager's owner; never share its
            // mutable overlay with the decode actor.
            let url = try manager.fileURL(of: entry.path)
            switch FileTools43PreviewKind.detect(entry.name) {
            case .image, .svg:
                let result = try await FileTools43MediaWorker().decode(url, svg: FileTools43PreviewKind.detect(entry.name) == .svg)
                try Task.checkCancellation()
                image = UIImage(cgImage: result.image)
                dimensions = result.dimensions
            case .audio, .video:
                guard entry.size <= 2 * 1024 * 1024 * 1024 else { throw FileTools43Safety.Failure(message: "Media exceeds the preview size limit.") }
                try Task.checkCancellation()
                player = AVPlayer(url: url)
            default: throw FileTools43Safety.Failure(message: "Unsupported preview format.")
            }
        } catch is CancellationError {
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
}

private struct FileTools43MediaSnapshot: Sendable {
    let image: CGImage
    let dimensions: String
}
private actor FileTools43MediaWorker {
    func decode(_ url: URL, svg: Bool) throws -> FileTools43MediaSnapshot {
        try Task.checkCancellation()
        let data = try BundleFileManager.readLimited(url, svg ? 4 * 1024 * 1024 : 64 * 1024 * 1024)
        try Task.checkCancellation()
        let cg: CGImage
        let dimensions: String
        if svg {
            try FileTools43Safety.validateSVG(data)
            let document = SVGDocument(data: data)
            let size = document.canvasSize
            guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0, size.width <= 1_000_000, size.height <= 1_000_000 else {
                throw FileTools43Safety.Failure(message: "SVG has no supported canvas.")
            }
            let factor = min(1, 2800 / max(size.width, size.height))
            guard let rendered = document.cgImage(withSize: CGSize(width: max(1, size.width * factor), height: max(1, size.height * factor))) else {
                throw FileTools43Safety.Failure(message: "SVG rendering is unavailable on this system.")
            }
            cg = rendered
            dimensions = "\(Int(size.width)) × \(Int(size.height))"
        } else {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
                  let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
                  let rendered = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 2800,
                    kCGImageSourceCreateThumbnailWithTransform: true
                  ] as CFDictionary) else { throw FileTools43Safety.Failure(message: "The system cannot decode this image.") }
            cg = rendered
            dimensions = "\(width.intValue) × \(height.intValue) px"
        }
        try Task.checkCancellation()
        guard let owned = FileTools43ImageEncoding.bitmap(cg, maxPixel: 2800) else {
            throw FileTools43Safety.Failure(message: "The system cannot render this preview.")
        }
        try Task.checkCancellation()
        return FileTools43MediaSnapshot(image: owned, dimensions: dimensions)
    }
}

struct FileTools43Share: UIViewControllerRepresentable {
    let urls: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private enum FileTools43CatalogImage {
    static func decode(_ rendition: Rendition) -> CGImage? {
        let size = rendition.cuiRend.unslicedSize()
        guard size.width.isFinite, size.height.isFinite,
              size.width >= 0, size.height >= 0,
              size.width <= 16384, size.height <= 16384,
              size.width * size.height <= 64_000_000,
              let cg = image(rendition),
              cg.width > 0, cg.height > 0, cg.width <= 16384, cg.height <= 16384,
              cg.width <= 64_000_000 / cg.height else { return nil }
        return cg
    }
    private static func image(_ rendition: Rendition) -> CGImage? {
        // The wrapper's PDF fallback consults UIScreen.main. Supply a fixed
        // catalog-space scale here instead, keeping UIKit off this actor.
        if let image = rendition.cuiRend.uncroppedImage()?.takeUnretainedValue() { return image }
        switch rendition.type {
        case .pdf:
            return rendition.cuiRend.createImageFromPDFRendition(withScale: 1)?.takeUnretainedValue()
        case .svg:
            guard let reference = rendition.cuiRend.svgDocument() else { return nil }
            let document = SVGDocument(doc: reference)
            document.destroyUponDeinitialization = false
            let size = document.canvasSize
            guard size.width.isFinite, size.height.isFinite,
                  size.width > 0, size.height > 0,
                  size.width <= 16384, size.height <= 16384,
                  size.width * size.height <= 64_000_000 else { return nil }
            return document.cgImage()
        default: return nil
        }
    }
}

// Native catalog/rendition objects never leave this actor. The UI receives only
// value metadata and independent immutable bitmap images, never borrowed pointers.
private struct FileTools43RenditionSnapshot: Identifiable, Sendable {
    let id: Int
    let name: String
    let scale: String
}
private struct FileTools43ExportSnapshot: Sendable {
    let directory: URL
    let urls: [URL]
    let unsupported: Int
    let count: Int
}
// CGImage is an immutable, SDK-Sendable Core Graphics value. Drawing into a
// fresh bitmap forces decode here and detaches the returned pixels from CoreUI.
private struct FileTools43ImageSnapshot: Sendable {
    let image: CGImage
    let width: Int
    let height: Int
}
private enum FileTools43ImageEncoding {
    static func bitmap(_ image: CGImage, maxPixel: Int) -> CGImage? {
        let ratio = min(1, Double(maxPixel) / Double(max(image.width, image.height)))
        let width = max(1, Int(Double(image.width) * ratio))
        let height = max(1, Int(Double(image.height) * ratio))
        guard let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
    static func png(_ image: CGImage) -> Data? {
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes as CFMutableData, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return bytes as Data
    }
}
private actor FileTools43CatalogWorker {
    private var catalog: CUICatalog?
    private var renditions: [Rendition] = []
    func load(_ url: URL) throws -> [FileTools43RenditionSnapshot] {
        try Task.checkCancellation()
        // Recheck the size off the UI executor immediately before loading.
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              ((attributes[.size] as? NSNumber)?.intValue ?? Int.max) <= 128 * 1024 * 1024 else {
            throw FileTools43Safety.Failure(message: "Catalog exceeds the 128 MB preview limit or is not a regular file.")
        }
        let (loaded, collection) = try AssetCatalogWrapper.shared.renditions(forCarArchive: url)
        try Task.checkCancellation()
        // Drop old pointers before dropping their owning catalog.
        renditions = []
        catalog = loaded
        renditions = collection.flatMap(\.renditions)
        return try renditions.enumerated().map { index, rendition in
            try Task.checkCancellation()
            return FileTools43RenditionSnapshot(id: index, name: rendition.name, scale: "\(rendition.cuiRend.scale())")
        }
    }
    func image(_ index: Int, maxPixel: Int) throws -> FileTools43ImageSnapshot? {
        try Task.checkCancellation()
        guard renditions.indices.contains(index) else { return nil }
        let snapshot: FileTools43ImageSnapshot? = autoreleasepool {
            guard let image = FileTools43CatalogImage.decode(renditions[index]),
                  let bitmap = FileTools43ImageEncoding.bitmap(image, maxPixel: maxPixel) else { return nil }
            return FileTools43ImageSnapshot(image: bitmap, width: image.width, height: image.height)
        }
        try Task.checkCancellation()
        return snapshot
    }
    func export(_ indices: [Int]) throws -> FileTools43ExportSnapshot {
        try Task.checkCancellation()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("filetools43-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        var completed = false
        defer { if !completed { try? FileManager.default.removeItem(at: root) } }
        let images = root.appendingPathComponent("Images", isDirectory: true)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: false)
        var outputs: [URL] = [], bytes = 0, unsupported = 0
        for index in indices {
            try Task.checkCancellation()
            guard renditions.indices.contains(index) else { throw FileTools43Safety.Failure(message: "Catalog entry is no longer available.") }
            let rendition = renditions[index]
            let encoded: Data? = autoreleasepool {
                guard let image = FileTools43CatalogImage.decode(rendition) else { return nil }
                return FileTools43ImageEncoding.png(image)
            }
            try Task.checkCancellation()
            guard let data = encoded else { unsupported += 1; continue }
            guard data.count <= 256 * 1024 * 1024 - bytes else {
                throw FileTools43Safety.Failure(message: "Export exceeds the 256 MB safety budget. Export individual images instead.")
            }
            bytes += data.count
            let url = images.appendingPathComponent(FileTools43Safety.exportName(rendition.name, index: index))
            try data.write(to: url, options: .atomic)
            outputs.append(url)
        }
        guard !outputs.isEmpty else { throw FileTools43Safety.Failure(message: "Image export is unavailable for these renditions on this system.") }
        let urls: [URL]
        if indices.count == 1 { urls = outputs }
        else {
            let zip = root.appendingPathComponent("Catalog-images.zip")
            try Task.checkCancellation()
            try BundleZipWriter.write(tree: images, rootName: "Images", to: zip)
            urls = [zip]
        }
        try Task.checkCancellation()
        completed = true
        return FileTools43ExportSnapshot(directory: root, urls: urls, unsupported: unsupported, count: outputs.count)
    }
}

struct FileTools43CatalogView: View {
    let manager: BundleFileManager
    let entry: BundleEntry
    @State private var worker = FileTools43CatalogWorker()
    @State private var renditions: [FileTools43RenditionSnapshot] = []
    @State private var failure: String?
    @State private var exported: [URL] = []
    @State private var exportDirectory: URL?
    @State private var share = false
    @State private var busy = false
    @State private var query = ""
    @State private var exportTask: Task<Void, Never>?
    @State private var exportID: UUID?
    private var filtered: [FileTools43RenditionSnapshot] {
        renditions.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
    }
    var body: some View {
        ScrollView {
            if let failure { Text(failure).foregroundStyle(.red).padding() }
            if busy { ProgressView().padding() }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140))], spacing: 16) {
                ForEach(filtered) { item in
                    NavigationLink {
                        FileTools43RenditionDetail(item: item, worker: worker, export: { export([item.id]) }, cancelExport: cancelExport)
                    } label: { FileTools43RenditionCell(item: item, worker: worker) }
                }
            }.padding()
        }
        .navigationTitle(entry.name)
        .searchable(text: $query)
        .toolbar { Button(MirsaTr.ft("Export all")) { export(renditions.map(\.id)) }.disabled(renditions.isEmpty || busy || share) }
        .sheet(isPresented: $share, onDismiss: cleanup) { FileTools43Share(urls: exported) }
        .task {
            guard renditions.isEmpty else { return }
            do {
                // Resolve overlay and guard symlinks on its owning UI executor.
                // The mutable manager itself is never sent to the worker.
                let url = try manager.fileURL(of: entry.path)
                let snapshots = try await worker.load(url)
                try Task.checkCancellation()
                renditions = snapshots
                if snapshots.isEmpty { failure = MirsaTr.ft("This system cannot expose catalog renditions. No images were exported.") }
            } catch is CancellationError {
            } catch { failure = error.localizedDescription }
        }
        .onDisappear { cancelExport() }
    }
    private func cleanup() {
        if let directory = exportDirectory {
            Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: directory) }
        }
        exported = []; exportDirectory = nil
    }
    private func cancelExport() {
        exportTask?.cancel(); exportTask = nil; exportID = nil; busy = false
        // Presented activity controllers may still be reading these files.
        if !share { cleanup() }
    }
    private func export(_ indices: [Int]) {
        guard !share, !busy else { return }
        cleanup(); busy = true; failure = nil
        let id = UUID()
        exportID = id
        exportTask = Task { @MainActor in
            defer { if exportID == id { busy = false; exportTask = nil; exportID = nil } }
            do {
                let result = try await worker.export(indices)
                guard !Task.isCancelled, exportID == id else {
                    let directory = result.directory
                    Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: directory) }
                    return
                }
                exportDirectory = result.directory
                exported = result.urls
                if result.unsupported > 0 { failure = "\(result.unsupported) catalog entries are not image-exportable on this system. The archive includes \(result.count) decoded images." }
                share = true
            } catch is CancellationError {
            } catch {
                if exportID == id { failure = error.localizedDescription }
            }
        }
    }
}

private struct FileTools43RenditionCell: View {
    let item: FileTools43RenditionSnapshot
    let worker: FileTools43CatalogWorker
    @State private var thumbnail: UIImage?
    var body: some View {
        VStack(spacing: 8) {
            if let thumbnail { Image(uiImage: thumbnail).resizable().scaledToFit().frame(height: 90) }
            else { Image(systemName: "photo").frame(height: 90).foregroundStyle(MirsaPalette.textSecondary) }
            Text(item.name).font(.caption).lineLimit(2)
            Text("@\(item.scale)x").font(.caption2).foregroundStyle(MirsaPalette.textSecondary)
        }
        .frame(maxWidth: .infinity).padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
        .task(id: item.id) {
            do {
                let snapshot = try await worker.image(item.id, maxPixel: 180)
                try Task.checkCancellation()
                thumbnail = snapshot.map { UIImage(cgImage: $0.image) }
            } catch {}
        }
    }
}
private struct FileTools43RenditionDetail: View {
    let item: FileTools43RenditionSnapshot
    let worker: FileTools43CatalogWorker
    let export: () -> Void
    let cancelExport: () -> Void
    @State private var image: UIImage?
    @State private var loading = true
    @State private var dimensions = ""
    var body: some View {
        VStack {
            if let image {
                ScrollView([.horizontal, .vertical]) { Image(uiImage: image) }
                Text("\(dimensions) · @\(item.scale)x")
                    .font(.caption.monospaced())
                Button(MirsaTr.ft("Export image"), action: export)
            } else if loading { ProgressView() }
            else {
                ContentUnavailableView(MirsaTr.ft("Preview unavailable"), systemImage: "photo", description: Text(MirsaTr.ft("This system cannot decode this rendition. The resource name is shown above.")))
            }
        }.navigationTitle(item.name)
        .task(id: item.id) {
            do {
                let snapshot = try await worker.image(item.id, maxPixel: 2800)
                try Task.checkCancellation()
                image = snapshot.map { UIImage(cgImage: $0.image) }
                dimensions = snapshot.map { "\($0.width) × \($0.height) px" } ?? ""
                loading = false
            } catch { if !Task.isCancelled { loading = false } }
        }
        .onDisappear(perform: cancelExport)
    }
}
