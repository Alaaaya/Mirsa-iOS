import CryptoKit
import Foundation
import Security

// MARK: - Mirsa AI (MCP over outbound encrypted relay)
//
// Everything in this module is additive to the 3.3.1 MirsaMCPBridge foundation:
// - No listening port is ever opened on the iPhone. Mirsa dials the configured
//   relay with an outbound TLS WebSocket (wss / https) only.
// - Per-member bearer tokens live in Keychain only (256-bit CSPRNG), are compared
//   in constant time, and are never logged or returned again after creation.
// - Read tools run directly for an authorized member; every mutating tool waits
//   for an explicit owner approval on iPhone and is preceded by an automatic
//   pre-change backup that aborts the operation on failure.
// - No secret, path, container file or raw IPA ever crosses the relay.

// MARK: - Permissions

/// Three explicit permission levels for a team member token.
enum MirsaMCPMemberRole: String, CaseIterable, Codable, Identifiable, Sendable {
    case readOnly = "read_only"
    case readAndRenew = "read_and_renew"
    case full = "full"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .readOnly:
            return tr5("Read only", "قراءة بس", de: "Nur lesen", ckb: "تەنها خوێندنەوە", kmr: "Tenê xwendin")
        case .readAndRenew:
            return tr5("Read & renew", "قراءة وتجديد", de: "Lesen & erneuern", ckb: "خوێندنەوە و نوێکردنەوە", kmr: "Xwendin û nûkirin")
        case .full:
            return tr5("Full", "كامل", de: "Voll", ckb: "تەواو", kmr: "Temam")
        }
    }

    var detail: String {
        switch self {
        case .readOnly:
            return tr5("Containers, status, storage and X-Ray only. Renew, install, backup, delete and transfer are rejected.",
                       "الحاويات والحالة والتخزين وفحص X-Ray بس. التجديد والتثبيت والنسخ والحذف والنقل مرفوضة.",
                       de: "Nur Container, Status, Speicher und Röntgen. Erneuern, Installieren, Sichern, Löschen und Übertragen werden abgelehnt.",
                       ckb: "تەنها کۆنتەینەر، دۆخ، هەڵگرتن و پشکنین. نوێکردنەوە، دامەزراندن، پاشەکەوت و سڕینەوە ڕەت دەکرێنەوە.",
                       kmr: "Tenê konteyner, rewş, embarkirin û kontrol. Nûkirin, sazkirin, kopî û jêbirin nayên pejirandin.")
        case .readAndRenew:
            return tr5("Read tools plus renewing one app, all apps or Mirsa. Install, backup, delete and transfer are rejected. Renewal still waits for owner approval.",
                       "أدوات القراءة مع تجديد تطبيق أو الكل أو مرسى. التثبيت والنسخ والحذف والنقل مرفوضة. التجديد لسا ينتظر موافقتك.",
                       de: "Lesetools plus Erneuern einer App, aller Apps oder Mirsa. Installieren, Sichern, Löschen und Übertragen werden abgelehnt. Erneuern wartet weiter auf deine Freigabe.",
                       ckb: "ئامرازەکانی خوێندنەوە لەگەڵ نوێکردنەوەی ئەپ، هەموو ئەپەکان یان میرسا. دامەزراندن، پاشەکەوت، سڕینەوە و گواستنەوە ڕەت دەکرێنەوە. نوێکردنەوە هێشتا چاوەڕێی پەسەندکردنت دەکات.",
                       kmr: "Amûrên xwendinê û nûkirina appek, hemî appan an Mirsa. Sazkirin, kopî, jêbirin û veguhastin nayên pejirandin. Nûkirin hê jî li benda pejirandina te ye.")
        case .full:
            return tr5("All tools, including install, backup, restore, delete, transfer and sending crash logs. Every changing action still waits for owner approval on iPhone.",
                       "كل الأدوات، بضمنها التثبيت والنسخ والاسترجاع والحذف والنقل وإرسال سجل الانهيار. أي عملية تغيّر شي لسا تنتظر موافقتك على الآيفون.",
                       de: "Alle Tools inklusive Installieren, Sichern, Wiederherstellen, Löschen, Übertragen und Senden von Absturzprotokollen. Jede Änderung wartet weiter auf deine Freigabe auf dem iPhone.",
                       ckb: "هەموو ئامرازەکان، لەوانە دامەزراندن، پاشەکەوت، گەڕاندنەوە، سڕینەوە، گواستنەوە و ناردنی تۆماری داڕووخان. هەر کردارێکی گۆڕانکاری چاوەڕێی پەسەندکردنت لە ئایفۆن دەکات.",
                       kmr: "Hemî amûr, tev sazkirin, kopî, vegerandin, jêbirin, veguhastin û şandina tîmara qewimînê. Her kiryara guhertinê hê jî li benda pejirandina te li iPhone ye.")
        }
    }

    var allowedScopes: Set<MirsaAIMCPScope> {
        switch self {
        case .readOnly:
            return [.containersRead, .xrayRead, .storageRead, .diagnosticsRead]
        case .readAndRenew:
            return [.containersRead, .xrayRead, .storageRead, .diagnosticsRead, .appsRenew]
        case .full:
            return Set(MirsaAIMCPScope.allCases)
        }
    }

    func allows(_ scope: MirsaAIMCPScope) -> Bool { allowedScopes.contains(scope) }
}

