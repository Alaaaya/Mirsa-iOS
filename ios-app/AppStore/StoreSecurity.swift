import Foundation
import Security
import ApplePackage

enum MirsaStoreError: Error, Equatable, LocalizedError {
    case busy, signedOut, verificationRequired, invalidInput, freeAppsOnly
    case invalidVerificationCode, duplicateVerificationCode, verificationPasswordChanged
    case keychain(Int32), invalidPackage, untrustedURL, serviceUnavailable
    case licenseRequired, operationCancelled, macDownloadUnsupported
    var errorDescription: String? {
        switch self {
        case .macDownloadUnsupported:
            return storeText("Mac downloads are not supported yet", "تنزيل تطبيقات Mac مو مدعوم لسه",
                             de: "Mac-Downloads werden noch nicht unterstützt",
                             ckb: "داگرتنی ئەپەکانی Mac هێشتا پشتگیری ناکرێت",
                             kmr: "Daxistina sepanên Mac hê nayê piştgirîkirin")
        case .busy: return "Another App Store operation is still running."
        case .signedOut: return "Sign in to your Apple Account first."
        case .verificationRequired: return "Enter the six-digit verification code from Apple."
        case .invalidVerificationCode: return "Enter a six-digit verification code. No request was sent to Apple."
        case .duplicateVerificationCode: return "This code was already submitted. Enter a new code or cancel and start over. No request was sent to Apple."
        case .verificationPasswordChanged: return "The password changed during verification. Cancel and sign in again. No request was sent to Apple."
        case .invalidInput: return "Check the email, country, app or version ID."
        case .freeAppsOnly: return "Only apps confirmed free in this account's store can be acquired."
        case .keychain: return "The device Keychain is unavailable. Unlock the device and try again."
        case .invalidPackage: return "Apple returned a package that does not match the requested app or version."
        case .untrustedURL: return "The download did not use a trusted Apple HTTPS address."
        case .serviceUnavailable: return "Apple could not complete the request. Check your connection, account region and App Store terms, then try again."
        case .licenseRequired: return "This Apple Account does not own this app. Acquire its free license first."
        case .operationCancelled: return "The App Store operation was cancelled."
        }
    }
}

enum MirsaStoreSessionError: Error, Equatable, LocalizedError {
    case verificationRequired, sessionExpired, downloadFailed
    var errorDescription: String? {
        switch self {
        case .verificationRequired:
            return storeText("Apple needs a verification code. Enter the code you received.",
                             "آبل بدها رمز التحقق. اكتب الرمز اللي وصلك.",
                             de: "Apple benötigt einen Bestätigungscode. Gib den Code ein, den du erhalten hast.",
                             ckb: "ئەپڵ پێویستی بە کۆدی پشتڕاستکردنەوەیە. ئەو کۆدە بنووسە کە پێت گەیشتووە.",
                             kmr: "Apple koda piştrastkirinê dixwaze. Koda ku te wergirtiye binivîse.")
        case .sessionExpired:
            return storeText("Your session expired. Sign in again.", "انتهت الجلسة. سجّل دخول من جديد.",
                             de: "Deine Sitzung ist abgelaufen. Melde dich erneut an.",
                             ckb: "دانیشتنەکەت بەسەرچوو. دووبارە بچۆ ژوورەوە.",
                             kmr: "Danişîna te qediya. Dîsa têkeve.")
        case .downloadFailed:
            return storeText("Could not download. Try again in a moment.", "تعذّر التنزيل. جرّب بعد شوي.",
                             de: "Download fehlgeschlagen. Versuche es gleich noch einmal.",
                             ckb: "داگرتن سەرکەوتوو نەبوو. کەمێکی تر هەوڵ بدەرەوە.",
                             kmr: "Daxistin bi ser neket. Piştî demekê dîsa biceribîne.")
        }
    }
}

/// Finite actions only. Never display arbitrary commerce dialogs or URLs.
enum MirsaStoreCommerceError: Error, Equatable, LocalizedError {
    case termsRequired, accountSetupRequired, subscriptionRequired
    case accountRegionMismatch, appUnavailableInAccountRegion, temporarilyUnavailable

