import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

enum FileTools43PreviewKind: Equatable {
    case image, svg, audio, video, catalog
    static func detect(_ name: String) -> Self? {
        switch (name as NSString).pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "heic", "heif", "tif", "tiff", "bmp", "webp": return .image
        case "svg": return .svg
        case "mp3", "m4a", "aac", "wav", "aif", "aiff", "caf", "flac": return .audio
        case "mp4", "mov", "m4v", "3gp": return .video
        case "car": return .catalog
        default: return nil // No playlists, remote URLs or HTML.
        }
    }
}

enum FileTools43Safety {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    static func exportName(_ name: String, index: Int) -> String {
        // Prefix ensures uniqueness for identical rendition names/scales and defeats dot paths.
        let scalars = name.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-" ? String($0) : "_" }
        return "\(index)-" + scalars.prefix(100).joined() + ".png"
    }
    static func validateSVG(_ data: Data) throws {
        guard data.count <= 4 * 1024 * 1024, let text = String(data: data, encoding: .utf8),
              !text.localizedCaseInsensitiveContains("<!DOCTYPE"),
              !text.localizedCaseInsensitiveContains("<!ENTITY") else {
            throw Failure(message: "SVG is too large or contains unsupported external declarations.")
        }
        final class Validator: NSObject, XMLParserDelegate {
            var safe = true
            var root = false
            var depth = 0
            func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String]) {
                depth += 1
                if depth == 1 { root = name.lowercased() == "svg" }
                let element = name.lowercased()
                if element.contains(":") || ["script", "foreignobject", "image", "use", "style", "animate", "set", "audio", "video", "iframe"].contains(element) { safe = false }
                for (key, value) in attributes {
                    let key = key.lowercased(), value = value.lowercased()
                    if key.hasPrefix("on") || key == "href" || key.hasSuffix(":href") ||
                        key == "src" || key == "style" || value.contains("\\") || value.contains("url(") || value.contains("@import") ||
                        value.contains("javascript:") { safe = false }
                }
                if depth > 128 || !safe { parser.abortParsing() }
            }
            func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
                safe = false; parser.abortParsing()
            }
            func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) { depth -= 1 }
        }
        let checker = Validator(), parser = XMLParser(data: data)
        parser.delegate = checker
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), parser.parserError == nil, checker.safe, checker.root, checker.depth == 0 else {
            throw Failure(message: "SVG preview supports static, self-contained shapes only. Open Source to inspect this file.")
        }
    }
}

enum FileTools43ZipPassword {
    static func isValid(_ password: String, confirmation: String?, required: Bool) -> Bool {
        if !required { return true }
        return !password.isEmpty && password.utf8.count <= 1024 &&
            !password.utf8.contains(0) && (confirmation == nil || password == confirmation)
    }
}
