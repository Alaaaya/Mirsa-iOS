import SwiftUI
import AVKit

/// Image cache keyed by preview id, not by URL: preview URLs are signed and rotate on every
/// list refresh, so a URL-keyed cache would miss every time. The id is stable per preview.
final class ToolsStorePreviewImageCache: @unchecked Sendable {
    static let shared = ToolsStorePreviewImageCache()
    private let memory: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 200
        c.totalCostLimit = 64 * 1024 * 1024
        return c
    }()
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 30
        c.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: c)
    }()
    private let maxBytes = 20 * 1024 * 1024

    private func key(_ id: String, _ maxPixel: CGFloat) -> NSString { "\(id)|\(Int(maxPixel))" as NSString }

    func cached(id: String, maxPixel: CGFloat) -> UIImage? { memory.object(forKey: key(id, maxPixel)) }

    /// Downloads (if needed) and downsamples. A failure returns nil and never throws: one broken
    /// preview must not break the gallery or the viewer.
    func load(id: String, url: URL, maxPixel: CGFloat) async -> UIImage? {
        if let hit = cached(id: id, maxPixel: maxPixel) { return hit }
        guard let scheme = url.scheme?.lowercased(), ["https", "http", "file"].contains(scheme) else { return nil }
        let data: Data
        do {
            let (bytes, response) = try await session.data(from: url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
            data = bytes
        } catch { return nil }
        guard !data.isEmpty, data.count <= maxBytes, !Task.isCancelled else { return nil }
        let image = await Task.detached(priority: .utility) {
            MirsaThumbnailCache.image(data, key: id, maxPixel: maxPixel)
        }.value
        if let image, let cg = image.cgImage {
            memory.setObject(image, forKey: key(id, maxPixel), cost: cg.bytesPerRow * cg.height)
        }
        return image
    }
}

/// Progressive remote preview image: placeholder while loading, cached image when ready.
/// A failed load shows a small placeholder icon and never breaks the gallery or the viewer.
struct ToolsStorePreviewImage: View {
    let media: ToolsStorePreviewMedia
    let maxPixel: CGFloat
    var contentMode: ContentMode = .fill
    @State private var loaded: (id: String, image: UIImage)?
    @State private var failed = false

    private var url: URL? { media.stillURL ?? media.mediaURL }
    private var image: UIImage? {
        if let loaded, loaded.id == media.id { return loaded.image }
        return ToolsStorePreviewImageCache.shared.cached(id: media.id, maxPixel: maxPixel)
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else if failed {
                Image(systemName: "photo").font(.title2).foregroundStyle(MirsaPalette.textSecondary)
            } else {
                ProgressView()
            }
        }
        .task(id: media.id) {
            failed = false
            guard let url, image == nil else { return }
            if let fetched = await ToolsStorePreviewImageCache.shared.load(id: media.id, url: url, maxPixel: maxPixel),
               !Task.isCancelled {
                loaded = (media.id, fetched)
            } else if !Task.isCancelled {
                failed = true
            }
        }
    }
}

/// Fullscreen video with system controls. Plays only while its page is current, so two
/// neighbouring videos never play at the same time.
private struct ToolsStoreFullscreenVideo: View {
    let url: URL
    let active: Bool
    @State private var player: AVPlayer?

    var body: some View {
        Group {
            if let player {
                VideoPlayer(player: player)
            } else {
                ProgressView().tint(.white)
            }
        }
        .onAppear {
            if player == nil { player = AVPlayer(url: url) }
            if active { player?.play() }
        }
        .onDisappear { player?.pause() }
        .onChange(of: active) { _, on in
            if on { player?.play() } else { player?.pause() }
        }
    }
}

/// Fullscreen preview viewer: swipe between previews, pinch + double-tap to zoom images,
/// swipe down to close. Videos play with controls. Opens at the tapped gallery page.
struct ToolsStoreFullscreenViewer: View {
    let items: [ToolsStorePreviewMedia]
    @State var page: Int
    @Environment(\.dismiss) private var dismiss
    @State private var zoom: CGFloat = 1
    @State private var zoomBase: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var panBase: CGSize = .zero
    @State private var dragOffset: CGFloat = 0
    @State private var pinching = false

