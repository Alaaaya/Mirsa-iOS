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
}
