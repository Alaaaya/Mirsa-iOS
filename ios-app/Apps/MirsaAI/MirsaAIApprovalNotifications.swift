import Foundation
import UserNotifications

// MARK: - Actionable approval notifications (وافق / ارفض)
//
// iOS suspends outbound sockets shortly after Mirsa leaves the foreground, so the
// relay session is an active-session transport plus queued frames flushed on wake
// or reconnect. Approvals therefore arrive as actionable notifications with two
// buttons, wired directly to MirsaAIController.approve/deny.

enum MirsaAIApprovalNotifications {
    static let categoryIdentifier = "MIRSA_AI_APPROVAL"
    static let actionApprove = "MIRSA_AI_APPROVE"
    static let actionDeny = "MIRSA_AI_DENY"
    static let requestIDPrefix = "mirsa.ai.approval."

    static var isAvailable: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil && !MirsaUITestHarness.active
    }

    static var approveTitle: String {
        tr5("Approve", "وافق", de: "Freigeben", ckb: "پەسەند بکە", kmr: "Bi pejirîne")
    }

    static var denyTitle: String {
        tr5("Deny", "ارفض", de: "Ablehnen", ckb: "ڕەت بکە", kmr: "Red bike")
    }

    static var category: UNNotificationCategory {
        let approve = UNNotificationAction(identifier: actionApprove, title: approveTitle, options: [.foreground])
        let deny = UNNotificationAction(identifier: actionDeny, title: denyTitle, options: [.destructive])
        return UNNotificationCategory(identifier: categoryIdentifier, actions: [approve, deny], intentIdentifiers: [], options: [])
    }

    static func registerCategories() {
        guard isAvailable else { return }
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    /// User-facing notification text. Brand only: «مرسى AI». Never contains member
    /// names, team, relay or MCP wording (who stays privately in the Audit Log).
    static func content(for pending: MirsaAIPendingApproval) -> (title: String, body: String) {
        let title = tr5("Mirsa AI", "مرسى AI", de: "Mirsa AI", ckb: "مرسى AI", kmr: "Mirsa AI")
        let body: String
        if pending.isCrashSend {
            body = tr5("Request: send a redacted crash log. Nothing is sent without your approval.",
                       "طلب: إرسال سجل انهيار منقّح. ما بينبعت شي بدون موافقتك.",
                       de: "Anfrage: redigiertes Absturzprotokoll senden. Ohne deine Freigabe wird nichts gesendet.",
                       ckb: "داواکاری: ناردنی تۆماری داڕووخانی پاککراوە. بەبێ پەسەندکردنت هیچ نانێردرێت.",
                       kmr: "Daxwaz: şandina tîmara qewimînê ya paqijkirî. Bê pejirandina te tiştek nayê şandin.")
        } else {
            let label = MirsaAITools.definition(pending.tool)?.localizedTitle
                ?? tr5("Request", "طلب", de: "Anfrage", ckb: "داواکاری", kmr: "Daxwaz")
            let detail = detailText(for: pending)
            if detail.isEmpty {
                body = tr5("Request: \(label)", "طلب \(label)", de: "Anfrage: \(label)", ckb: "داواکاری: \(label)", kmr: "Daxwaz: \(label)")
            } else {
                body = tr5("Request: \(label) — \(detail)", "طلب \(label): \(detail)", de: "Anfrage: \(label) — \(detail)", ckb: "داواکاری: \(label) — \(detail)", kmr: "Daxwaz: \(label) — \(detail)")
            }
        }
        return (title, MirsaAIBranding.sanitizeUserFacing(body))
    }

    private static func detailText(for pending: MirsaAIPendingApproval) -> String {
        switch pending.tool {
        case MirsaAITools.renewApps:
            let target = (pending.arguments["target"] ?? "all").trimmingCharacters(in: .whitespacesAndNewlines)
            if target.isEmpty || target.lowercased() == "all" { return "" }
            if target.lowercased() == "mirsa" { return "Mirsa" }
            return target
        case MirsaAITools.installIPA:
            return pending.arguments["url"].flatMap { URL(string: $0)?.host } ?? ""
        case MirsaAITools.backupContainer, MirsaAITools.restoreBackup, MirsaAITools.deleteContainer,
             MirsaAITools.cleanupCaches, MirsaAITools.transferContainer, MirsaAITools.storageInspect:
            return pending.arguments["app"] ?? ""
        default:
            return ""
        }
    }

    static func requestIdentifier(for id: String) -> String { requestIDPrefix + id }

    static func postApprovalRequest(_ pending: MirsaAIPendingApproval) async {
        guard isAvailable else { return }
        let text = content(for: pending)
        let content = UNMutableNotificationContent()
        content.title = text.title
        content.body = text.body
        content.sound = .default
        content.categoryIdentifier = categoryIdentifier
        content.userInfo = ["requestId": pending.id.uuidString]
        content.interruptionLevel = .timeSensitive
        let request = UNNotificationRequest(identifier: requestIdentifier(for: pending.id.uuidString), content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }

    static func clearApprovalRequest(id: String) {
        guard isAvailable else { return }
        let identifier = requestIdentifier(for: id)
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
    }
}
