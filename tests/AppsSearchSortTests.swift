import Foundation
import XCTest
#if canImport(Mirsa)
@testable import Mirsa
#endif

/// Pure-logic tests for the Real Apps search, sort and signing-expiry buckets
/// (ios-app/Apps/AppsSearchSort.swift). Runs hosted in MirsaTests and portably
/// (iOS Simulator via scripts/test-multitask.py, or Linux swiftc).
final class AppsSearchSortTests: XCTestCase {
    private struct App: AppsSearchable, Equatable {
        var searchName: String
        var searchBundleIDs: [String]
        var searchDaysLeft: Int?
        var searchAddedAt: Date
    }

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func app(_ name: String, _ bundleID: String, days: Int? = nil, added: TimeInterval = 0,
                     installedBundleID: String? = nil) -> App {
        App(searchName: name,
            searchBundleIDs: [bundleID, installedBundleID].compactMap { $0 },
            searchDaysLeft: days,
            searchAddedAt: t0.addingTimeInterval(added))
    }

    // MARK: Search

    func testSearchMatchesNameCaseInsensitivelyAndTrimsTheQuery() {
        let apps = [app("WhatsApp", "net.whatsapp.WhatsApp"), app("Telegram", "ph.telegra.Telegraph"),
                    app("Instagram", "com.burbn.instagram")]
        XCTAssertEqual(AppsSearchSort.filter(apps, query: "  whats  ").map(\.searchName), ["WhatsApp"])
        XCTAssertEqual(AppsSearchSort.filter(apps, query: "INSTA").map(\.searchName), ["Instagram"])
    }

    func testSearchMatchesBundleID() {
        let apps = [app("Music", "com.spotify.client"), app("Notes", "com.apple.mobilenotes")]
        XCTAssertEqual(AppsSearchSort.filter(apps, query: " spotify ").map(\.searchName), ["Music"])
        XCTAssertEqual(AppsSearchSort.filter(apps, query: "COM.APPLE").map(\.searchName), ["Notes"])
    }

    func testSearchFindsNameMatchAndBundleIDMatchTogether() {
        let apps = [app("Music", "com.spotify.client"), app("Spotify Helper", "com.helper.x"),
                    app("Weather", "com.example.weather")]
        XCTAssertEqual(AppsSearchSort.filter(apps, query: "spotify").map(\.searchName),
                       ["Music", "Spotify Helper"])
    }

    func testSearchAlsoMatchesInstalledBundleIDSuffix() {
        let apps = [app("Game", "com.example.game", installedBundleID: "com.example.game.DEADBEEF")]
        XCTAssertEqual(AppsSearchSort.filter(apps, query: "deadbeef").count, 1)
    }

    func testEmptyOrWhitespaceQueryReturnsEveryAppInOrder() {
        let apps = [app("Bravo", "b.b"), app("Alpha", "a.a"), app("Charlie", "c.c")]
        XCTAssertEqual(AppsSearchSort.filter(apps, query: "").map(\.searchName), ["Bravo", "Alpha", "Charlie"])
        XCTAssertEqual(AppsSearchSort.filter(apps, query: "   \n\t ").map(\.searchName), ["Bravo", "Alpha", "Charlie"])
    }

    func testSearchWithNoMatchReturnsEmpty() {
        let apps = [app("Bravo", "b.b"), app("Alpha", "a.a")]
        XCTAssertTrue(AppsSearchSort.filter(apps, query: "zzz").isEmpty)
    }

    func testNormalizeFoldsArabicLetterVariants() {
        XCTAssertEqual(AppsSearchSort.normalize("أحمد"), "احمد")
        XCTAssertEqual(AppsSearchSort.normalize("إسلام"), "اسلام")
        XCTAssertEqual(AppsSearchSort.normalize("آية"), "ايه")
        XCTAssertEqual(AppsSearchSort.normalize("شاشة"), "شاشه")
        XCTAssertEqual(AppsSearchSort.normalize("موسيقى"), "موسيقي")
        XCTAssertEqual(AppsSearchSort.normalize("  مـوسيقى "), "موسيقي")
    }