/// Least-privilege capability attached to one MCP tool.
enum MirsaAIMCPScope: String, CaseIterable, Codable, Hashable, Sendable {
    case containersRead = "containers.read"
    case xrayRead = "xray.read"
    case storageRead = "storage.read"
    case diagnosticsRead = "diagnostics.read"
    case appsRenew = "apps.renew"
    case appsInstall = "apps.install"
    case containersBackup = "containers.backup"
    case containersDelete = "containers.delete"
    case containersTransfer = "containers.transfer"
    case diagnosticsSend = "diagnostics.send"
    case orchestrate = "orchestrate"

    /// True for anything that changes apps, containers or sends data off-device.
    var isMutating: Bool {
        switch self {
        case .containersRead, .xrayRead, .storageRead, .diagnosticsRead, .orchestrate: return false
        case .appsRenew, .appsInstall, .containersBackup, .containersDelete, .containersTransfer, .diagnosticsSend: return true
        }
    }

    var needsApproval: Bool { isMutating }

    var title: String {
        switch self {
        case .containersRead:
            return tr5("Read containers & apps", "قراءة الحاويات والتطبيقات", de: "Container & Apps lesen", ckb: "خوێندنەوەی کۆنتەینەر و ئەپەکان", kmr: "Konteyner û appan bixwîne")
        case .xrayRead:
            return tr5("X-Ray & version diff", "فحص X-Ray ومقارنة النسخ", de: "Röntgen & Versionsvergleich", ckb: "پشکنین و بەراوردی وەشان", kmr: "Kontrol û berhevkara guhertoyan")
        case .storageRead:
            return tr5("Read storage breakdown", "قراءة تفصيل التخزين", de: "Speicherübersicht lesen", ckb: "خوێندنەوەی هەڵگرتن", kmr: "Dabeşkirina embarê bixwîne")
        case .diagnosticsRead:
            return tr5("Read redacted crash logs", "قراءة سجلات الانهيار المنقّحة", de: "Redigierte Absturzprotokolle lesen", ckb: "خوێندنەوەی تۆماری داڕووخانی پاککراوە", kmr: "Tîmarên qewimînê yên paqijkirî bixwîne")
        case .appsRenew:
            return tr5("Renew apps", "تجديد التطبيقات", de: "Apps erneuern", ckb: "نوێکردنەوەی ئەپەکان", kmr: "Appan nû bike")
        case .appsInstall:
            return tr5("Install an IPA", "تثبيت IPA", de: "IPA installieren", ckb: "دامەزراندنی IPA", kmr: "IPA saz bike")
        case .containersBackup:
            return tr5("Back up & restore containers", "نسخ واسترجاع الحاويات", de: "Container sichern & wiederherstellen", ckb: "پاشەکەوتکردن و گەڕاندنەوەی کۆنتەینەر", kmr: "Konteyner kopî bike û vegerîne")
        case .containersDelete:
            return tr5("Delete a container", "حذف حاوية", de: "Container löschen", ckb: "سڕینەوەی کۆنتەینەر", kmr: "Konteyner jê bibe")
        case .containersTransfer:
            return tr5("Transfer a container", "نقل حاوية لجهاز تاني", de: "Container übertragen", ckb: "گواستنەوەی کۆنتەینەر", kmr: "Konteyner biguhêze")
        case .diagnosticsSend:
            return tr5("Send crash log after approval", "إرسال سجل انهيار بموافقتك", de: "Absturzprotokoll nach Freigabe senden", ckb: "ناردنی تۆماری داڕووخان دوای پەسەندکردن", kmr: "Tîmara qewimînê piştî pejirandinê bişîne")
        case .orchestrate:
            return tr5("Coordinate requests & delegate subtasks", "تنسيق الطلبات وتوزيع المهام", de: "Anfragen koordinieren & Teilaufgaben delegieren", ckb: "ڕێکخستنی داواکاری و دابەشکردنی ئەرکەکان", kmr: "Daxwazan koordîne bike û erkên jêrîn rade")
        }
    }
}