    /// A failed lookup is unknown, not proof that an app is absent.
    static func availability(accountCountry: String, requestedCountry: String?, catalogPresent: Bool?) -> Self {
        if let requestedCountry, !requestedCountry.isEmpty,
           requestedCountry.uppercased() != accountCountry.uppercased() { return .accountRegionMismatch }
        if catalogPresent == false { return .appUnavailableInAccountRegion }
        return .temporarilyUnavailable
    }

    var errorDescription: String? {
        switch self {
        case .termsRequired:
            return storeText("Open the App Store and accept Apple's updated terms, then try again.",
                             "افتح App Store ووافق على شروط Apple الجديدة، وبعدها جرّب من جديد.",
                             de: "Öffne den App Store und akzeptiere Apples neue Bedingungen. Versuche es danach erneut.",
                             ckb: "App Store بکەرەوە و مەرجە نوێکانی Apple قبوڵ بکە، پاشان دووبارە هەوڵ بدەرەوە.",
                             kmr: "App Store veke û şertên nû yên Apple qebûl bike, paşê dîsa biceribîne.")
        case .accountSetupRequired:
            return storeText("Open the App Store and complete your account review or billing setup, then try again.",
                             "افتح App Store وكمّل مراجعة حسابك أو إعدادات الدفع، وبعدها جرّب من جديد.",
                             de: "Öffne den App Store und schließe die Kontoüberprüfung oder Zahlungseinrichtung ab. Versuche es danach erneut.",
                             ckb: "App Store بکەرەوە و پێداچوونەوەی ئەکاونت یان ڕێکخستنی پارەدان تەواو بکە، پاشان دووبارە هەوڵ بدەرەوە.",
                             kmr: "App Store veke û kontrola hesabê an mîhengên dayînê temam bike, paşê dîsa biceribîne.")
        case .subscriptionRequired:
            return storeText("Apple requires an active Apple Arcade subscription for this app.",
                             "هالتطبيق بده اشتراك Apple Arcade فعّال حسب رد Apple.",
                             de: "Apple verlangt für diese App ein aktives Apple Arcade-Abonnement.",
                             ckb: "بەپێی وەڵامی Apple، ئەم ئەپە پێویستی بە بەشدارییەکی چالاکی Apple Arcade هەیە.",
                             kmr: "Li gorî Apple, ji bo vê sepanê abonetiyeke çalak a Apple Arcade pêwîst e.")
        case .accountRegionMismatch:
            return storeText("Your Apple Account region differs from the requested store. Choose an app in your account's store.",
                             "منطقة حساب Apple غير منطقة المتجر المطلوب. اختار التطبيق من متجر حسابك.",
                             de: "Die Region deines Apple Accounts stimmt nicht mit dem angefragten Store überein. Wähle die App im Store deines Accounts.",
                             ckb: "ناوچەی ئەکاونتی Apple لە فرۆشگای داواکراو جیاوازە. ئەپەکە لە فرۆشگای ئەکاونتەکەت هەڵبژێرە.",
                             kmr: "Herêma hesabê Apple ji firoşgeha daxwazkirî cuda ye. Sepanê ji firoşgeha hesabê xwe hilbijêre.")
        case .appUnavailableInAccountRegion:
            return storeText("This app is not available in your Apple Account's store.",
                             "هالتطبيق مو متوفر بمتجر منطقة حساب Apple تبعك.",
                             de: "Diese App ist im Store deines Apple Accounts nicht verfügbar.",
                             ckb: "ئەم ئەپە لە فرۆشگای ناوچەی ئەکاونتی Apple بەردەست نییە.",
                             kmr: "Ev sepan li firoşgeha herêma hesabê te yê Apple berdest nîne.")
        case .temporarilyUnavailable:
            return storeText("Apple could not provide this app right now. Try again later.",
                             "Apple ما قدرت توفّر هالتطبيق هلّق. جرّب بعدين.",
                             de: "Apple konnte diese App gerade nicht bereitstellen. Versuche es später erneut.",
                             ckb: "Apple ئێستا نەیتوانی ئەم ئەپە دابین بکات. دواتر هەوڵ بدەرەوە.",
                             kmr: "Apple niha nikarî vê sepanê peyda bike. Paşê dîsa biceribîne.")
        }
    }
}