    init(items: [ToolsStorePreviewMedia], start: Int) {
        self.items = items
        _page = State(initialValue: min(max(start, 0), max(items.count - 1, 0)))
    }

    private var current: ToolsStorePreviewMedia? {
        guard items.indices.contains(page) else { return nil }
        return items[page]
    }
    private var currentIsVideo: Bool { current?.isVideo == true }
    private var dismissProgress: CGFloat { min(0.75, max(0, dragOffset) / 400) }

    private var counterText: String {
        var text = "\(page + 1) / \(items.count)"
        if let d = current?.durationText { text += " · " + d }
        return text
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                Color.black.opacity(1 - dismissProgress).ignoresSafeArea()
                ZStack(alignment: .top) {
                    TabView(selection: $page) {
                        ForEach(items.indices, id: \.self) { i in
                            let m = items[i]
                            ZStack {
                                if m.isVideo, let v = m.mediaURL {
                                    ToolsStoreFullscreenVideo(url: v, active: page == i)
                                } else {
                                    ToolsStorePreviewImage(media: m, maxPixel: 1600, contentMode: .fit)
                                        .scaleEffect(zoom)
                                        .offset(pan)
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.black)
                            .tag(i)
                            .accessibilityLabel((m.isVideo ? ToolsStoreText.video : ToolsStoreText.photo)
                                + " \(i + 1) / \(items.count)")
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                    .ignoresSafeArea()
                    .disabled(zoom > 1)
                    topBar
                }
                .offset(y: dragOffset)
            }
            .environment(\.layoutDirection, .leftToRight)
            .simultaneousGesture(magnification)
            .simultaneousGesture(doubleTap)
            .simultaneousGesture(dismissDrag(geo.size))
            .onChange(of: page) { _, _ in resetZoom() }
            .accessibilityAction(.escape) { dismiss() }
            .accessibilityIdentifier("tools-store-fullscreen-viewer")
        }
    }

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 44, height: 44).background(.white.opacity(0.18), in: Circle())
            }
            .accessibilityLabel(ToolsStoreText.close)
            Spacer()
            Text(counterText).font(.subheadline.monospacedDigit()).foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(.white.opacity(0.15), in: Capsule())
        }
        .padding(16)
    }

    private var magnification: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                guard !currentIsVideo else { return }
                pinching = true
                zoom = min(4, max(1, zoomBase * value))
            }
            .onEnded { _ in
                pinching = false
                zoomBase = zoom
                if zoom <= 1.01 {
                    withAnimation(.easeOut(duration: 0.2)) { zoom = 1; zoomBase = 1; pan = .zero; panBase = .zero }
                }
            }
    }

    private var doubleTap: some Gesture {
        TapGesture(count: 2)
            .onEnded {
                guard !currentIsVideo else { return }
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                    if zoom > 1 { zoom = 1; pan = .zero; panBase = .zero } else { zoom = 2.5 }
                    zoomBase = zoom
                }
            }
    }

    /// Pan while zoomed; swipe down to close otherwise (only when the drag is mostly vertical,
    /// so horizontal paging keeps working).
    private func dismissDrag(_ size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                guard !pinching else { return }
                if zoom > 1 {
                    let limitX = size.width * (zoom - 1) / 2 + 60
                    let limitY = size.height * (zoom - 1) / 2 + 60
                    let next = CGSize(width: panBase.width + value.translation.width,
                                      height: panBase.height + value.translation.height)
                    pan = CGSize(width: min(max(next.width, -limitX), limitX),
                                 height: min(max(next.height, -limitY), limitY))
                } else if abs(value.translation.height) > abs(value.translation.width) {
                    dragOffset = max(0, value.translation.height)
                }
            }
            .onEnded { value in
                guard !pinching else { return }
                if zoom > 1 { panBase = pan; return }
                if value.translation.height > 120 || value.predictedEndTranslation.height > 220 {
                    dismiss()
                } else {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { dragOffset = 0 }
                }
            }
    }

    private func resetZoom() {
        zoom = 1; zoomBase = 1; pan = .zero; panBase = .zero; dragOffset = 0
    }
}