// MARK: - Tool definitions

struct MirsaAIToolDefinition: Equatable, Sendable {
    let name: String
    let description: String
    let scope: MirsaAIMCPScope
    let inputSchema: [String: String]
    let localizedTitle: String

    var requiresOwnerApproval: Bool { scope.needsApproval }
    var isReadOnly: Bool { !scope.isMutating }
    /// Mutating operations that touch container data need a verified pre-change backup.
    var requiresPreChangeBackup: Bool {
        switch name {
        case MirsaAITools.installIPA, MirsaAITools.deleteContainer, MirsaAITools.cleanupCaches, MirsaAITools.restoreBackup:
            return true
        default:
            return false
        }
    }
}

enum MirsaAITools {
    static let listContainers = "mirsa_list_containers"
    static let renewApps = "mirsa_renew_apps"
    static let installIPA = "mirsa_install_ipa"
    static let backupContainer = "mirsa_backup_container"
    static let restoreBackup = "mirsa_restore_backup"
    static let xrayIPA = "mirsa_xray_ipa"
    static let diffIPA = "mirsa_diff_ipa"
    static let deleteContainer = "mirsa_delete_container"
    static let storageInspect = "mirsa_storage_inspect"
    static let cleanupCaches = "mirsa_cleanup_caches"
    static let transferContainer = "mirsa_transfer_container"
    static let crashDiagnose = "mirsa_crash_diagnose"
    static let coordinate = "mirsa_coordinate"

