import SwiftUI
import Compression
import UniformTypeIdentifiers
import ImageIO

/// Deliberately separate from AppsStore, DownloadsLibrary, Apple ID and container.
@MainActor
final class PersonalAppsLibrary: ObservableObject {
    static let shared = PersonalAppsLibrary()
    @Published private(set) var apps: [PersonalLibraryApp] = []
    @Published private(set) var loadError: String?
    let root: URL
    let mutationFence = PersonalProjectMutationFence.shared
    private let index: URL
    private var triedIcons = Set<UUID>()
    private let iconCache = NSCache<NSString, UIImage>()
    init() {
        root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MirsaPersonalApps", isDirectory: true)
        index = root.appendingPathComponent("library.json")
        do { try reloadFromDisk() }
        catch { loadError = error.localizedDescription }
        NotificationCenter.default.addObserver(forName: Notification.Name("MirsaStorageDeletedProjects"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in try? self?.reloadFromDisk() }
        }
    }
    /// Reads only after startup transaction recovery, also usable under the
    /// parent's exclusive lease after validated restore publication.
    func reloadFromDisk() throws {
        do {
            try PortableBackup43Ownership.shared.requireRecovered()
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete])
            var url = root
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try url.setResourceValues(values)
            let restored: [PersonalLibraryApp]
            if FileManager.default.fileExists(atPath: index.path) {
                restored = try JSONDecoder().decode([PersonalLibraryApp].self, from: Data(contentsOf: index))
            } else { restored = [] }
            guard Set(restored.map(\.id)).count == restored.count else { throw CocoaError(.fileReadCorruptFile) }
            try mutationFence.replaceSnapshot(Dictionary(uniqueKeysWithValues:
                restored.map { ($0.id, $0.projectPolicy) }))
            apps = restored
            iconCache.removeAllObjects(); iconStamps.removeAll(); triedIcons.removeAll()
            loadError = nil
        } catch {
            mutationFence.invalidateSnapshot()
            loadError = error.localizedDescription
            throw error
        }
    }
    func mutationTicket(for project: UUID) throws -> PersonalProjectMutationFence.Ticket {
        guard loadError == nil, apps.contains(where: { $0.id == project }) else {
            throw PersonalProjectMutationFence.AccessError.unavailable
        }
        return try mutationFence.ticket(for: project)
    }
    func beginMutation(for project: UUID, exclusive: Bool = false) throws -> PersonalProjectMutationFence.Lease {
        try mutationFence.begin(mutationTicket(for: project), exclusive: exclusive)
    }

    /// Policy is durable project metadata, independent from private/PIN hiding
    /// and signed-version history. Retain root ownership through publication.
    func setPolicy(_ policy: PersonalProjectPolicy, for project: UUID) throws {
        guard loadError == nil, let current = apps.first(where: { $0.id == project }) else {
            throw PersonalProjectMutationFence.AccessError.unavailable
        }
        guard current.projectPolicy != policy else { return }
        let ownership = PortableBackup43Ownership.shared
        let rootLease = try ownership.beginMutation()
        defer { ownership.endMutation(rootLease) }
        try PersonalProjectDraftWriter.flush(project: project)
        try mutationFence.setPolicy(policy, for: project) { accepted in
            var list = apps
            guard let position = list.firstIndex(where: { $0.id == project }) else {
                throw PersonalProjectMutationFence.AccessError.unavailable
            }
            list[position].projectPolicy = accepted
            try persist(list)
        }
    }

    func setLocked(_ value: Bool, for project: UUID) throws {
        guard var policy = apps.first(where: { $0.id == project })?.projectPolicy else {
            throw PersonalProjectMutationFence.AccessError.unavailable
        }
        policy.isLocked = value
        try setPolicy(policy, for: project)
    }
    func setArchived(_ value: Bool, for project: UUID) throws {
        guard var policy = apps.first(where: { $0.id == project })?.projectPolicy else {
            throw PersonalProjectMutationFence.AccessError.unavailable
        }
        policy.isArchived = value
        try setPolicy(policy, for: project)
    }

    func url(_ app: PersonalLibraryApp) -> URL { projectFile(app, name: app.filename) }
    func iconURL(_ app: PersonalLibraryApp) -> URL { projectFile(app, name: "icon-\(app.id.uuidString).png") }
    func draftURL(_ app: PersonalLibraryApp) -> URL { projectFile(app, name: "project-\(app.id.uuidString).json") }
    private func projectFile(_ app: PersonalLibraryApp, name: String) -> URL {
        // Existing installations keep their flat files until the explicit browse migration.
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        if let directory = try? PersonalProjectFolder.directory(documents: documents, id: app.id, create: false),
           FileManager.default.fileExists(atPath: directory.appendingPathComponent(app.filename).path) {
            let target = directory.appendingPathComponent(name)
            let legacy = root.appendingPathComponent(name)
            // Recover an interrupted migration without hiding legacy draft/icon files.
            if FileManager.default.fileExists(atPath: target.path) || !FileManager.default.fileExists(atPath: legacy.path) {
                return target
            }
            return legacy
        }
        return root.appendingPathComponent(name)
    }
    func browseDirectory(_ app: PersonalLibraryApp) throws -> URL {
        let projectLease = try beginMutation(for: app.id, exclusive: true)
        defer { mutationFence.end(projectLease) }
        let ownership = PortableBackup43Ownership.shared
        let mutation = try ownership.beginMutation()
        defer { ownership.endMutation(mutation) }

        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let directory = try PersonalProjectFolder.directory(documents: documents, id: app.id)
        // Inspect legacy names directly, even when an interrupted migration already moved the IPA.
        let files = [app.filename, app.filename + ".mirsa-original.sha256", "icon-\(app.id.uuidString).png", "project-\(app.id.uuidString).json"]
            .map { root.appendingPathComponent($0) }
        try PersonalProjectFolder.migrate(files: files, to: directory)
        return directory
    }

    private func persist(_ list: [PersonalLibraryApp]) throws {
        let ownership = PortableBackup43Ownership.shared
        let mutation = try ownership.beginMutation()
        defer { ownership.endMutation(mutation) }

        guard loadError == nil else { throw SideloadError.message(personalText("Personal library could not be opened. Unlock your device and reopen Mirsa.", "المكتبة ما انفتحت. افتح قفل الجهاز وافتح ميرسا من جديد.")) }
        try JSONEncoder().encode(list).write(to: index, options: [.atomic, .completeFileProtection])
        apps = list
    }

    #if DEBUG
    /// Seed the style host through the durable index and real mutation fence.
    /// An unregistered presentation model is correctly read-only in the editor.
    func registerStyleProjectFixture(_ app: PersonalLibraryApp) throws {
        guard MirsaUITestHarness.active,
              MirsaStyleShots.page == "certificate-parity-29" else { return }
        guard !apps.contains(where: { $0.id == app.id }) else { return }
        try persist(apps + [app])
        try reloadFromDisk()
    }
    #endif

    /// Stamps the last successful signing time, so the projects sort
    /// (newest/oldest) follows the last signing, not the import date.
    /// Called from the project detail when a signing produces a signed IPA.
    func markSigned(_ app: PersonalLibraryApp) {
        guard let projectLease = try? beginMutation(for: app.id) else { return }
        defer { mutationFence.end(projectLease) }
        var list = apps
        guard let i = list.firstIndex(where: { $0.id == app.id }) else { return }
        list[i].lastSignedAt = Date()
        try? persist(list)
    }
    func delete(_ app: PersonalLibraryApp) throws {
        let projectLease = try beginMutation(for: app.id, exclusive: true)
        defer { mutationFence.end(projectLease) }
        let ownership = PortableBackup43Ownership.shared
        let mutation = try ownership.beginMutation()
        defer { ownership.endMutation(mutation) }

        try persist(apps.filter { $0.id != app.id })
        let fm = FileManager.default
        for u in [url(app), RuntimeOriginalIPA.manifest(for: url(app)), iconURL(app), draftURL(app)] { try? fm.removeItem(at: u) }
        iconCache.removeObject(forKey: app.id.uuidString as NSString)
        try mutationFence.didDelete(projectLease)
    }

    /// Cached icon. Never decodes anything bigger than the 180px PNG we wrote ourselves.
    func icon(for app: PersonalLibraryApp) -> UIImage? {
        let key = app.id.uuidString as NSString
        let stamp = Self.stamp(url(app))
        if let hit = iconCache.object(forKey: key), iconStamps[app.id] == stamp { return hit }
        iconCache.removeObject(forKey: key)
        guard let image = UIImage(contentsOfFile: iconURL(app).path) else { return nil }
        iconCache.setObject(image, forKey: key); iconStamps[app.id] = stamp
        return image
    }
    private var iconStamps: [UUID: String] = [:]
    nonisolated static func stamp(_ u: URL) -> String {
        // URL resource values are cached per URL instance; query fresh filesystem attributes.
        let v = try? FileManager.default.attributesOfItem(atPath: u.path)
        let size = (v?[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (v?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(size)-\(modified)"
    }
    /// Legacy apps imported before icons were stored. Tried once per launch, bounded to 512 MB.
    func ensureIcon(for app: PersonalLibraryApp) async -> UIImage? {
        guard let projectLease = try? beginMutation(for: app.id) else { return icon(for: app) }
        defer { mutationFence.end(projectLease) }
        let ownership = PortableBackup43Ownership.shared
        guard let mutation = try? ownership.beginMutation() else { return nil }
        defer { ownership.endMutation(mutation) }

        let previous = icon(for: app)
        let revisionKey = "mirsa.icon.resolver2." + app.id.uuidString
        let sourceStamp = Self.stamp(url(app))
        if previous != nil && UserDefaults.standard.string(forKey: revisionKey) == sourceStamp { return previous }
        // Repair icons saved by the old broad AppIcon-prefix resolver as well as missing icons.
        guard !triedIcons.contains(app.id) else { return previous }
        triedIcons.insert(app.id)
        let source = url(app), target = iconURL(app)
        let ok: Bool = await Task.detached(priority: .utility) {
            let fm = FileManager.default
            guard let size = try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size <= 512 * 1024 * 1024 else { return false }
            let stage = fm.temporaryDirectory.appendingPathComponent("personal-icon-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: stage) }
            do {
                try fm.createDirectory(at: stage, withIntermediateDirectories: true)
                try IPAEditorService.run("extract", input: source, output: stage.appendingPathComponent("a"))
                let bundle = try IPAEditorService.app(in: stage.appendingPathComponent("a"))
                let info = try IPAEditorService.info(in: bundle)
                guard let png = Self.iconPNG(bundle: bundle, info: info) else { return false }
                try png.write(to: target, options: [.atomic, .completeFileProtection])
                return true
            } catch { return false }
        }.value
        if ok {
            iconCache.removeObject(forKey: app.id.uuidString as NSString)
            UserDefaults.standard.set(sourceStamp, forKey: revisionKey)
        }
        return ok ? icon(for: app) : previous
    }
    nonisolated static func iconPNG(bundle: URL, info: [String: Any]) -> Data? {
        var names: [String] = []
        func add(_ name: String) {
            guard !name.isEmpty, !name.hasPrefix("/"), !name.split(separator: "/").contains(".."),
                  !names.contains(name) else { return }
            names.append(name)
        }
        func collect(_ dict: [String: Any]?) {
            guard let primary = dict?["CFBundlePrimaryIcon"] as? [String: Any] else { return }
            (primary["CFBundleIconFiles"] as? [String])?.forEach(add)
            if let name = primary["CFBundleIconName"] as? String { add(name) }
        }
        collect(info["CFBundleIcons"] as? [String: Any])
        collect(info["CFBundleIcons~iphone"] as? [String: Any])
        (info["CFBundleIconFiles"] as? [String])?.forEach(add)
        if let name = info["CFBundleIconFile"] as? String { add(name) }
        if let name = info["CFBundleIconName"] as? String { add(name) }
        collect(info["CFBundleIcons~ipad"] as? [String: Any])
        // Only read actual bounded PNGs. Never load a foreign Bundle or Assets.car into UIKit.
        // Prefer declared primary files over alternate/dark or generic fallback icons.
        add("AppIcon"); add("DefaultIcon"); add("Icon")
        let root = bundle.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        func containedPNG(_ file: URL) -> Int? {
            guard file.pathExtension.lowercased() == "png",
                  file.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root),
                  let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, size > 0, size <= 2 * 1024 * 1024 else { return nil }
            return size
        }
        let fm = FileManager.default
        var dirCache: [URL: [URL]] = [:]
        for name in names.prefix(32) {
            let path = bundle.appendingPathComponent(name)
            let stem = path.deletingPathExtension().lastPathComponent
            let parent = path.deletingLastPathComponent()
            let parentPath = parent.resolvingSymlinksInPath().standardizedFileURL.path
            guard parentPath + "/" == root || parentPath.hasPrefix(root) else { continue }
            let files: [URL]
            if let cached = dirCache[parent] {
                files = cached
            } else {
                let listed = (try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)) ?? []
                dirCache[parent] = listed
                files = listed
            }
            let candidates = files.compactMap { file -> (URL, Int)? in
                let candidate = file.deletingPathExtension().lastPathComponent
                // Exact name or scale/device variant, NOT AppIconGrey when primary is AppIcon.
                guard candidate == stem || candidate.hasPrefix(stem + "@") || candidate.hasPrefix(stem + "~") ||
                    (stem == "AppIcon" && candidate.hasPrefix("AppIcon") && candidate.dropFirst(7).first?.isNumber == true),
                      let size = containedPNG(file) else { return nil }
                return (file, size)
            }.sorted { $0.1 == $1.1 ? $0.0.path < $1.0.path : $0.1 > $1.1 }
            for (file, _) in candidates.prefix(32) {
                if let data = try? Data(contentsOf: file), let png = validatedIconPNG(data) { return png }
            }
        }
        return nil
    }

    /// Converts Xcode's CgBI PNG (raw deflate, BGRA premultiplied) to a normal 180px PNG. Pure Compression/CoreGraphics/ImageIO.
    nonisolated static func cgbiIconPNG(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count >= 33, bytes.count <= 2 * 1024 * 1024 else { return nil }
        func be(_ o: Int) -> Int { bytes[o..<(o + 4)].reduce(0) { ($0 << 8) | Int($1) } }
        var offset = 8, width = 0, height = 0, idat = [UInt8](), ok = false
        while offset <= bytes.count - 12 {
            let length = be(offset)
            guard length >= 0, length <= bytes.count - offset - 12 else { return nil }
            let kind = String(decoding: bytes[(offset + 4)..<(offset + 8)], as: UTF8.self)
            let body = offset + 8
            if kind == "IHDR" {
                guard length == 13 else { return nil }
                width = be(body); height = be(body + 4)
                // only 8-bit RGBA, non-interlaced (what Xcode emits)
                guard bytes[body + 8] == 8, bytes[body + 9] == 6, bytes[body + 12] == 0 else { return nil }
            } else if kind == "IDAT" { idat += bytes[body..<(body + length)] }
            else if kind == "IEND" { ok = true; break }
            offset += length + 12
        }
        guard ok, width > 0, height > 0, width <= 4096, height <= 4096, !idat.isEmpty else { return nil }
        let stride = width * 4, rawSize = height * (stride + 1)
        var raw = [UInt8](repeating: 0, count: rawSize)
        let got = idat.withUnsafeBufferPointer { src in raw.withUnsafeMutableBufferPointer { dst in
            compression_decode_buffer(dst.baseAddress!, rawSize, src.baseAddress!, idat.count, nil, COMPRESSION_ZLIB) } }
        guard got == rawSize else { return nil }
        var pix = [UInt8](repeating: 0, count: stride * height)
        for y in 0..<height {
            let f = raw[y * (stride + 1)]
            let rs = y * (stride + 1) + 1
            for x in 0..<stride {
                let a = x >= 4 ? Int(pix[y * stride + x - 4]) : 0
                let b = y > 0 ? Int(pix[(y - 1) * stride + x]) : 0
                let c = (x >= 4 && y > 0) ? Int(pix[(y - 1) * stride + x - 4]) : 0
                let r = Int(raw[rs + x])
                let v: Int
                switch f {
                case 0: v = r
                case 1: v = r + a
                case 2: v = r + b
                case 3: v = r + (a + b) / 2
                case 4:
                    let pp = a + b - c, pa = abs(pp - a), pb = abs(pp - b), pc = abs(pp - c)
                    v = r + ((pa <= pb && pa <= pc) ? a : (pb <= pc ? b : c))
                default: return nil
                }
                pix[y * stride + x] = UInt8(truncatingIfNeeded: v)
            }
        }
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let provider = CGDataProvider(data: Data(pix) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider,
                                  decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        let side = min(180, max(width, height))
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let out = ctx.makeImage() else { return nil }
        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, out, nil)
        return CGImageDestinationFinalize(dest) ? output as Data : nil
    }

    /// ImageIO only, safe to call from the import worker. No UIKit/Bundle asset lookups.
    nonisolated static func validatedIconPNG(_ data: Data) -> Data? {
        let signature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        guard data.count >= 33, data.count <= 2 * 1024 * 1024,
              Array(data.prefix(8)) == signature else { return nil }
        // Apple's crushed (CgBI) PNG is converted by cgbiIconPNG with ImageIO/CoreGraphics only, never UIKit.
        var offset = 8
        var sawHeader = false
        while offset <= data.count - 12 {
            let length = data[offset..<(offset + 4)].reduce(0) { ($0 << 8) | Int($1) }
            guard length <= data.count - offset - 12 else { return nil }
            let kind = Array(data[(offset + 4)..<(offset + 8)])
            if kind == Array("CgBI".utf8) { return cgbiIconPNG(data) }
            if !sawHeader {
                guard kind == Array("IHDR".utf8), length == 13 else { return nil }
                sawHeader = true
            }
            offset += length + 12
            if kind == Array("IEND".utf8) { break }
        }
        guard sawHeader, offset == data.count,
              let source = CGImageSourceCreateWithData(data as CFData,
                [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.intValue > 0, height.intValue > 0,
              width.intValue <= 4096, height.intValue <= 4096,
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 180,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, thumbnail, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    nonisolated static func cleanImportName(_ raw: String) -> String? {
        ProjectDisplayFormat.cleanImportName(raw)
    }

    func add(_ input: URL, signed: Bool, onAdded: ((PersonalLibraryApp) -> Void)? = nil) async throws {
        let ownership = PortableBackup43Ownership.shared
        let mutation = try ownership.beginMutation()
        defer { ownership.endMutation(mutation) }

        // Never overwrite an unreadable index with a partial library.
        guard loadError == nil else { throw SideloadError.message("Personal library could not be opened. Unlock your device and reopen Mirsa.") }
        let destination = root
        let app = try await Task.detached(priority: .userInitiated) {
            let access = input.startAccessingSecurityScopedResource()
            defer { if access { input.stopAccessingSecurityScopedResource() } }
            let fm = FileManager.default
            let size = try input.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard size.isRegularFile == true, let bytes = size.fileSize, bytes > 0 else {
                throw SideloadError.message(personalText("Choose a valid IPA file.", "اختار ملف IPA صحيح."))
            }
            guard Int64(bytes) <= PersonalIPAURL.maximumBytes else {
                throw SideloadError.message(personalText("The file is larger than 4 GB.", "الملف أكبر من 4 غيغا."))
            }
            try PersonalIPAURL.ensureRoom(for: Int64(bytes))
            let stage = fm.temporaryDirectory.appendingPathComponent("personal-library-\(UUID().uuidString)")
            try fm.createDirectory(at: stage, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete])
            defer { try? fm.removeItem(at: stage) }
            let snapshot = stage.appendingPathComponent("Input.ipa")
            try fm.copyItem(at: input, to: snapshot)
            let extracted = stage.appendingPathComponent("archive")
            defer { try? IPAEditorService.run("release_archive_reuse", input: extracted) }
            try IPAEditorService.extractWorkspace(input: snapshot, output: extracted)
            let bundle = try IPAEditorService.app(in: extracted)
            let info = try IPAEditorService.info(in: bundle)
            guard let bundleID = info["CFBundleIdentifier"] as? String, IPAEditorService.validBundleID(bundleID) else {
                throw SideloadError.message("IPA has no valid bundle identifier.")
            }
            let item = PersonalLibraryApp(id: UUID(),
                name: info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? bundleID,
                bundleID: bundleID, version: info["CFBundleShortVersionString"] as? String ?? "—",
                signed: signed, date: Date(), originalFileName: Self.cleanImportName(input.lastPathComponent))
            let target = destination.appendingPathComponent(item.filename)
            try fm.copyItem(at: snapshot, to: target)
            do {
                try fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: target.path)
                try RuntimeOriginalIPA.pin(target)
            }
            catch { try? fm.removeItem(at: target); throw error }
            // Icon is best effort; a missing icon never blocks the import.
            if let png = Self.iconPNG(bundle: bundle, info: info) {
                try? png.write(to: destination.appendingPathComponent("icon-\(item.id.uuidString).png"),
                               options: [.atomic, .completeFileProtection])
            }
            return item
        }.value
        do {
            try mutationFence.register(app.id, policy: app.projectPolicy) {
                try persist([app] + apps)
            }
        }
        catch {
            try? FileManager.default.removeItem(at: url(app))
            try? FileManager.default.removeItem(at: RuntimeOriginalIPA.manifest(for: url(app)))
            try? FileManager.default.removeItem(at: iconURL(app))
            throw error
        }
        MirsaVersionArchive.shared.archive(url(app), bundleID: app.bundleID, name: app.name, version: app.version, signed: app.signed)
        onAdded?(app)
    }
}

private struct PersonalAppIcon: View {
    let app: PersonalLibraryApp
    @ObservedObject var library: PersonalAppsLibrary
    @State private var image: UIImage?
    @ObservedObject private var progressState = MirsaOperationProgress.shared
    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Text(String(app.name.prefix(1)).uppercased())
                    .font(MirsaFont.sheetTitle).foregroundStyle(MirsaPalette.textPrimary.opacity(0.8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(MirsaPalette.textPrimary.opacity(0.08))
            }
        }
        .frame(width: 56, height: 56)
        .overlay {
            if let e = progressState.entry(for: app.id.uuidString) {
                ZStack {
                    Color.black.opacity(0.45)
                    MirsaLiquidProgress(value: e.fraction, diameter: 48)
                }.accessibilityElement(children: .ignore)
                 .accessibilityLabel(app.name + ", " + personalText("Signing", "جاري التوقيع") + (e.fraction.map { " \(Int($0 * 100))%" } ?? ""))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(MirsaPalette.textPrimary.opacity(0.14), lineWidth: 1))
        .task(id: app.id) {
            image = library.icon(for: app)
            if let refreshed = await library.ensureIcon(for: app) { image = refreshed }
        }
    }
}

struct PersonalAppsHub: View {
    /// The store is injectable so tests can isolate from the (unsigned-simulator) keychain; production uses .shared and stays fail-closed.
    init(hiddenStore: HiddenAppsStore = .shared) { _hiddenStore = ObservedObject(wrappedValue: hiddenStore) }
    @StateObject private var library = PersonalAppsLibrary.shared
    @State private var importing = false
    @State private var importingURL = false
    @State private var showBrowser = false
    @State private var busy = false
    @State private var message: String?
    @State private var detail: PersonalLibraryApp?
    @State private var showCertificates = false
    @State private var showSignedApps = false
    // Patch #66 — signing settings sheet (compression, auto-install,
    // filename template), opened from the gear button in the header.
    @State private var showSigningSettings = false
    @State private var sharing: PersonalLibraryApp?
    @State private var deleting: PersonalLibraryApp?
    /// Bulk delete: apps selected in grid mode, confirmed in one dialog that
    /// reuses the single-delete path (`library.delete`) per app.
    @State private var deletingMany: [PersonalLibraryApp]?
    // Patch #68 — list-mode selection: native swipe actions + a selection
    // bar (Select all / Delete selected / Cancel) with circles on each card.
    @State private var selecting = false
    @State private var selected: Set<UUID> = []
    @AppStorage("mirsa.personal.projects.sort") private var sort = "newest"
    @State private var drafts: [UUID: PersonalProjectDraft] = [:]
    /// Newest signed apps, for the mini grid on the signed-apps card.
    @State private var signedPreview: [SignedAppsCatalog.Item] = []
    @StateObject private var tweaks = IPATweakLibrary.shared
    @ObservedObject private var hiddenStore: HiddenAppsStore
    @State private var showArchived = false
    @State private var showHidden = false
    @State private var pendingHide: UUID?
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("mirsa.personal.projects.grid") private var gridMode = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var sortedApps: [PersonalLibraryApp] {
        let base = hiddenStore.visible(library.apps.filter { !$0.projectPolicy.isArchived }, ns: .personal, id: { $0.id.uuidString })
        switch sort {
        case "name": return base.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case "oldest": return base.sorted { ($0.lastSignedAt ?? $0.date) < ($1.lastSignedAt ?? $1.date) }
        default: return base.sorted { ($0.lastSignedAt ?? $0.date) > ($1.lastSignedAt ?? $1.date) }
        }
    }
    private func hide(_ app: PersonalLibraryApp) {
        if hiddenStore.hide(HiddenAppID(.personal, app.id.uuidString)) { return }
        if hiddenStore.health == .faulted {
            message = personalText("Hidden apps are unavailable right now. Nothing was hidden.", "التطبيقات المخفية مو متاحة هلأ. ما انخفى شي.")
        } else { pendingHide = app.id; showHidden = true }
    }
    /// Names shown in the bulk-delete confirmation (first three + ellipsis).
    private func bulkDeleteSummary(_ apps: [PersonalLibraryApp]) -> String {
        var text = apps.prefix(3).map(\.name).joined(separator: "، ")
        if apps.count > 3 { text += "، …" }
        return text
    }

    /// Patch #68 — the fixed top section (header, the two cards, busy, empty
    /// state), shared by grid mode (ScrollView) and list mode (List).
    @ViewBuilder
    private var topSection: some View {
        VStack(alignment: .leading, spacing: MirsaSpacing.l) {
            ProjectAttachmentBatchProgress(visibleProjectIDs: Set(hiddenStore.visible(library.apps, ns: .personal, id: { $0.id.uuidString }).map(\.id)))
            MirsaPageHeader(title: personalText("Projects", "المشاريع")) {
                Menu {
                    // Patch #64: the add menu is the shared MirsaAddMenu —
                    // same order and icons as the Apps page (Files, link,
                    // Browser); it used to be three inline Buttons here.
                    MirsaAddMenu(onFiles: { importing = true }, onLink: { importingURL = true }, onBrowser: { showBrowser = true })
                } label: {
                    MirsaRoundIcon(systemName: "plus")
                }.disabled(busy || library.loadError != nil)
                // Patch #66 — circular gear button for the signing
                // settings (compression, auto-install, filename).
                Button { showSigningSettings = true } label: {
                    MirsaRoundIcon(systemName: "gearshape")
                }.buttonStyle(.mirsaPress)
                .accessibilityLabel(personalText("Signing settings", "إعدادات التوقيع"))
                Button {
                    withAnimation(MirsaMotion.resolved(MirsaMotion.layout, reduceMotion: reduceMotion)) { gridMode.toggle() }
                } label: {
                    MirsaRoundIcon(systemName: gridMode ? "list.bullet" : "square.grid.2x2")
                }.buttonStyle(.mirsaPress)
                .accessibilityLabel(personalText("Toggle list and grid", "تبديل القائمة والشبكة"))
                Menu {
                    Picker(personalText("Sort projects", "ترتيب المشاريع"), selection: $sort) {
                        Text(personalText("Newest first", "الأحدث أولاً")).tag("newest")
                        Text(personalText("Oldest first", "الأقدم أولاً")).tag("oldest")
                        Text(personalText("Name", "الاسم")).tag("name")
                    }
                    Divider()
                    Button { showArchived = true } label: {
                        Label(PersonalProjectPolicyText.archiveTitle, systemImage: "archivebox")
                    }.accessibilityIdentifier("mirsa.projects.archive")
                } label: {
                    MirsaRoundIcon(systemName: "line.3.horizontal.decrease")
                }
            }
            HStack(spacing: MirsaSpacing.m) {
                Button { showCertificates = true } label: {
                    VStack(spacing: MirsaSpacing.s) {
                        Image(systemName: "signature")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(MirsaPalette.onAccent)
                            .frame(width: 64, height: 64)
                            .background(MirsaPalette.accentGradient, in: RoundedRectangle(cornerRadius: MirsaRadius.m, style: .continuous))
                            .shadow(color: .black.opacity(0.35), radius: 10, y: 5)
                        Text(personalText("Signing certificates", "شهادات التوقيع"))
                            .font(MirsaFont.cardTitle)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                            .fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity).padding(MirsaSpacing.card)
                    .background(MirsaPalette.certificatesGradient, in: RoundedRectangle(cornerRadius: MirsaRadius.l, style: .continuous))
                    .appsGlass(cornerRadius: MirsaRadius.l, tint: MirsaPalette.certificatesTop)
                }.buttonStyle(.mirsaPress)
                .accessibilityIdentifier("projects-certificates-card")
                Button { showSignedApps = true } label: {
                    VStack(spacing: MirsaSpacing.s) {
                        signedAppsStack
                        Text(signedAppsCardTitle)
                            .font(MirsaFont.cardTitle)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                            .fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity).padding(MirsaSpacing.card)
                    .background(MirsaPalette.signedAppsGradient, in: RoundedRectangle(cornerRadius: MirsaRadius.l, style: .continuous))
                    .appsGlass(cornerRadius: MirsaRadius.l, tint: MirsaPalette.signedAppsTop)
                }.buttonStyle(.mirsaPress)
                .accessibilityIdentifier("projects-signed-apps-card")
            }
            .mirsaAppear()
            if busy { ProgressView() }
            if library.apps.isEmpty {
                VStack(spacing: MirsaSpacing.s) {
                    Image(systemName: "square.stack.3d.up").font(.system(size: 40, weight: .regular)).foregroundStyle(MirsaPalette.accentSoft)
                    Text(personalText("Your personal library starts here", "مكتبتك الخاصة بتبدأ هون"))
                        .font(MirsaFont.cardTitle)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(personalText("Import an IPA, then open it to edit and sign. Nothing is installed automatically.",
                              "استورد IPA وافتحه لتعدّله وتوقّعه. ما بينثبت شي تلقائياً."))
                        .font(.footnote)
                        .foregroundStyle(MirsaPalette.textSecondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity).padding(MirsaSpacing.xl).appsGlass(cornerRadius: MirsaRadius.l)
                .mirsaAppear(delay: 0.05)
            }
        }
    }

    @ViewBuilder
    private var errorText: some View {
        if let error = library.loadError ?? message {
            Text(error).font(.footnote).foregroundStyle(MirsaPalette.danger)
        }
    }

    /// Patch #68 — the projects as a native List: swipe left/right for
    /// Export (purple) and Delete (red, confirmation first); a full swipe
    /// runs Delete. Pull down to reveal the selection bar; in selection
    /// mode each card gets a circle, and Cancel leaves the mode. Delete
    /// removes the IPA + manifest + icon + draft only — never the
    /// installed app.
    private var projectsList: some View {
        VStack(spacing: 0) {
            if selecting { selectionBar } else { selectButton }
            List {
                ForEach(sortedApps) { app in
                    projectRow(app)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                        .swipeActions(edge: .leading, allowsFullSwipe: false) {
                            Button { sharing = app } label: {
                                Label(personalText("Export IPA", "تصدير IPA"), systemImage: "square.and.arrow.up")
                            }
                            .tint(MirsaPalette.accent)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) { deleting = app } label: {
                                Label(personalText("Delete", "حذف"), systemImage: "trash")
                            }.disabled(!app.projectPolicy.allowsMutation)
                        }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollIndicators(.hidden)
            .animation(.easeInOut(duration: 0.25), value: sort)
            // Patch #68 — pull the list down to reveal the selection bar.
            .refreshable { selecting = true }
        }
    }

    /// Patch #68 — one project card, with a selection circle in selection mode.
    private func projectRow(_ app: PersonalLibraryApp) -> some View {
        HStack(spacing: 12) {
            if selecting {
                Button { toggleSelect(app) } label: {
                    Image(systemName: selected.contains(app.id) ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22))
                        .foregroundStyle(selected.contains(app.id) ? MirsaPalette.accent : MirsaPalette.textTertiary)
                }
                .buttonStyle(.plain)
            }
            projectCard(app)
        }
        .contentShape(Rectangle())
        .onTapGesture { if selecting { toggleSelect(app) } }
        .contextMenu { appMenu(app) }
    }

    private func toggleSelect(_ app: PersonalLibraryApp) {
        guard app.projectPolicy.allowsMutation else { return }
        if selected.contains(app.id) { selected.remove(app.id) } else { selected.insert(app.id) }
    }

    /// Patch #68 — the selection bar (Select all / Delete selected / Cancel).
    private var selectionBar: some View {
        HStack(spacing: 10) {
            Button(personalText("Select all", "تحديد الكل")) {
                selected = Set(sortedApps.filter { $0.projectPolicy.allowsMutation }.map(\.id))
            }
            .buttonStyle(.mirsaSecondary)
            Button {
                deletingMany = sortedApps.filter { selected.contains($0.id) }
            } label: {
                Text(personalText("Delete selected", "حذف المحدد") + " (\(selected.count))")
            }
            .buttonStyle(.mirsaSecondary)
            .disabled(selected.isEmpty || sortedApps.contains { selected.contains($0.id) && !$0.projectPolicy.allowsMutation })
            Spacer()
            Button(personalText("Cancel", "إلغاء")) {
                selecting = false; selected.removeAll()
            }
            .buttonStyle(.mirsaSecondary)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    /// Patch #68 — the "Select" entry point, shown above the list when not
    /// selecting (the pull-down gesture enters it too).
    private var selectButton: some View {
        HStack {
            Spacer()
            Button(personalText("Select", "تحديد")) { selecting = true }
                .buttonStyle(.mirsaSecondary)
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
    }
    @ViewBuilder
    private func appMenu(_ app: PersonalLibraryApp) -> some View {
        Button { detail = app } label: { Label(personalText("Project details", "تفاصيل المشروع"), systemImage: "slider.horizontal.3") }
        Button { sharing = app } label: { Label(personalText("Export IPA", "تصدير IPA"), systemImage: "square.and.arrow.up") }
        Button { hide(app) } label: { Label(personalText("Hide", "إخفاء"), systemImage: "eye.slash") }
        Button {
            do { try library.setLocked(!app.projectPolicy.isLocked, for: app.id) }
            catch { message = error.localizedDescription }
        } label: {
            Label(app.projectPolicy.isLocked ? PersonalProjectPolicyText.unlock : PersonalProjectPolicyText.lock,
                  systemImage: app.projectPolicy.isLocked ? "lock.open" : "lock")
        }.accessibilityIdentifier("mirsa.project.lock." + app.id.uuidString)
        Button {
            do { try library.setArchived(true, for: app.id) }
            catch { message = error.localizedDescription }
        } label: {
            Label(PersonalProjectPolicyText.archive, systemImage: "archivebox")
        }.accessibilityIdentifier("mirsa.project.archive." + app.id.uuidString)
        Button(role: .destructive) { deleting = app } label: { Label(personalText("Delete", "حذف"), systemImage: "trash") }
            .disabled(!app.projectPolicy.allowsMutation)
    }
    private func compactTile(_ app: PersonalLibraryApp) -> some View {
        Button { detail = app } label: {
            VStack(spacing: 8) {
                PersonalAppIcon(app: app, library: library)
                Text(app.name).font(.caption.weight(.semibold)).lineLimit(1)
            }.frame(maxWidth: .infinity).padding(.vertical, MirsaSpacing.s).appsGlass(cornerRadius: MirsaRadius.l)
        }.buttonStyle(.mirsaPress)
    }
    private func reloadDrafts() {
        drafts = Dictionary(uniqueKeysWithValues: library.apps.compactMap { app in
            guard let data = try? Data(contentsOf: library.draftURL(app)),
                  let draft = try? JSONDecoder().decode(PersonalProjectDraft.self, from: data) else { return nil }
            return (app.id, draft)
        })
    }
    /// Refresh the signed-apps preview (newest first). A failed read shows
    /// the empty state instead of a stale grid; the folder itself reports
    /// the real error when opened.
    @MainActor
    private func loadSignedPreview() {
        Task {
            signedPreview = (try? await Task.detached { try SignedAppsCatalog.load() }.value) ?? []
        }
    }
    /// Overlapping stack for the signed-apps card: the 3 newest signed apps,
    /// middle icon large on top, side icons smaller and slightly tilted; a plain
    /// folder icon when empty. Replaces the 5-icon grid + "+N" tile (patch #5).
    @ViewBuilder private var signedAppsStack: some View {
        if signedPreview.isEmpty {
            Image(systemName: "folder")
                .font(.system(size: MirsaIconSize.m, weight: .semibold))
                .foregroundStyle(MirsaPalette.textSecondary)
                .frame(width: MirsaIconSize.well, height: MirsaIconSize.well)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: MirsaRadius.s, style: .continuous))
                .frame(height: 64)
        } else {
            let icons = Array(signedPreview.prefix(3))
            ZStack {
                if icons.count > 1 {
                    signedAppIcon(icons[1], size: 40)
                        .rotationEffect(.degrees(-12))
                        .offset(x: -30)
                }
                if icons.count > 2 {
                    signedAppIcon(icons[2], size: 40)
                        .rotationEffect(.degrees(12))
                        .offset(x: 30)
                }
                signedAppIcon(icons[0], size: 56)
                    .shadow(color: .black.opacity(0.3), radius: 6, y: 3)
            }.frame(height: 64)
        }
    }

    /// One signed-app icon (PNG from the signed IPA itself, generic fallback otherwise).
    @ViewBuilder private func signedAppIcon(_ item: SignedAppsCatalog.Item, size: CGFloat) -> some View {
        // Cached + downsampled: this row used to decode the PNG on every render.
        if let png = item.iconPNG, let image = MirsaThumbnailCache.image(png, key: "signed-hub|" + item.id, maxPixel: size * 3) {
            Image(uiImage: image).resizable().scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        } else {
            ZStack {
                Image(systemName: "app.badge.checkmark").font(.caption).foregroundStyle(MirsaPalette.accentGradient)
            }.frame(width: size, height: size)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        }
    }

    /// Card title with the signed-app count ("التطبيقات الموقّعة 28");
    /// plain title when empty. The title itself resolves in all five languages.
    private var signedAppsCardTitle: String {
        signedPreview.isEmpty ? SignedAppsFolderView.title
            : "\(SignedAppsFolderView.title) \(signedPreview.count)"
    }
    private func removeTweak(_ id: UUID, from app: PersonalLibraryApp) {
        do {
            let projectLease = try library.beginMutation(for: app.id)
            defer { library.mutationFence.end(projectLease) }
            let ownership = PortableBackup43Ownership.shared
            let mutation = try ownership.beginMutation()
            defer { ownership.endMutation(mutation) }
            let data = try Data(contentsOf: library.draftURL(app))
            var draft = try JSONDecoder().decode(PersonalProjectDraft.self, from: data)
            draft.tweakIDs.removeAll { $0 == id }
            try JSONEncoder().encode(draft).write(to: library.draftURL(app), options: [.atomic, .completeFileProtection])
            drafts[app.id] = draft
        } catch { message = error.localizedDescription }
    }
    private func chip(_ text: String, blue: Bool = false) -> some View {
        Text(text).font(.caption2.weight(.medium)).foregroundStyle(blue ? MirsaPalette.accentSoft : MirsaPalette.textSecondary)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(MirsaPalette.textPrimary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
    private func projectCard(_ app: PersonalLibraryApp) -> some View {
        let draft = drafts[app.id]
        let ids = draft?.tweakIDs ?? []
        let selected = ids.compactMap { id in tweaks.items.first { $0.id == id } }
        return VStack(alignment: .leading, spacing: 12) {
            Button { detail = app } label: {
                HStack(spacing: 13) {
                    PersonalAppIcon(app: app, library: library)
                        .overlay(alignment: .topLeading) { if app.projectPolicy.isLocked { PersonalProjectLockBadge() } }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(draft?.name.isEmpty == false ? draft!.name : app.name).font(.headline).lineLimit(1)
                        Text(draft?.bundleID.isEmpty == false ? draft!.bundleID : app.bundleID)
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(MirsaPalette.textSecondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.mirsaPress)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Button { detail = app } label: { chip("v" + (draft?.version.isEmpty == false ? draft!.version : app.version), blue: true) }
                        .buttonStyle(.mirsaPress)
                    ForEach(selected) { item in
                        HStack(spacing: 5) {
                            Button { detail = app } label: {
                                Text(item.name).lineLimit(1).truncationMode(.middle)
                                    .frame(maxWidth: 150, alignment: .leading)
                            }.buttonStyle(.mirsaPress)
                            Button { removeTweak(item.id, from: app) } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(MirsaPalette.textSecondary)
                                    .frame(width: 28, height: 28).contentShape(Rectangle())
                            }.buttonStyle(.mirsaPress).accessibilityLabel(personalText("Remove ", "إزالة ") + item.name)
                            .disabled(!app.projectPolicy.allowsMutation)
                        }.font(.caption2).padding(.horizontal, 9).padding(.vertical, 5)
                            .background(MirsaPalette.textPrimary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    Button { detail = app } label: {
                        chip(MirsaTr.p("addons", ids.count))
                    }.buttonStyle(.mirsaPress)
                }
            }
        }.padding(MirsaSpacing.card).frame(maxWidth: .infinity, alignment: .leading).appsGlass(cornerRadius: MirsaRadius.l)
    }

    var body: some View {
        ZStack {
            AuroraBackground()
            // Patch #68 — list mode uses a native List (swipe actions), so the
            // top section stays fixed and the List scrolls on its own. Grid
            // mode keeps its ScrollView (it has its own selection already).
            if gridMode {
                ScrollView {
                    VStack(alignment: .leading, spacing: MirsaSpacing.l) {
                        topSection
                        PersonalAppsHome(apps: sortedApps, allAppIDs: library.apps.map(\.id), library: library,
                                         onOpen: { detail = $0 }, menu: { appMenu($0) }, iconOverlay: { _ in EmptyView() },
                                         onDeleteSelected: { apps in
                                             // One app goes through the exact single-delete dialog.
                                             if apps.count == 1 { deleting = apps[0] } else { deletingMany = apps }
                                         })
                            .frame(minHeight: 520)
                        errorText
                    }.padding(.horizontal, MirsaSpacing.page).padding(.top, MirsaSpacing.xs).padding(.bottom, MirsaSpacing.xl)
                }.scrollIndicators(.hidden)
                .mirsaStatusBarScrim()
            } else {
                VStack(spacing: 0) {
                    topSection
                        .padding(.horizontal, MirsaSpacing.page)
                        .padding(.top, MirsaSpacing.xs)
                    projectsList
                    errorText
                        .padding(.horizontal, MirsaSpacing.page)
                        .padding(.bottom, MirsaSpacing.xl)
                }
            }
        }
        .preferredColorScheme(MirsaPalette.scheme)
        .environment(\.layoutDirection, .leftToRight)
        .task { reloadDrafts(); loadSignedPreview() }
        .onReceive(NotificationCenter.default.publisher(for: .mirsaProjectAttached)) { _ in reloadDrafts(); loadSignedPreview() }
        // Patch #69 — a P12 / mobileprovision shared to Mirsa opens the
        // certificate manager; the file lands pre-filled in the add form.
        .onReceive(NotificationCenter.default.publisher(for: .mirsaIncomingCertificate)) { _ in showCertificates = true }
        .onChange(of: showSignedApps) { open in if !open { loadSignedPreview() } }
        .onChange(of: library.apps) { _ in
            reloadDrafts()
            selected.formIntersection(Set(sortedApps.filter { $0.projectPolicy.allowsMutation }.map(\.id)))
            if library.loadError == nil { hiddenStore.prune(.personal, existing: Set(library.apps.map { $0.id.uuidString })) }
        }
        .onChange(of: scenePhase) { p in if p != .active { hiddenStore.lock() } }
        .sheet(isPresented: $showArchived) {
            PersonalArchivedProjectsView(hiddenStore: hiddenStore)
        }
        .sheet(isPresented: $showHidden) {
            HiddenAppsView(store: hiddenStore) {
                PersonalHiddenGrid(apps: library.apps, pendingHide: $pendingHide)
            }
        }
        .sheet(isPresented: $importing) {
            DocumentPickerView(allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data]) { url in
                busy = true; message = nil
                Task {
                    let op = UUID()
                    do { try await library.add(url, signed: false); MirsaCompletionFeedback.shared.finish(operationID: op, outcome: .success) }
                    catch { MirsaCompletionFeedback.shared.finish(operationID: op, outcome: MirsaCompletionFeedback.outcome(for: error)); message = error.localizedDescription }
                    busy = false
                }
            }
        }
        .fullScreenCover(isPresented: $showBrowser) { MirsaBrowserView(initialURL: nil) { showBrowser = false } }
        .onReceive(NotificationCenter.default.publisher(for: .mirsaIncomingIPA)) { _ in showBrowser = false }
        .sheet(isPresented: $importingURL) { PersonalURLImportSheet(disabled: library.loadError != nil) { try await library.add($0, signed: false) } }
        .sheet(isPresented: $showSignedApps) { SignedAppsFolderView() }
        .sheet(isPresented: $showCertificates) {
            PersonalCertificateManagerView()
        }
        // Patch #66 — signing settings sheet.
        .sheet(isPresented: $showSigningSettings) { MirsaSigningSettingsView() }
        .sheet(item: $detail, onDismiss: reloadDrafts) { app in
            PersonalProjectDetailView(app: app)
        }
        .sheet(item: $sharing) { app in
            PersonalLibraryShare(url: library.url(app))
        }
        .confirmationDialog(personalText("Delete this app from your personal library?", "حذف هالتطبيق من مكتبتك؟"),
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { app in
            Button(personalText("Delete", "حذف"), role: .destructive) {
                do { try library.delete(app) } catch { message = error.localizedDescription }
                deleting = nil
            }
        } message: { app in
            Text(app.name)
        }
        .confirmationDialog(personalText("Delete the selected apps from your personal library?", "حذف التطبيقات المحددة من مكتبتك؟"),
                            isPresented: Binding(get: { deletingMany != nil }, set: { if !$0 { deletingMany = nil } }),
                            titleVisibility: .visible, presenting: deletingMany) { apps in
            Button(personalText("Delete", "حذف") + " (\(apps.count))", role: .destructive) {
                // Same single-delete path per app: index entry + IPA + manifest + icon + draft.
                for app in apps {
                    do { try library.delete(app) } catch { message = error.localizedDescription; break }
                }
                // Patch #68 — a bulk delete from list-mode selection leaves
                // selection mode (grid mode never sets `selecting`).
                selecting = false; selected.removeAll()
                deletingMany = nil
            }
        } message: { apps in
            Text(bulkDeleteSummary(apps))
        }
        .alert(personalText("Couldn't import", "ما قدرت استورد"),
               isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button(personalText("OK", "تمام"), role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }
}

private struct PersonalLibraryShare: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct PersonalHiddenGrid: View {
    let apps: [PersonalLibraryApp]
    @Binding var pendingHide: UUID?
    @ObservedObject var hidden: HiddenAppsStore = .shared
    var body: some View {
        let items = hidden.hiddenItems(apps, ns: .personal, id: { $0.id.uuidString })
        List {
            if items.isEmpty { Text(personalText("No hidden projects", "ما في مشاريع مخفية")).foregroundStyle(MirsaPalette.textSecondary) }
            ForEach(items) { app in
                HStack {
                    Text(app.name).foregroundStyle(MirsaPalette.textPrimary)
                    Spacer()
                    Button(personalText("Unhide", "إظهار")) { _ = hidden.unhide(HiddenAppID(.personal, app.id.uuidString)) }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .onAppear { if let id = pendingHide { pendingHide = nil; _ = hidden.hide(HiddenAppID(.personal, id.uuidString)) } }
    }
}

/// Archive is project metadata, not a privacy gate or the signed-version archive.
/// Existing private/PIN choices still filter names; restoring never unhides.
private struct PersonalArchivedProjectsView: View {
    @ObservedObject var hiddenStore: HiddenAppsStore
    @ObservedObject private var library = PersonalAppsLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @State private var failure: String?
    private var apps: [PersonalLibraryApp] {
        hiddenStore.visible(library.apps.filter { $0.projectPolicy.isArchived },
                            ns: .personal, id: { $0.id.uuidString })
            .sorted { ($0.lastSignedAt ?? $0.date) > ($1.lastSignedAt ?? $1.date) }
    }
    var body: some View {
        NavigationStack {
            List {
                if apps.isEmpty { Text(PersonalProjectPolicyText.emptyArchive).foregroundStyle(MirsaPalette.textSecondary) }
                ForEach(apps) { app in
                    HStack(spacing: 12) {
                        PersonalAppIcon(app: app, library: library)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(app.name).font(.headline)
                            Text(app.bundleID).font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                            if app.projectPolicy.isLocked {
                                Label(PersonalProjectPolicyText.locked, systemImage: "lock").font(.caption)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        Button(PersonalProjectPolicyText.restore) {
                            do { try library.setArchived(false, for: app.id) }
                            catch { failure = error.localizedDescription }
                        }.accessibilityIdentifier("mirsa.project.restore." + app.id.uuidString)
                    }
                    .listRowBackground(Color.white.opacity(0.05))
                }
            }
            .scrollContentBackground(.hidden)
            .background(MirsaPalette.sheet)
            .navigationTitle(PersonalProjectPolicyText.archiveTitle)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(personalText("Done", "تم")) { dismiss() }
                }
            }
            .alert(PersonalProjectPolicyText.archiveTitle,
                   isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button(personalText("OK", "تمام"), role: .cancel) { failure = nil }
            } message: { Text(failure ?? "") }
        }
        .preferredColorScheme(MirsaPalette.scheme)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityIdentifier("mirsa.projects.archived")
    }
}

struct PersonalProjectLockBadge: View {
    var body: some View {
        Image(systemName: "lock.fill").font(.caption2.weight(.bold))
            .foregroundStyle(.white).padding(5).background(.black.opacity(0.8), in: Circle())
            .accessibilityLabel(PersonalProjectPolicyText.locked)
    }
}

enum PersonalProjectPolicyText {
    static var lock: String { tr5("Lock project", "اقفل المشروع", de: "Projekt sperren", ckb: "پڕۆژەکە قفڵ بکە", kmr: "Projeyê kilît bike") }
    static var unlock: String { tr5("Unlock project", "افتح قفل المشروع", de: "Projekt entsperren", ckb: "قفڵی پڕۆژەکە بکەرەوە", kmr: "Kilîta projeyê veke") }
    static var locked: String { tr5("Project locked", "المشروع مقفول", de: "Projekt gesperrt", ckb: "پڕۆژەکە قفڵکراوە", kmr: "Proje kilîtkirî ye") }
    static var archive: String { tr5("Archive project", "أرشف المشروع", de: "Projekt archivieren", ckb: "پڕۆژەکە ئەرشیف بکە", kmr: "Projeyê arşîv bike") }
    static var archiveTitle: String { tr5("Archived projects", "المشاريع المؤرشفة", de: "Archivierte Projekte", ckb: "پڕۆژە ئەرشیفکراوەکان", kmr: "Projeyên arşîvkirî") }
    static var restore: String { tr5("Restore", "استرجاع", de: "Wiederherstellen", ckb: "گەڕاندنەوە", kmr: "Vegere") }
    static var emptyArchive: String { tr5("No archived projects", "ما في مشاريع مؤرشفة", de: "Keine archivierten Projekte", ckb: "پڕۆژەی ئەرشیفکراو نییە", kmr: "Projeyên arşîvkirî tune ne") }
    static var readOnly: String { tr5("Editing and deletion are paused. Unlock or restore this project to make changes.", "التعديل والحذف متوقفين. افتح القفل أو استرجع المشروع لتعدّل عليه.", de: "Bearbeiten und Löschen sind gesperrt. Zum Ändern das Projekt entsperren oder wiederherstellen.", ckb: "دەستکاری و سڕینەوە ڕاگیراون. بۆ گۆڕانکاری قفڵی پڕۆژەکە بکەرەوە یان بیگەڕێنەوە.", kmr: "Guherandin û jêbirin rawestiyane. Ji bo guherandinê kilîta projeyê veke an wê vegerîne.") }
}

@MainActor
extension PersonalAppsLibrary {
    /// Caller retains root ownership. Flush accepted edits before resolving the
    /// shared source graph; never authorize deletion from an old UI snapshot.
    /// Returned exclusive leases must survive both unlink and index publication.
    func beginReferencedTweakDeletion(_ tweakIDs: Set<UUID>) throws -> [UUID: PersonalProjectMutationFence.Lease] {
        guard loadError == nil else { throw PersonalProjectMutationFence.AccessError.unavailable }
        try PersonalProjectDraftWriter.flushAll()
        func read(_ file: URL) throws -> Data? {
            let info = try MirsaStorageScanIO.inspectSymlinkFreePath(file)
            guard info.exists else {
                // The scanner intentionally reports leaf symlinks as absent.
                // Do not mistake one (including a dangling link) for no draft.
                if (try? FileManager.default.attributesOfItem(atPath: file.path)) != nil {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return nil
            }
            guard info.isRegularFile else { throw CocoaError(.fileReadCorruptFile) }
            return try Data(contentsOf: file)
        }
        let saved = try read(index).map { try JSONDecoder().decode([PersonalLibraryApp].self, from: $0) } ?? []
        guard Set(saved.map(\.id)).count == saved.count, saved == apps else {
            throw PersonalProjectMutationFence.AccessError.unavailable
        }
        var owners = Set<UUID>()
        for app in saved {
            guard try mutationFence.policy(for: app.id) == app.projectPolicy else {
                throw PersonalProjectMutationFence.AccessError.unavailable
            }
            guard let data = try read(draftURL(app)) else { continue }
            let draft = try JSONDecoder().decode(PersonalProjectDraft.self, from: data)
            // Previously applied additions remain durable draft references even
            // after deselection, until another signing request clears them.
            let references = Set(draft.tweakIDs).union(draft.appliedTweakIDs ?? [])
            if !tweakIDs.isDisjoint(with: references) { owners.insert(app.id) }
        }
        var leases: [UUID: PersonalProjectMutationFence.Lease] = [:]
        do {
            for id in owners.sorted(by: { $0.uuidString < $1.uuidString }) {
                leases[id] = try mutationFence.begin(mutationTicket(for: id), exclusive: true)
            }
            return leases
        } catch {
            for lease in leases.values { mutationFence.end(lease) }
            throw error
        }
    }

}