    func testArabicSearchIgnoresAlefTaaMarbutaAlefMaksuraAndHarakat() {
        let apps = [app("أحمد", "com.example.ahmed"), app("الموسيقى", "com.example.music"),
                    app("شاشة", "com.example.screen")]
        XCTAssertEqual(AppsSearchSort.filter(apps, query: "احمد").map(\.searchName), ["أحمد"])
        XCTAssertEqual(AppsSearchSort.filter(apps, query: "موسيقي").map(\.searchName), ["الموسيقى"])
        XCTAssertEqual(AppsSearchSort.filter(apps, query: "شاشه").map(\.searchName), ["شاشة"])
        XCTAssertEqual(AppsSearchSort.filter(apps, query: "أَحْمَد").map(\.searchName), ["أحمد"])
    }

    // MARK: Sort

    func testNearestExpiryPutsSoonestFirstAndUnknownLast() {
        let apps = [app("Delta", "d.d", days: nil), app("Bravo", "b.b", days: 10),
                    app("Alpha", "a.a", days: 2), app("Charlie", "c.c", days: 5)]
        XCTAssertEqual(AppsSearchSort.sorted(apps, by: .nearestExpiry).map(\.searchName),
                       ["Alpha", "Charlie", "Bravo", "Delta"])
    }

    func testNearestExpiryBreaksTiesByName() {
        let apps = [app("zeta", "z.z", days: 2), app("Alpha", "a.a", days: 2), app("Beta", "b.b", days: 1)]
        XCTAssertEqual(AppsSearchSort.sorted(apps, by: .nearestExpiry).map(\.searchName),
                       ["Beta", "Alpha", "zeta"])
    }

    func testNearestExpiryKeepsEveryUnknownSortedByNameAtTheEnd() {
        let apps = [app("Zulu", "z.z", days: nil), app("Mike", "m.m", days: nil), app("Alpha", "a.a", days: 3)]
        XCTAssertEqual(AppsSearchSort.sorted(apps, by: .nearestExpiry).map(\.searchName),
                       ["Alpha", "Mike", "Zulu"])
    }

    func testNameSortIsCaseInsensitiveAlphabetical() {
        let apps = [app("banana", "b.b", days: 1), app("Apple", "a.a", days: 9), app("cherry", "c.c", days: 4)]
        XCTAssertEqual(AppsSearchSort.sorted(apps, by: .name).map(\.searchName), ["Apple", "banana", "cherry"])
    }

    func testRecentlyAddedPutsNewestFirstAndBreaksTiesByName() {
        let apps = [app("Old", "o.o", added: 0), app("New", "n.n", added: 50),
                    app("Mid", "m.m", added: 20), app("TwinB", "t2.t", added: 30), app("TwinA", "t1.t", added: 30)]
        XCTAssertEqual(AppsSearchSort.sorted(apps, by: .recentlyAdded).map(\.searchName),
                       ["New", "TwinA", "TwinB", "Mid", "Old"])
    }

    func testEverySortOrderKeepsAllApps() {
        let apps = [app("Delta", "d.d", days: nil), app("Bravo", "b.b", days: 10), app("Alpha", "a.a", days: 2)]
        for order in AppsSortOrder.allCases {
            let sorted = AppsSearchSort.sorted(apps, by: order)
            XCTAssertEqual(sorted.count, apps.count, order.rawValue)
            XCTAssertEqual(Set(sorted.map(\.searchBundleIDs)), Set(apps.map(\.searchBundleIDs)), order.rawValue)
        }
    }

    // MARK: Signing-expiry buckets

    func testBucketThresholdsComeFromDaysLeft() {
        XCTAssertEqual(AppsSearchSort.bucket(daysLeft: nil), .unknown)
        XCTAssertEqual(AppsSearchSort.bucket(daysLeft: 0), .critical)
        XCTAssertEqual(AppsSearchSort.bucket(daysLeft: 3), .critical)
        XCTAssertEqual(AppsSearchSort.bucket(daysLeft: 4), .warning)
        XCTAssertEqual(AppsSearchSort.bucket(daysLeft: 7), .warning)
        XCTAssertEqual(AppsSearchSort.bucket(daysLeft: 8), .ok)
        XCTAssertEqual(AppsSearchSort.bucket(daysLeft: 300), .ok)
    }