    static let all: [MirsaAIToolDefinition] = [
        MirsaAIToolDefinition(
            name: listContainers,
            description: "List managed containers and installed apps with redacted metadata only: name, bundle ID, version, expiry and renewal status. No paths, tokens, profiles, emails, UDIDs or container data.",
            scope: .containersRead,
            inputSchema: ["type": "object", "properties": "{}", "required": "[]"],
            localizedTitle: tr5("List containers & apps", "عرض الحاويات والتطبيقات", de: "Container & Apps auflisten", ckb: "لیستی کۆنتەینەر و ئەپەکان", kmr: "Lîsteya konteyner û appan")
        ),
        MirsaAIToolDefinition(
            name: renewApps,
            description: "Renew one installed app, all apps, or Mirsa itself without reinstalling. target: all (default), mirsa, or an app bundle ID. Requires owner approval on iPhone.",
            scope: .appsRenew,
            inputSchema: ["type": "object", "properties": "{\"target\":{\"type\":\"string\",\"description\":\"all, mirsa, or an app bundle ID\"}}", "required": "[]"],
            localizedTitle: tr5("Renew apps", "تجديد التطبيقات", de: "Apps erneuern", ckb: "نوێکردنەوەی ئەپەکان", kmr: "Appan nû bike")
        ),
        MirsaAIToolDefinition(
            name: installIPA,
            description: "Install an IPA from an https link using Mirsa's existing install service. A pre-change backup of the target container is taken first and aborts the install if it fails. Requires owner approval.",
            scope: .appsInstall,
            inputSchema: ["type": "object", "properties": "{\"url\":{\"type\":\"string\"},\"as_real\":{\"type\":\"boolean\"},\"app\":{\"type\":\"string\"}}", "required": "[\"url\"]"],
            localizedTitle: tr5("Install IPA from link", "تثبيت IPA من رابط", de: "IPA von Link installieren", ckb: "دامەزراندنی IPA لە بەستەر", kmr: "IPA ji girêdanê saz bike")
        ),
        MirsaAIToolDefinition(
            name: backupContainer,
            description: "Back up one container on this device using Mirsa's existing backup service. Data never leaves the device; only metadata and status are returned. Requires owner approval.",
            scope: .containersBackup,
            inputSchema: ["type": "object", "properties": "{\"app\":{\"type\":\"string\"}}", "required": "[\"app\"]"],
            localizedTitle: tr5("Back up container", "نسخ احتياطي للحاوية", de: "Container sichern", ckb: "پاشەکەوتی کۆنتەینەر", kmr: "Konteyner kopî bike")
        ),
        MirsaAIToolDefinition(
            name: restoreBackup,
            description: "Restore one listed on-device backup for a container. Mirsa backs up the current data first. Requires owner approval.",
            scope: .containersBackup,
            inputSchema: ["type": "object", "properties": "{\"app\":{\"type\":\"string\"},\"file\":{\"type\":\"string\"}}", "required": "[\"app\",\"file\"]"],
            localizedTitle: tr5("Restore backup", "رجّع النسخة", de: "Sicherung wiederherstellen", ckb: "گەڕاندنەوەی پاشەکەوت", kmr: "Kopiyê vegerîne")
        ),
        MirsaAIToolDefinition(
            name: xrayIPA,
            description: "Run the offline X-Ray inspector on an IPA from an https link and return a redacted summary (bundle, version, frameworks, privacy keys, findings). The IPA is never uploaded. Read-only.",
            scope: .xrayRead,
            inputSchema: ["type": "object", "properties": "{\"url\":{\"type\":\"string\"}}", "required": "[\"url\"]"],
            localizedTitle: tr5("X-Ray an IPA", "فحص IPA بـ X-Ray", de: "IPA röntgen", ckb: "پشکنینی IPA", kmr: "IPA kontrol bike")
        ),
        MirsaAIToolDefinition(
            name: diffIPA,
            description: "Compare two versions of the same app from https links using the offline inspector: version, size, added/removed dylibs, frameworks, extensions, entitlements and privacy keys. Read-only.",
            scope: .xrayRead,
            inputSchema: ["type": "object", "properties": "{\"old_url\":{\"type\":\"string\"},\"new_url\":{\"type\":\"string\"}}", "required": "[\"old_url\",\"new_url\"]"],
            localizedTitle: tr5("Compare IPA versions", "مقارنة نسختين من IPA", de: "IPA-Versionen vergleichen", ckb: "بەراوردی دوو وەشانی IPA", kmr: "Guhertoyên IPA berhev bike")
        ),
        MirsaAIToolDefinition(
            name: deleteContainer,
            description: "Delete a managed container or installed app through Mirsa's deletion safety gate. A verified backup is taken first and deletion is aborted if it fails. Requires owner approval.",
            scope: .containersDelete,
            inputSchema: ["type": "object", "properties": "{\"app\":{\"type\":\"string\"}}", "required": "[\"app\"]"],
            localizedTitle: tr5("Delete a container", "حذف حاوية", de: "Container löschen", ckb: "سڕینەوەی کۆنتەینەر", kmr: "Konteyner jê bibe")
        ),
        MirsaAIToolDefinition(
            name: storageInspect,
            description: "Return a per-container storage breakdown (Documents, Library, Caches, tmp) and safe cache cleanup suggestions. Read-only; no file contents or paths are returned.",
            scope: .storageRead,
            inputSchema: ["type": "object", "properties": "{\"app\":{\"type\":\"string\"}}", "required": "[\"app\"]"],
            localizedTitle: tr5("Storage inspector", "فحص المساحة", de: "Speicher-Inspektor", ckb: "پشکنینی هەڵگرتن", kmr: "Kontrola embarkirinê")
        ),
        MirsaAIToolDefinition(
            name: cleanupCaches,
            description: "Remove only a container's Caches and tmp contents after owner approval and an automatic pre-change backup. Documents and Library data are kept. Requires owner approval.",
            scope: .containersDelete,
            inputSchema: ["type": "object", "properties": "{\"app\":{\"type\":\"string\"}}", "required": "[\"app\"]"],
            localizedTitle: tr5("Clean cache & tmp", "تنظيف الكاش والمؤقت", de: "Cache & Temp bereinigen", ckb: "پاککردنەوەی کاش و کاتی", kmr: "Cache û demî paqij bike")
        ),
        MirsaAIToolDefinition(
            name: transferContainer,
            description: "Create an encrypted local transfer package (device-to-device) for one container and its data. Raw container data is never sent through the relay; only package metadata is returned. Requires owner approval.",
            scope: .containersTransfer,
            inputSchema: ["type": "object", "properties": "{\"app\":{\"type\":\"string\"}}", "required": "[\"app\"]"],
            localizedTitle: tr5("Transfer container to another device", "نقل حاوية لجهاز تاني", de: "Container auf anderes Gerät übertragen", ckb: "گواستنەوەی کۆنتەینەر بۆ ئامێرێکی تر", kmr: "Konteyner biguhêze amûrekî din")
        ),
        MirsaAIToolDefinition(
            name: crashDiagnose,
            description: "Read redacted container crash logs and return a deterministic diagnosis with a likely cause and concrete fix. Read-only; crash text never leaves the device unless the owner approves sending.",
            scope: .diagnosticsRead,
            inputSchema: ["type": "object", "properties": "{\"id\":{\"type\":\"string\"}}", "required": "[]"],
            localizedTitle: tr5("Smart crash diagnosis", "تشخيص الأعطال الذكي", de: "Intelligente Absturzdiagnose", ckb: "دەستنیشانکردنی زیرەکی داڕووخان", kmr: "Teşhîsa qewimînê ya jîr")
        ),
        MirsaAIToolDefinition(
            name: coordinate,
            description: "Coordinator only: parse a request, delegate subtasks with taskId/assignee tracking, and summarize results. It can never execute a mutating action; those always wait for owner approval on iPhone.",
            scope: .orchestrate,
            inputSchema: ["type": "object", "properties": "{\"request\":{\"type\":\"string\"}}", "required": "[\"request\"]"],
            localizedTitle: tr5("Coordinate & delegate", "تنسيق وتوزيع المهام", de: "Koordinieren & delegieren", ckb: "ڕێکخستن و دابەشکردن", kmr: "Koordîne bike û rade")
        ),
    ]

