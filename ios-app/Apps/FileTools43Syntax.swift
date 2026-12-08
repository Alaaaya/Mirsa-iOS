import Foundation

/// Lightweight lexical highlighting, with no scripts, HTML renderer or executable evaluation.
enum FileTools43Syntax {
    enum Token: Equatable { case keyword, string, number, comment }
    struct Span { let range: NSRange; let token: Token }
    static func spans(_ text: String, extension ext: String) -> [Span] {
        guard text.utf16.count <= 256_000 else { return [] }
        let language = ext.lowercased()
        let keywords: String
        switch language {
        case "swift": keywords = "actor associatedtype async await break case catch class continue defer do else enum extension false fileprivate for func guard if import in init inout internal is let nil open override private protocol public repeat rethrows return self some static struct subscript super switch throw throws true try typealias var weak where while"
        case "py": keywords = "and as assert async await break class continue def del elif else except False finally for from global if import in is lambda None nonlocal not or pass raise return True try while with yield"
        case "json": keywords = "true false null"
        case "js", "ts", "jsx", "tsx": keywords = "async await break case catch class const continue debugger default delete do else export extends false finally for from function if import in instanceof let new null of return static super switch this throw true try typeof undefined var void while yield interface type"
        default: keywords = "if else for while return true false null nil class struct import include function const let var public private static void int string bool"
        }
        // Alternation order gives strings/comments precedence over keywords inside them.
        let hashComment = ["py", "sh", "bash", "rb", "yaml", "yml", "toml"].contains(language)
        let pattern = #""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|/\*[\s\S]*?\*/|//[^\r\n]*"# +
            (hashComment ? "|#[^\\r\\n]*" : "") +
            "|\\b(?:" + keywords.components(separatedBy: " ").joined(separator: "|") + ")\\b|\\b(?:0[xX][0-9a-fA-F]+|[0-9]+(?:\\.[0-9]+)?)\\b"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            let value = ns.substring(with: match.range)
            let token: Token
            if value.hasPrefix("\"") || value.hasPrefix("'") { token = .string }
            else if value.hasPrefix("//") || value.hasPrefix("/*") || (hashComment && value.hasPrefix("#")) { token = .comment }
            else if value.first?.isNumber == true { token = .number }
            else { token = .keyword }
            return Span(range: match.range, token: token)
        }
    }
}

