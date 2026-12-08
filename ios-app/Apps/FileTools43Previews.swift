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
                Text(dimensions).font(.caption.monospaced()).foregroundStyle(.secondary)
            } else if let player {
                VideoPlayer(player: player).frame(minHeight: 200)
            } else { ProgressView() }
        }
        .navigationTitle(entry.name)
        .task { load() }
        .onDisappear { player?.pause(); player?.replaceCurrentItem(with: nil); player = nil }
    }
    private func load() {
        do {
            // Resolve through the existing staged-file path and symlink guard.
            let url = try manager.fileURL(of: entry.path)
            switch FileTools43PreviewKind.detect(entry.name) {
            case .image:
                let data = try manager.readData(entry.path, limit: 64 * 1024 * 1024)
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
                      let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
                      let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceThumbnailMaxPixelSize: 2800,
                        kCGImageSourceCreateThumbnailWithTransform: true
                      ] as CFDictionary) else { throw FileTools43Safety.Failure(message: "The system cannot decode this image.") }
                image = UIImage(cgImage: cg)
                dimensions = "\(width.intValue) × \(height.intValue) px"
            case .svg:
                let data = try manager.readData(entry.path, limit: 4 * 1024 * 1024)
                try FileTools43Safety.validateSVG(data)
                let document = SVGDocument(data: data)
                let size = document.canvasSize
                guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0, size.width <= 1_000_000, size.height <= 1_000_000 else {
                    throw FileTools43Safety.Failure(message: "SVG has no supported canvas.")
                }
                let factor = min(1, 2800 / max(size.width, size.height))
                guard let cg = document.cgImage(withSize: CGSize(width: max(1, size.width * factor), height: max(1, size.height * factor))) else {
                    throw FileTools43Safety.Failure(message: "SVG rendering is unavailable on this system.")
                }
                image = UIImage(cgImage: cg)
                dimensions = "\(Int(size.width)) × \(Int(size.height))"
            case .audio, .video:
                guard entry.size <= 2 * 1024 * 1024 * 1024 else { throw FileTools43Safety.Failure(message: "Media exceeds the preview size limit.") }
                player = AVPlayer(url: url)
            default: throw FileTools43Safety.Failure(message: "Unsupported preview format.")
            }
        } catch { failure = error.localizedDescription }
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
              let cg = rendition._getImage(),
              cg.width > 0, cg.height > 0, cg.width <= 16384, cg.height <= 16384,
              cg.width <= 64_000_000 / cg.height else { return nil }
        return cg
    }
}