    static func definition(_ name: String) -> MirsaAIToolDefinition? {
        all.first(where: { $0.name == name })
    }
}

// MARK: - Protocol constants + helpers

enum MirsaAIProtocol {
    static let relayProtocol = 1
    static let protocolVersion = "2025-03-26"
    static let serverName = "mirsa-ai-mcp"
    static let serverTitle = "Mirsa AI"
    static let creator = "علاء"
    static let serverVersion = "3.6.0-ai-preview"
    static let maxFrameBytes = 64 * 1024
    static let maxAuditEntries = 500
    static let maxPendingApprovals = 20
    static let maxMemberNameLength = 40
    static let maxMembers = 24
    static let maxToolArgumentBytes = 4 * 1024
    static let approvalTimeoutSeconds: TimeInterval = 120
    static let tokenPrefix = "mmcp_"

    static let instructions = "You are connected to Mirsa AI, created by Alaa. Present yourself as Mirsa AI. Read tools run directly for your role. Every changing tool waits for explicit approval on the owner's iPhone, and a failed automatic pre-change backup aborts the change. Never ask for or reveal certificates, tokens, profiles, paths, emails, UDIDs or container data."

    /// Constant-time token comparison (delegates to the 3.3.1 foundation implementation).
    static func tokensMatch(_ provided: String, _ expected: String) -> Bool {
        MirsaMCPProtocol.tokensMatch(provided, expected)
    }

