import Foundation

/// A matching frame is evidence of presence on the faulting thread, not proof of causation.
enum MirsaCrashAttribution {
    static func matchingFrames(in report: MirsaCrashReport, injectedImages: Set<String>) -> [MirsaCrashFrame] {
        let names = Set(injectedImages.map { ($0 as NSString).lastPathComponent }.filter { !$0.isEmpty })
        guard report.crashedThread != nil else { return [] }
        return report.frames.filter { frame in
            guard let image = frame.image else { return false }
            return names.contains((image as NSString).lastPathComponent)
        }
    }

    static func validReportName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 255 && name != "." && name != ".." &&
        !name.contains("/") && !name.contains("\\") && !name.contains("\0") &&
        ["ips", "crash", "log"].contains((name as NSString).pathExtension.lowercased())
    }
}
