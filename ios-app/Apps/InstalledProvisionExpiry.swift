import Foundation

/// Reads ExpirationDate from a CMS-wrapped embedded.mobileprovision.
/// Bulk renew treats a missing, unreadable, or already-expired date as failure.
enum InstalledProvisionExpiry {
    struct Profile: Equatable {
        var expires: Date
        var uuid: String?
    }

    enum Verdict: Equatable {
        case renewed(Date)
        case failed(String)
    }

    static func parse(_ data: Data) -> Profile? {
        guard !data.isEmpty, data.count <= 1024 * 1024,
              let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<?xml"),
              let end = text.range(of: "</plist>") else { return nil }
        let xml = String(text[start.lowerBound..<end.upperBound])
        guard let xmlData = xml.data(using: .isoLatin1),
              let plist = try? PropertyListSerialization.propertyList(from: xmlData, format: nil) as? [String: Any],
              let expires = plist["ExpirationDate"] as? Date else { return nil }
        return Profile(expires: expires, uuid: plist["UUID"] as? String)
    }

    /// Success requires a readable future expiry from the installed profile.
    /// An installer-reported date is never enough on its own.
    static func verdict(expires: Date?, now: Date = Date()) -> Verdict {
        guard let expires, expires.timeIntervalSince1970.isFinite else {
            return .failed(tr5(
                "Could not read the expiry date from embedded.mobileprovision.",
                "ما قدرنا نقرأ تاريخ الانتهاء من embedded.mobileprovision.",
                de: "Das Ablaufdatum in embedded.mobileprovision konnte nicht gelesen werden.",
                ckb: "نەتوانرا بەرواری بەسەرچوون لە embedded.mobileprovision بخوێندرێتەوە.",
                kmr: "Dîroka bidawîbûnê ji embedded.mobileprovision nehat xwendin."))
        }
        guard expires > now else {
            return .failed(tr5(
                "The installed profile is already expired.",
                "البروفايل المثبّت منتهي أصلاً.",
                de: "Das installierte Profil ist bereits abgelaufen.",
                ckb: "پرۆفایلە دامەزراوەکە پێشتر بەسەرچووە.",
                kmr: "Profîla sazkirî jixwe bi dawî bûye."))
        }
        return .renewed(expires)
    }
}

/// Production reader: look up the installed bundle and parse its provision.
protocol InstalledProvisionReading: Sendable {
    func expiry(bundleID: String) throws -> Date
}

struct DeviceInstalledProvisionReader: InstalledProvisionReading {
    func expiry(bundleID: String) throws -> Date {
        try SideloadService.installedProvisionExpiry(bundleID: bundleID)
    }
}