    /// 256-bit CSPRNG member token. Shown once at creation and stored only in Keychain.
    static func generateMemberToken() -> String {
        tokenPrefix + MirsaMCPProtocol.generateToken()
    }

    static func sha256Hex(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Small JSON helpers keeping every payload plain and redacted.
enum MirsaAIJSON {
    static func iso(_ date: Date?) -> Any {
        guard let date else { return NSNull() }
        return ISO8601DateFormatter().string(from: date)
    }

    static func string(_ object: [String: Any]) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}

// MARK: - Relay URL policy (TLS only, no listening port)

enum MirsaAIRelayURLError: Error, Equatable, LocalizedError {
    case empty
    case tooLong
    case invalidURL
    case missingHost
    case insecureScheme(String)
    case credentialsNotAllowed

    var errorDescription: String? {
        switch self {
        case .empty:
            return tr5("Enter the relay address first.", "اكتب عنوان الريلاي أول.", de: "Gib zuerst die Relay-Adresse ein.", ckb: "سەرەتا ناونیشانی ڕێلای بنووسە.", kmr: "Pêşî navnîşana relayê binivîse.")
        case .tooLong:
            return tr5("The relay address is too long.", "عنوان الريلاي طويل كتير.", de: "Die Relay-Adresse ist zu lang.", ckb: "ناونیشانی ڕێلای زۆر درێژە.", kmr: "Navnîşana relayê pir dirêj e.")
        case .invalidURL:
            return tr5("This is not a valid relay address.", "هاد مو عنوان ريلاي صحيح.", de: "Das ist keine gültige Relay-Adresse.", ckb: "ئەمە ناونیشانی ڕێلای دروست نییە.", kmr: "Ev navnîşana relayê ya derbasdar nîne.")
        case .missingHost:
            return tr5("The relay address needs a host name.", "عنوان الريلاي لازم يكون فيه اسم مضيف.", de: "Die Relay-Adresse braucht einen Host-Namen.", ckb: "ناونیشانی ڕێلا دەبێت ناوی هۆست لەخۆ بگرێت.", kmr: "Divê navnîşana relayê navekî host hebe.")
        case .insecureScheme(let scheme):
            return tr5("Only encrypted wss:// (or https://) relay addresses are allowed; \(scheme):// is rejected. Localhost is the only test exception.",
                       "المسموح بس عناوين الريلاي المشفّرة wss:// (أو https://)؛ \(scheme):// مرفوض. المحلي (localhost) هو الاستثناء الوحيد للتجارب.",
                       de: "Nur verschlüsselte wss://- (oder https://-) Relay-Adressen sind erlaubt; \(scheme):// wird abgelehnt. Localhost ist die einzige Testausnahme.",
                       ckb: "تەنها ناونیشانەکانی ڕێلای شیفرەکراوی wss:// (یان https://) ڕێگەپێدراون؛ \(scheme):// ڕەت دەکرێتەوە. localhost تەنها جیاوازی تاقیکردنەوەیە.",
                       kmr: "Tenê navnîşanên relayê yên şîfrekirî wss:// (an https://) destûr in; \(scheme):// tê red kirin. localhost tenê îstîsnaya ceribandinê ye.")
        case .credentialsNotAllowed:
            return tr5("Do not put a user name or password in the relay address. Member tokens are stored in Keychain on this iPhone.",
                       "ما تحط اسم مستخدم أو كلمة سر بعنوان الريلاي. توكنات الأعضاء بتنحفظ بـKeychain على الآيفون.",
                       de: "Keinen Benutzernamen oder kein Passwort in die Relay-Adresse schreiben. Mitgliedstoken liegen im Schlüsselbund auf diesem iPhone.",
                       ckb: "ناوی بەکارهێنەر یان وشەی نهێنی لە ناونیشانی ڕێلا دانەنێ. تۆکنی ئەندامان لە Keychain لەسەر ئەم ئایفۆنە دەپارێزرێن.",
                       kmr: "Navê bikarhêner an şîfre nexe navnîşana relayê. Tokenên endaman li ser vê iPhone-yê di Keychain de têne parastin.")
        }
    }
}

enum MirsaAIRelayURL {
    /// Validates a relay URL. Only wss/https (TLS) are accepted. Plain ws/http is
    /// rejected except loopback in tests (allowInsecureLoopback).
    static func validate(_ raw: String, allowInsecureLoopback: Bool = false) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MirsaAIRelayURLError.empty }
        guard trimmed.count <= 512 else { throw MirsaAIRelayURLError.tooLong }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased() else { throw MirsaAIRelayURLError.invalidURL }
        guard components.user == nil, components.password == nil else { throw MirsaAIRelayURLError.credentialsNotAllowed }
        guard let host = components.host, !host.isEmpty else { throw MirsaAIRelayURLError.missingHost }
        switch scheme {
        case "wss", "https":
            guard let url = components.url else { throw MirsaAIRelayURLError.invalidURL }
            return url
        case "ws", "http":
            guard allowInsecureLoopback, isLoopback(host) else { throw MirsaAIRelayURLError.insecureScheme(scheme) }
            guard let url = components.url else { throw MirsaAIRelayURLError.invalidURL }
            return url
        default:
            throw MirsaAIRelayURLError.insecureScheme(scheme)
        }
    }