    func testCountsIncludeMirsaItself() {
        let apps = [app("C", "c.c", days: 2), app("W", "w.w", days: 5),
                    app("O", "o.o", days: 30), app("U", "u.u", days: nil)]
        let counts = SigningExpiryCounts(apps: apps, ownDaysLeft: 1)
        XCTAssertEqual(counts.critical, 2)   // the 2-day app + Mirsa itself (1 day)
        XCTAssertEqual(counts.warning, 1)
        XCTAssertEqual(counts.ok, 1)
        XCTAssertEqual(counts.unknown, 1)
        XCTAssertEqual(counts.total, 5)
        XCTAssertEqual(counts.count(.critical), 2)
        XCTAssertEqual(counts.count(.unknown), 1)
    }

    func testNilOwnExpiryCountsAsUnknown() {
        let counts = SigningExpiryCounts(apps: [app("C", "c.c", days: 1)], ownDaysLeft: nil)
        XCTAssertEqual(counts.critical, 1)
        XCTAssertEqual(counts.warning, 0)
        XCTAssertEqual(counts.ok, 0)
        XCTAssertEqual(counts.unknown, 1)
        XCTAssertEqual(counts.total, 2)
    }

    func testCountsWithNoAppsStillCountMirsa() {
        let counts = SigningExpiryCounts(apps: [App](), ownDaysLeft: 9)
        XCTAssertEqual(counts.ok, 1)
        XCTAssertEqual(counts.total, 1)
    }

    // MARK: Hidden-apps alignment

    func testHiddenAppsAreExcludedFromDashboardCountsAndOnlyMirsaGroup() {
        // `store.realApps` still contains hidden apps; the dashboard gets the
        // visible segment only (hiddenStore.visible(...)) and so must the
        // "only Mirsa itself is in this group" check.
        let visible = [app("Visible", "v.v", days: 5)]
        let hidden = app("Hidden", "h.h", days: 1)
        let allApps = visible + [hidden]
        let counts = SigningExpiryCounts(apps: visible, ownDaysLeft: 3)
        XCTAssertEqual(counts.critical, 1)   // Mirsa itself at 3 days (critical boundary)
        XCTAssertEqual(counts.warning, 1)    // the one visible app
        XCTAssertEqual(counts.ok, 0)
        XCTAssertEqual(counts.unknown, 0)
        XCTAssertEqual(counts.total, 2)      // the hidden 1-day app is not counted
        // Passing store.realApps (allApps) would leak the hidden app into the
        // critical chip; the visible list keeps it out.
        let leaked = SigningExpiryCounts(apps: allApps, ownDaysLeft: 3)
        XCTAssertEqual(leaked.critical, 2)
        XCTAssertEqual(leaked.total, 3)
        XCTAssertEqual(counts.count(.critical), 1)

        // Filtering the visible list by the bucket matches the chip count.
        XCTAssertEqual(visible.filter { AppsSearchSort.bucket(daysLeft: $0.searchDaysLeft) == .warning }.count,
                       counts.warning)

        XCTAssertTrue(AppsSearchSort.onlyMirsaInGroup(visibleApps: visible,
                                                      ownDaysLeft: 3, selectedBucket: .critical))
        XCTAssertFalse(AppsSearchSort.onlyMirsaInGroup(visibleApps: visible,
                                                       ownDaysLeft: 3, selectedBucket: .warning))
        XCTAssertFalse(AppsSearchSort.onlyMirsaInGroup(visibleApps: visible,
                                                       ownDaysLeft: 3, selectedBucket: .ok))
        XCTAssertFalse(AppsSearchSort.onlyMirsaInGroup(visibleApps: visible,
                                                       ownDaysLeft: 3, selectedBucket: nil))
        // Mirsa itself in a bucket with no visible app in that bucket is not
        // "only Mirsa" when the bucket does not match Mirsa's own bucket.
        XCTAssertFalse(AppsSearchSort.onlyMirsaInGroup(visibleApps: [App](),
                                                       ownDaysLeft: 3, selectedBucket: .ok))
        XCTAssertTrue(AppsSearchSort.onlyMirsaInGroup(visibleApps: [App](),
                                                      ownDaysLeft: 3, selectedBucket: .critical))
    }

