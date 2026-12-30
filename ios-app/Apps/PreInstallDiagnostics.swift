import Foundation

/// Read-only pre-install diagnostics over the signing inputs available on the
/// device: certificate and provisioning-profile expiry, team ID consistency,
/// bundle ID consistency and whether the IPA already carries a signature.
///
/// Advisory only. Nothing here signs, installs, blocks or writes anything, and
/// local dates never prove that a certificate is trusted or unrevoked.
/// Pure Foundation so it can run on any thread and be unit-tested without UIKit.
enum PreInstallDiagnostics {
    /// Identities or profiles expiring within this many days are flagged.
    static let expiringSoonDays = 7
    /// Upper bound for parsing an embedded provisioning-profile plist.
    static let maximumProfileBytes = 512 * 1024

    enum Severity: String, Comparable, Sendable, CaseIterable {
        case ok, info, warning, error

        private var rank: Int {
            switch self {
            case .ok: return 0
            case .info: return 1
            case .warning: return 2
            case .error: return 3
            }
        }

        static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rank < rhs.rank }
    }

    enum Code: String, Equatable, Sendable {
        case certificateExpiryUnknown
        case certificateExpired
        case certificateExpiringSoon
        case certificateValid
        case profileExpiryUnknown
        case profileExpired
        case profileExpiringSoon
        case profileValid
        case teamIDUnknown
        case teamIDMatch
        case teamIDMismatch
        case bundleIDUnknown
        case bundleIDMatch
        case bundleIDWildcardMatch
        case bundleIDMismatch
        case signatureUnknown
        case unsignedApp
        case signedApp
    }

    struct Input: Equatable, Sendable {
        /// Reference time for every day count; injectable for tests.
        var now: Date
        /// Expiry reported for the saved signing certificate identity (the
        /// importer reports the earlier of certificate and profile).
        var certificateExpiry: Date?
        /// Expiry date of the provisioning profile itself, when parsed.
        var profileExpiry: Date?
        /// Team ID reported for the saved signing certificate identity.
        var certificateTeamID: String?
        /// Team ID declared by the provisioning profile.
        var profileTeamID: String?
        /// Bundle ID covered by the profile, without the team prefix
        /// (see `bundleID(fromApplicationIdentifier:)`); a trailing `*` is a wildcard.
        var profileBundleID: String?
        /// CFBundleIdentifier of the IPA being checked.
        var appBundleID: String?
        /// Whether the IPA already contains a code signature; nil = unknown.
        var isSigned: Bool?

        init(now: Date = Date(),
             certificateExpiry: Date? = nil,
             profileExpiry: Date? = nil,
             certificateTeamID: String? = nil,
             profileTeamID: String? = nil,
             profileBundleID: String? = nil,
             appBundleID: String? = nil,
             isSigned: Bool? = nil) {
            self.now = now
            self.certificateExpiry = certificateExpiry
            self.profileExpiry = profileExpiry
            self.certificateTeamID = certificateTeamID
            self.profileTeamID = profileTeamID
            self.profileBundleID = profileBundleID
            self.appBundleID = appBundleID
            self.isSigned = isSigned
        }
    }

    struct Finding: Equatable, Sendable {
        let code: Code
        let severity: Severity
        /// Days left for expiry findings; first value for identifier findings.
        let primary: String?
        /// Second value for mismatch findings (e.g. the profile's value).
        let secondary: String?

        init(_ code: Code, _ severity: Severity, primary: String? = nil, secondary: String? = nil) {
            self.code = code
            self.severity = severity
            self.primary = primary
            self.secondary = secondary
        }
    }

    struct Report: Equatable, Sendable {
        let findings: [Finding]
        let certificateDaysLeft: Int?
        let profileDaysLeft: Int?

        var worstSeverity: Severity { findings.map(\.severity).max() ?? .info }
        var hasErrors: Bool { findings.contains { $0.severity == .error } }
        var hasWarnings: Bool { findings.contains { $0.severity == .warning } }
        func finding(_ code: Code) -> Finding? { findings.first { $0.code == code } }
    }

    enum BundleIDMatch: Equatable, Sendable {
        case exact, wildcard, mismatch
    }

    // MARK: Days left

    /// Day count with the same convention as the rest of the app:
    /// `ceil(seconds / day)`, never negative (0 = expired or due within a day).
    static func daysLeft(until expiry: Date?, now: Date) -> Int? {
        guard let expiry else { return nil }
        return max(0, Int(ceil(expiry.timeIntervalSince(now) / 86_400)))
    }

    // MARK: Identifier helpers

    private static func trimmed(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// Team ID prefix of a profile application identifier
    /// (`TEAMID.com.example.*` -> `TEAMID`).
    static func teamID(fromApplicationIdentifier raw: String?) -> String? {
        guard let id = trimmed(raw), let dot = id.firstIndex(of: ".") else { return nil }
        let prefix = String(id[..<dot])
        guard !prefix.isEmpty, !prefix.contains("*") else { return nil }
        return prefix
    }

    /// Bundle ID part of a profile application identifier
    /// (`TEAMID.com.example.app` -> `com.example.app`, `TEAMID.*` -> `*`).
    static func bundleID(fromApplicationIdentifier raw: String?) -> String? {
        guard let id = trimmed(raw), let dot = id.firstIndex(of: ".") else { return nil }
        let rest = String(id[id.index(after: dot)...])
        return rest.isEmpty ? nil : rest
    }

    /// Compares the app's bundle ID with the profile's bundle scope.
    /// An exact match wins; a profile ending in `*` matches by prefix.
    static func matchBundleID(profile: String, app: String) -> BundleIDMatch {
        if app == profile { return .exact }
        if profile.hasSuffix("*") {
            let prefix = String(profile.dropLast())
            if app.hasPrefix(prefix) { return .wildcard }
        }
        return .mismatch
    }

    // MARK: Profile plist

    struct ProfileSummary: Equatable, Sendable {
        var name: String?
        var teamID: String?
        var applicationIdentifier: String?
        var expiration: Date?
        var created: Date?
        var allDevices: Bool
        var getTaskAllow: Bool?
        var deviceCount: Int
    }

    /// Reads the bounded XML plist embedded in a CMS-signed `.mobileprovision`.
    /// Same technique as the app's own embedded-profile reader; returns nil for
    /// anything larger than `maximumProfileBytes` or without an XML plist.
    static func profileSummary(from data: Data) -> ProfileSummary? {
        guard !data.isEmpty, data.count <= maximumProfileBytes,
              let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<?xml"),
              let end = text.range(of: "</plist>", range: start.upperBound..<text.endIndex),
              let xml = String(text[start.lowerBound..<end.upperBound]).data(using: .isoLatin1),
              let plist = try? PropertyListSerialization.propertyList(from: xml, options: [], format: nil) as? [String: Any]
        else { return nil }
        let entitlements = plist["Entitlements"] as? [String: Any] ?? [:]
        let applicationIdentifier = entitlements["application-identifier"] as? String
        let resolvedTeam = (entitlements["com.apple.developer.team-identifier"] as? String)
            ?? teamID(fromApplicationIdentifier: applicationIdentifier)
        return ProfileSummary(
            name: plist["Name"] as? String,
            teamID: trimmed(resolvedTeam),
            applicationIdentifier: trimmed(applicationIdentifier),
            expiration: plist["ExpirationDate"] as? Date,
            created: plist["CreationDate"] as? Date,
            allDevices: plist["ProvisionsAllDevices"] as? Bool ?? false,
            getTaskAllow: entitlements["get-task-allow"] as? Bool,
            deviceCount: (plist["ProvisionedDevices"] as? [Any])?.count ?? 0)
    }

    // MARK: Analyze

    static func analyze(_ input: Input) -> Report {
        var findings: [Finding] = []

        let certificateDaysLeft = daysLeft(until: input.certificateExpiry, now: input.now)
        if let expiry = input.certificateExpiry {
            if expiry <= input.now {
                findings.append(Finding(.certificateExpired, .error))
            } else if let days = certificateDaysLeft, days <= expiringSoonDays {
                findings.append(Finding(.certificateExpiringSoon, .warning, primary: String(days)))
            } else if let days = certificateDaysLeft {
                findings.append(Finding(.certificateValid, .ok, primary: String(days)))
            } else {
                findings.append(Finding(.certificateExpiryUnknown, .info))
            }
        } else {
            findings.append(Finding(.certificateExpiryUnknown, .info))
        }

        let profileDaysLeft = daysLeft(until: input.profileExpiry, now: input.now)
        if let expiry = input.profileExpiry {
            if expiry <= input.now {
                findings.append(Finding(.profileExpired, .error))
            } else if let days = profileDaysLeft, days <= expiringSoonDays {
                findings.append(Finding(.profileExpiringSoon, .warning, primary: String(days)))
            } else if let days = profileDaysLeft {
                findings.append(Finding(.profileValid, .ok, primary: String(days)))
            } else {
                findings.append(Finding(.profileExpiryUnknown, .info))
            }
        } else {
            findings.append(Finding(.profileExpiryUnknown, .info))
        }

        let certificateTeam = trimmed(input.certificateTeamID)
        let profileTeam = trimmed(input.profileTeamID)
        if let certificateTeam, let profileTeam {
            if certificateTeam == profileTeam {
                findings.append(Finding(.teamIDMatch, .ok, primary: certificateTeam))
            } else {
                findings.append(Finding(.teamIDMismatch, .error, primary: certificateTeam, secondary: profileTeam))
            }
        } else {
            findings.append(Finding(.teamIDUnknown, .info))
        }

        let appBundle = trimmed(input.appBundleID)
        let profileBundle = trimmed(input.profileBundleID)
        if let appBundle, let profileBundle {
            switch matchBundleID(profile: profileBundle, app: appBundle) {
            case .exact:
                findings.append(Finding(.bundleIDMatch, .ok, primary: appBundle))
            case .wildcard:
                findings.append(Finding(.bundleIDWildcardMatch, .ok, primary: appBundle, secondary: profileBundle))
            case .mismatch:
                findings.append(Finding(.bundleIDMismatch, .error, primary: appBundle, secondary: profileBundle))
            }
        } else {
            findings.append(Finding(.bundleIDUnknown, .info))
        }

        if let isSigned = input.isSigned {
            findings.append(isSigned ? Finding(.signedApp, .ok) : Finding(.unsignedApp, .warning))
        } else {
            findings.append(Finding(.signatureUnknown, .info))
        }

        return Report(findings: findings,
                      certificateDaysLeft: certificateDaysLeft,
                      profileDaysLeft: profileDaysLeft)
    }
}