enum MirsaStoreReauthentication {
    @TaskLocal static var report: (@Sendable () -> Void)?
    static var message: String {
        storeText("Renewing sign-in…", "جارٍ تجديد تسجيل الدخول…",
                  de: "Anmeldung wird erneuert…", ckb: "چوونەژوورەوە نوێ دەکرێتەوە…", kmr: "Têketin tê nûkirin…")
    }
}

/// Apple's buyProduct (free licence) replied with its "sign in" / password-token answer.
/// For a first-time Get this is Apple asking to confirm the account password (the same
/// prompt the App Store shows), not a dead session: owned apps still download with it.
/// The saved session is therefore kept and the user only re-enters the password.
struct MirsaStorePurchaseAuthorization: Error, Equatable, LocalizedError {
    var errorDescription: String? {
        storeText("Apple asks you to confirm your Apple Account password before getting this app for the first time. You stay signed in and nothing is bought.",
                  "أبل بدها تتأكد من كلمة سر حساب Apple قبل ما تاخد هالتطبيق لأول مرة. بتضل مسجّل دخول وما في شي بينشرى.",
                  de: "Apple möchte das Passwort deines Apple Accounts bestätigen, bevor du diese App zum ersten Mal lädst. Du bleibst angemeldet und es wird nichts gekauft.",
                  ckb: "ئەپڵ دەیەوێت وشەی نهێنی ئەکاونتی Apple پشتڕاست بکەیتەوە پێش وەرگرتنی ئەم ئەپە بۆ یەکەمجار. لە ژوورەوە دەمێنیتەوە و هیچ شتێک ناکڕدرێت.",
                  kmr: "Apple dixwaze şîfreya hesabê te yê Apple piştrast bike berî ku tu vê sepanê cara yekem bigirî. Tu têketî dimînî û tiştek nayê kirîn.")
    }
}

protocol MirsaStoreVault {
    func read(_ key: String) throws -> Data?
    func write(_ data: Data, key: String) throws
    func remove(_ key: String) throws
}

/// Separate service from signing accounts. No shared group, synchronization or file fallback.
struct MirsaStoreKeychain: MirsaStoreVault {
    private let service = "com.alaa.mirsa.appstore.private"
    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: key,
         kSecAttrSynchronizable as String: false]
    }
    func read(_ key: String) throws -> Data? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw MirsaStoreError.keychain(status)
        }
        return data
    }
    func write(_ data: Data, key: String) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: (key == "reauth" || key.hasSuffix(".reauth"))
                ? kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                : kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemUpdate(query(key) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = query(key)
            attributes.forEach { add[$0.key] = $0.value }
            let added = SecItemAdd(add as CFDictionary, nil)
            guard added == errSecSuccess else { throw MirsaStoreError.keychain(added) }
        } else if status != errSecSuccess { throw MirsaStoreError.keychain(status) }
    }
    func remove(_ key: String) throws {
        let status = SecItemDelete(query(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw MirsaStoreError.keychain(status)
        }
    }
}

enum MirsaStorePolicy {
    static func country(_ value: String) throws -> String {
        let value = value.uppercased()
        guard value.utf8.count == 2, value.utf8.allSatisfy({ (65...90).contains($0) }) else {
            throw MirsaStoreError.invalidInput
        }
        return value
    }
    static func version(_ value: String?) throws -> String? {
        guard let value, !value.isEmpty else { return nil }
        guard value.utf8.count <= 20, value.utf8.allSatisfy({ (48...57).contains($0) }),
              UInt64(value) != nil, UInt64(value) != 0 else { throw MirsaStoreError.invalidInput }
        return value
    }
    static func requireFree(_ price: Double?) throws {
        guard let price, price.isFinite, price == 0 else { throw MirsaStoreError.freeAppsOnly }
    }
    static func downloadURL(_ url: URL) throws {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              ["apple.com", "mzstatic.com", "cdn-apple.com"].contains(where: {
                  host == $0 || host.hasSuffix("." + $0)
              }) else { throw MirsaStoreError.untrustedURL }
    }
    static func archivePath(_ path: String) throws {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"),
              !parts.contains(".."), !parts.contains("."), !path.contains("\0") else {
            throw MirsaStoreError.invalidPackage
        }
    }
}

