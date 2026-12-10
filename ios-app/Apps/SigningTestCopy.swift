import Foundation

/// Immutable identity for one signing attempt. Neither path deletes an installed app.
struct SigningTestCopyPlan: Codable, Equatable, Sendable {
    let originalBundleID: String
    let targetBundleID: String
    let displayName: String
    let replacesOriginal: Bool

    static func make(originalBundleID: String, name: String, replacingOriginal: Bool = false) throws -> Self {
        let target = replacingOriginal ? originalBundleID : originalBundleID + ".mirsatest"
        guard validID(originalBundleID), validID(target), !name.isEmpty, name.utf8.count <= 512 else {
            throw Failure.invalidIdentity
        }
        return Self(originalBundleID: originalBundleID, targetBundleID: target,
                    displayName: replacingOriginal ? name : name + " · Test", replacesOriginal: replacingOriginal)
    }
    private static func validID(_ value: String) -> Bool {
        value.utf8.count <= 255 && value.range(of: #"^[A-Za-z0-9][A-Za-z0-9-]*(\.[A-Za-z0-9][A-Za-z0-9-]*)+$"#,
                                               options: .regularExpression) != nil
    }
    enum Failure: LocalizedError {
        case invalidIdentity, conflictingCopy
        var errorDescription: String? {
            switch self {
            case .invalidIdentity: return "تعذّر إنشاء معرّف نسخة التجربة. تأكّد من معرّف التطبيق واسمه."
            case .conflictingCopy: return "عطّل نسخة الجهاز المرتبط قبل تجربة نسخة منفصلة أو استبدال الأصلية."
            }
        }
    }
}