struct FileTools43CatalogView: View {
    let manager: BundleFileManager
    let entry: BundleEntry
    @State private var catalog: CUICatalog?
    @State private var renditions: [Rendition] = []
    @State private var failure: String?
    @State private var exported: [URL] = []
    @State private var exportDirectory: URL?
    @State private var share = false
    @State private var busy = false
    @State private var query = ""
    private var filtered: [Int] {
        renditions.indices.filter { query.isEmpty || renditions[$0].name.localizedCaseInsensitiveContains(query) }
    }
    var body: some View {
        ScrollView {
            if let failure { Text(failure).foregroundStyle(.red).padding() }
            if busy { ProgressView().padding() }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140))], spacing: 16) {
                ForEach(filtered, id: \.self) { index in
                    NavigationLink {
                        FileTools43RenditionDetail(rendition: renditions[index], export: { export([index]) })
                    } label: { FileTools43RenditionCell(rendition: renditions[index]) }
                }
            }.padding()
        }
        .navigationTitle(entry.name)
        .searchable(text: $query)
        .toolbar { Button(MirsaTr.ft("Export all")) { export(Array(renditions.indices)) }.disabled(renditions.isEmpty || busy) }
        .sheet(isPresented: $share, onDismiss: cleanup) { FileTools43Share(urls: exported) }
        .onAppear { if catalog == nil { load() } }
        .onDisappear { if !share { cleanup() } }
    }
    private func load() {
        do {
            let current = try manager.entry(entry.path)
            guard current.size <= 128 * 1024 * 1024 else { throw FileTools43Safety.Failure(message: "Catalog exceeds the 128 MB preview limit.") }
            let (catalog, collection) = try AssetCatalogWrapper.shared.renditions(forCarArchive: manager.fileURL(of: entry.path))
            self.catalog = catalog // Renditions retain native pointers into this catalog.
            renditions = collection.flatMap(\.renditions)
            if renditions.isEmpty { failure = MirsaTr.ft("This system cannot expose catalog renditions. No images were exported.") }
        } catch { failure = error.localizedDescription }
    }
    private func cleanup() {
        if let exportDirectory { try? FileManager.default.removeItem(at: exportDirectory) }
        exported = []; exportDirectory = nil
    }
    private func export(_ indices: [Int]) {
        cleanup(); busy = true; failure = nil
        do {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("filetools43-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            exportDirectory = root
            let images = root.appendingPathComponent("Images", isDirectory: true)
            try FileManager.default.createDirectory(at: images, withIntermediateDirectories: false)
            var outputs: [URL] = [], bytes = 0, unsupported = 0
            for index in indices {
                let rendition = renditions[index]
                let encoded: Data? = autoreleasepool {
                    guard let cg = FileTools43CatalogImage.decode(rendition) else { return nil }
                    return UIImage(cgImage: cg).pngData()
                }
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
            if indices.count == 1 { exported = outputs }
            else {
                let zip = root.appendingPathComponent("Catalog-images.zip")
                try BundleZipWriter.write(tree: images, rootName: "Images", to: zip)
                exported = [zip]
            }
            if unsupported > 0 { failure = "\(unsupported) catalog entries are not image-exportable on this system. The archive includes \(outputs.count) decoded images." }
            share = true
        } catch { failure = error.localizedDescription; cleanup() }
        busy = false
    }
}

private struct FileTools43RenditionCell: View {
    let rendition: Rendition
    @State private var thumbnail: UIImage?
    var body: some View {
        VStack(spacing: 8) {
            if let thumbnail { Image(uiImage: thumbnail).resizable().scaledToFit().frame(height: 90) }
            else { Image(systemName: "photo").frame(height: 90).foregroundStyle(.secondary) }
            Text(rendition.name).font(.caption).lineLimit(2)
            Text("@\(rendition.cuiRend.scale())x").font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity).padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
        .task {
            if let cg = FileTools43CatalogImage.decode(rendition), cg.width > 0, cg.height > 0 {
                let ratio = min(1, 180 / CGFloat(max(cg.width, cg.height)))
                let size = CGSize(width: CGFloat(cg.width) * ratio, height: CGFloat(cg.height) * ratio)
                thumbnail = UIGraphicsImageRenderer(size: size).image { _ in UIImage(cgImage: cg).draw(in: CGRect(origin: .zero, size: size)) }
            }
        }
    }
}
private struct FileTools43RenditionDetail: View {
    let rendition: Rendition
    let export: () -> Void
    @State private var image: UIImage?
    var body: some View {
        VStack {
            if let image {
                ScrollView([.horizontal, .vertical]) { Image(uiImage: image) }
                Text("\(Int(image.size.width)) × \(Int(image.size.height)) px · @\(rendition.cuiRend.scale())x")
                    .font(.caption.monospaced())
                Button(MirsaTr.ft("Export image"), action: export)
            } else {
                ContentUnavailableView(MirsaTr.ft("Preview unavailable"), systemImage: "photo", description: Text(MirsaTr.ft("This system cannot decode this rendition. The resource name is shown above.")))
            }
        }.navigationTitle(rendition.name)
        .task { if let cg = FileTools43CatalogImage.decode(rendition) { image = UIImage(cgImage: cg, scale: 1, orientation: .up) } }
    }
}