/// Safe structured diagnostics from the authentication boundary only.
struct MirsaStoreAuthDiagnostic: Error, LocalizedError, Sendable {
    let stage: AuthenticationServiceError.Stage
    let transport: Bool
    let httpStatus: Int?
    let appleCode: String?
    let appleMessage: String?
    let loginPhase: AuthenticationServiceError.LoginPhase?
    let responseMessage: AuthenticationServiceError.ResponseMessage?
    let failureState: AuthenticationServiceError.FailureState?
    let networkCode: Int?

    init(_ error: AuthenticationServiceError) {
        stage = error.stage; transport = error.transport; httpStatus = error.httpStatus; appleCode = error.appleCode
        appleMessage = error.message; networkCode = error.networkCode
        loginPhase = error.loginPhase; responseMessage = error.responseMessage; failureState = error.failureState
    }

    var errorDescription: String? {
        // Stable stage names make owner reports comparable in every app language.
        let step: String
        switch stage {
        case .bag: step = tr("Store configuration", "إعداد المتجر", ckb: "ڕێکخستنی فرۆشگا", kmr: "Mîhengên firoşgehê")
        case .sapCertificate: step = tr("Apple security certificate", "شهادة أمان Apple", ckb: "بڕوانامەی پاراستنی Apple", kmr: "Sertîfîkaya ewlehiya Apple")
        case .sapSetup: step = tr("Apple security setup", "تجهيز أمان Apple", ckb: "ئامادەکردنی پاراستنی Apple", kmr: "Amadekirina ewlehiya Apple")
        case .sapValidation: step = tr("Apple security validation", "التحقق من أمان Apple", ckb: "پشکنینی پاراستنی Apple", kmr: "Piştrastkirina ewlehiya Apple")
        case .signing: step = tr("Login security preparation", "تجهيز أمان تسجيل الدخول", ckb: "ئامادەکردنی پاراستنی چوونەژوورەوە", kmr: "Amadekirina ewlehiya têketinê")
        case .authentication: step = tr("Apple sign-in response", "رد Apple على تسجيل الدخول", ckb: "وەڵامی Apple بۆ چوونەژوورەوە", kmr: "Bersiva Apple ji bo têketinê")
        }
        var fields = [step + " [" + stage.rawValue + "]"]
        if transport { fields.append(tr("Connection failed before an HTTP response", "الاتصال فشل قبل ما يوصل رد", ckb: "پەیوەندی پێش گەیشتنی وەڵام شکستی هێنا", kmr: "Pêwendî berî bersivê têk çû")) }
        if let httpStatus { fields.append("HTTP " + String(httpStatus)) }
        if let appleCode { fields.append("Apple " + appleCode) }
        if let networkCode { fields.append("Network " + String(networkCode)) }
        if let loginPhase { fields.append("Phase " + loginPhase.rawValue) }
        if let failureState { fields.append("failureType " + (appleCode ?? failureState.rawValue)) }
        if let responseMessage { fields.append("customerMessage " + responseMessage.rawValue) }
        if loginPhase == .verificationCode, responseMessage == .configurator {
            fields.append(tr("Apple did not complete verification. Check your password and use the latest code.",
                             "Apple ما كملت التحقق. تأكد من كلمة السر واكتب آخر رمز وصلك.",
                             ckb: "Apple پشتڕاستکردنەوەی تەواو نەکرد. وشەی نهێنی و نوێترین کۆد بپشکنە.",
                             kmr: "Apple piştrastkirin temam nekir. Şîfre û koda herî nû kontrol bike."))
        }
        if let appleMessage { fields.append(appleMessage) }
        return fields.joined(separator: " · ")
    }
}