    // MARK: Mirsa itself uses the unified bucket thresholds

    func testMirsaItselfToneUsesUnifiedBucketThresholdAtThreeDays() {
        let threeDays = t0.addingTimeInterval(3 * 86_400)
        let justOverThreeDays = t0.addingTimeInterval(3 * 86_400 + 1)
        let sevenDays = t0.addingTimeInterval(7 * 86_400)
        let eightDays = t0.addingTimeInterval(7 * 86_400 + 1)

        XCTAssertEqual(AppsSearchSort.ownBucket(ownExpiry: threeDays, now: t0), .critical)
        XCTAssertEqual(AppsSearchSort.ownBucket(ownExpiry: justOverThreeDays, now: t0), .warning)
        XCTAssertEqual(AppsSearchSort.ownBucket(ownExpiry: sevenDays, now: t0), .warning)
        XCTAssertEqual(AppsSearchSort.ownBucket(ownExpiry: eightDays, now: t0), .ok)
        XCTAssertEqual(AppsSearchSort.ownBucket(ownExpiry: nil, now: t0), .unknown)
        XCTAssertEqual(AppsSearchSort.ownBucket(ownExpiry: t0.addingTimeInterval(-1), now: t0), .critical)

        // 50 hours would have been "expiring_soon" (warning) under the old 48h
        // renewalLabel tone; the unified bucket tone is critical (≤3 days).
        XCTAssertEqual(SigningExpiryStatus.renewalLabel(expires: t0.addingTimeInterval(50 * 3600), now: t0), "ok")
        XCTAssertEqual(AppsSearchSort.ownBucket(ownExpiry: t0.addingTimeInterval(50 * 3600), now: t0), .critical)
        XCTAssertEqual(SigningExpiryStatus.renewalLabel(expires: t0.addingTimeInterval(30 * 3600), now: t0), "expiring_soon")
        XCTAssertEqual(AppsSearchSort.ownBucket(ownExpiry: t0.addingTimeInterval(30 * 3600), now: t0), .critical)
    }

    // MARK: Arabic pluralization of "days left"

    func testArabicDaysLeftPluralizationForOneTwoFewAndMany() {
        XCTAssertEqual(SigningExpiryDaysText.arabic(1), "باقي يوم واحد")
        XCTAssertEqual(SigningExpiryDaysText.arabic(2), "باقي يومين")
        XCTAssertEqual(SigningExpiryDaysText.arabic(3), "باقي 3 أيام")
        XCTAssertEqual(SigningExpiryDaysText.arabic(10), "باقي 10 أيام")
        XCTAssertEqual(SigningExpiryDaysText.arabic(11), "باقي 11 يوم")
        XCTAssertEqual(SigningExpiryDaysText.arabic(100), "باقي 100 يوم")
        XCTAssertEqual(SigningExpiryDaysText.arabic(103), "باقي 103 أيام")
        XCTAssertEqual(SigningExpiryDaysText.arabic(0), "باقي 0 يوم")
        XCTAssertEqual(SigningExpiryDaysText.arabicCategory(1), .one)
        XCTAssertEqual(SigningExpiryDaysText.arabicCategory(2), .two)
        XCTAssertEqual(SigningExpiryDaysText.arabicCategory(3), .few)
        XCTAssertEqual(SigningExpiryDaysText.arabicCategory(10), .few)
        XCTAssertEqual(SigningExpiryDaysText.arabicCategory(11), .many)
        XCTAssertEqual(SigningExpiryDaysText.arabicCategory(99), .many)
        XCTAssertEqual(SigningExpiryDaysText.arabicCategory(100), .other)
    }