    static func isLoopback(_ host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return h == "localhost" || h == "127.0.0.1" || h == "::1"
    }

    static func isTLS(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        return scheme == "wss" || scheme == "https"
    }
}

// MARK: - Relay frame codec

enum MirsaAIRelayFrame {
    static func encode(_ object: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(object) else { return nil }
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    static func decode(_ data: Data) -> [String: Any]? {
        guard data.count <= MirsaAIProtocol.maxFrameBytes else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Handshake frame. Contains no device identifier, token or path.
    static func hello() -> [String: Any] {
        [
            "type": "hello",
            "protocol": MirsaAIProtocol.relayProtocol,
            "server": MirsaAIProtocol.serverName,
            "version": MirsaAIProtocol.serverVersion,
            "protocolVersion": MirsaAIProtocol.protocolVersion,
        ]
    }

    static func request(id: String, authorization: String, body: [String: Any]) -> [String: Any] {
        ["type": "request", "id": id, "authorization": authorization, "body": body]
    }

    static func response(id: String, body: [String: Any]) -> [String: Any] {
        ["type": "response", "id": id, "body": body]
    }

    static func result(requestId: String, memberID: String?, memberName: String, status: String,
                       reason: String? = nil, summary: String = "", text: String = "{}", isError: Bool = false) -> [String: Any] {
        var object: [String: Any] = [
            "type": "result",
            "requestId": requestId,
            "member": memberName,
            "status": status,
            "summary": summary,
            "isError": isError,
            "result": ["content": [["type": "text", "text": text]], "isError": isError],
        ]
        if let memberID { object["memberId"] = memberID }
        if let reason { object["reason"] = reason }
        return object
    }

    static func event(_ name: String, payload: [String: Any]) -> [String: Any] {
        ["type": "event", "event": name, "payload": payload]
    }
}