    func testEnglishAndGermanSingularVsPluralDayText() {
        // English: "1 day left" / "2 days left"; German: "1 Tag übrig" / "noch 2 Tage".
        XCTAssertEqual(SigningExpiryDaysText.latin(1, singular: "1 day left", pluralFormat: "%d days left"),
                       "1 day left")
        XCTAssertEqual(SigningExpiryDaysText.latin(2, singular: "1 day left", pluralFormat: "%d days left"),
                       "2 days left")
        XCTAssertEqual(SigningExpiryDaysText.latin(1, singular: "1 Tag übrig", pluralFormat: "noch %d Tage"),
                       "1 Tag übrig")
        XCTAssertEqual(SigningExpiryDaysText.latin(2, singular: "1 Tag übrig", pluralFormat: "noch %d Tage"),
                       "noch 2 Tage")
    }

    // MARK: Shared helpers (daysLeft + renewalLabel)

    func testDaysLeftRoundsUpAndClampsExpiredDatesAtZero() {
        XCTAssertNil(AppsSearchSort.daysLeft(until: nil, now: t0))
        XCTAssertEqual(AppsSearchSort.daysLeft(until: t0, now: t0), 0)
        XCTAssertEqual(AppsSearchSort.daysLeft(until: t0.addingTimeInterval(3600), now: t0), 1)
        XCTAssertEqual(AppsSearchSort.daysLeft(until: t0.addingTimeInterval(3 * 86_400), now: t0), 3)
        XCTAssertEqual(AppsSearchSort.daysLeft(until: t0.addingTimeInterval(3 * 86_400 + 1), now: t0), 4)
        XCTAssertEqual(AppsSearchSort.daysLeft(until: t0.addingTimeInterval(-10), now: t0), 0)
    }

    func testRenewalLabelStatesSharedWithMirsaAI() {
        XCTAssertEqual(SigningExpiryStatus.renewalLabel(expires: nil, now: t0), "unknown")
        XCTAssertEqual(SigningExpiryStatus.renewalLabel(expires: t0.addingTimeInterval(-1), now: t0), "expired")
        XCTAssertEqual(SigningExpiryStatus.renewalLabel(expires: t0.addingTimeInterval(3600), now: t0), "expiring_soon")
        XCTAssertEqual(SigningExpiryStatus.renewalLabel(expires: t0.addingTimeInterval(48 * 3600), now: t0), "expiring_soon")
        XCTAssertEqual(SigningExpiryStatus.renewalLabel(expires: t0.addingTimeInterval(48 * 3600 + 1), now: t0), "ok")
        XCTAssertEqual(SigningExpiryStatus.renewalLabel(expires: t0.addingTimeInterval(10 * 86_400), now: t0), "ok")
    }

    // MARK: RTL-safe bucket labels

    func testArabicExpiryBucketLabelsAvoidRTLMirroredMathSymbols() {
        // ≤ ≥ < > mirror in RTL text (≤ showed as ≥ and > as < on iPhone),
        // so the Arabic bucket wording uses words only.
        let forbidden: [Character] = ["≤", "≥", "<", ">"]
        XCTAssertEqual(SigningExpiryBucketCopy.arabicLabels.count, 3)
        for label in SigningExpiryBucketCopy.arabicLabels {
            XCTAssertFalse(label.isEmpty)
            XCTAssertTrue(label.contains { $0.isNumber }, label)
            for symbol in forbidden {
                XCTAssertFalse(label.contains(symbol), "\"\(label)\" must not contain \(symbol)")
            }
        }
        XCTAssertEqual(SigningExpiryBucketCopy.arabicLabels,
                       ["حتى 3 أيام", "من 4 لـ 7 أيام", "أكتر من 7 أيام"])
        // The English (and German-dictionary) keys keep their established text.
        XCTAssertEqual(SigningExpiryBucketCopy.criticalEnglish, "≤3 days")
        XCTAssertEqual(SigningExpiryBucketCopy.warningEnglish, "≤7 days")
        XCTAssertEqual(SigningExpiryBucketCopy.okEnglish, ">7 days")
    }
}
