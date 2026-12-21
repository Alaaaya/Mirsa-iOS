import XCTest
import UIKit

final class RuntimeTranslate25UITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }
    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }
    func testArabicNativePendingNoticeIsModalOnceAndPersists() {
        let app = XCUIApplication(bundleIdentifier: "app.mirsa.tests.swiftui-refresh")
        let arguments = ["-BannerModalFixture", "-AppleLanguages", "(ar)", "-AppleLocale", "ar"]
        let message = "الترجمة عم تنزل على دفعات. ارجع بعد كم دقيقة وبتلاقي التطبيق معرّب، والباقي بيكمل لحالو."
        app.launchArguments = arguments + ["-ResetNotice"]
        app.launch()
        defer { app.terminate() }
        let show = app.buttons["notice.show"]
        let status = app.staticTexts["notice.consumed"]
        XCTAssertTrue(show.waitForExistence(timeout: 15))
        XCTAssertEqual(status.label, "غير مستهلك")

        // A genuine unrelated native modal must not be interrupted or consume the notice.
        app.buttons["notice.other-modal"].tap()
        let other = app.alerts.containing(.staticText, identifier: "نافذة تجريبية أخرى").firstMatch
        XCTAssertTrue(other.waitForExistence(timeout: 5))
        let notice = app.alerts.containing(.staticText, identifier: message).firstMatch
        let premature = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: notice)
        premature.isInverted = true
        wait(for: [premature], timeout: 1.5)
        XCTAssertTrue(other.exists)
        capture("تنبيه-التعريب-نافذة-أخرى-دون-مقاطعة")
        other.buttons["إغلاق"].tap()
        XCTAssertTrue(show.waitForExistence(timeout: 5))
        XCTAssertTrue(show.isHittable)
        XCTAssertEqual(status.label, "غير مستهلك")
        capture("تنبيه-التعريب-بعد-إغلاق-النافذة-غير-مستهلك")
        show.tap()
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertTrue(notice.staticTexts[message].exists)
        XCTAssertTrue(notice.buttons["موافق"].exists)
        XCTAssertEqual(app.alerts.count, 1)
        XCTAssertEqual(notice.frame.midX, app.frame.midX, accuracy: app.frame.width * 0.1)
        XCTAssertEqual(notice.frame.midY, app.frame.midY, accuracy: app.frame.height * 0.15)
        capture("تنبيه-التعريب-نافذة-وسط-الشاشة")
        // An inverted disappearance expectation proves it remains visible past five seconds.
        let disappearing = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: notice)
        disappearing.isInverted = true
        wait(for: [disappearing], timeout: 6.2)
        XCTAssertTrue(notice.exists)
        XCTAssertFalse(show.isHittable) // Do not tap through a native modal.
        capture("تنبيه-التعريب-باقي-بعد-خمس-ثوان")
        notice.buttons["موافق"].tap()
        XCTAssertTrue(notice.waitForNonExistence(timeout: 5))
        XCTAssertEqual(status.label, "مستهلك")

        show.tap()
        let repeated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: notice)
        repeated.isInverted = true
        wait(for: [repeated], timeout: 1.5)
        XCTAssertEqual(status.label, "مستهلك")
        capture("تنبيه-التعريب-لا-يتكرر")

        app.terminate()
        app.launchArguments = arguments // Preserve this fixture bundle's persisted flag.
        app.launch()
        XCTAssertTrue(show.waitForExistence(timeout: 15))
        XCTAssertEqual(status.label, "مستهلك")
        show.tap()
        let afterRelaunch = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: notice)
        afterRelaunch.isInverted = true
        wait(for: [afterRelaunch], timeout: 1.5)
        XCTAssertEqual(status.label, "مستهلك")
        capture("تنبيه-التعريب-محفوظ-بعد-إعادة-الفتح")
        let ax = XCTAttachment(string: app.debugDescription)
        ax.name = "AX-native-pending-notice-persisted"
        ax.lifetime = .keepAlways
        add(ax)
    }

    func testProjectSettingsIconsExistInRuntimeSymbolCatalog() {
        for symbol in ["link", "doc.text", "iphone"] {
            XCTAssertNotNil(UIImage(systemName: symbol), "Missing project settings icon: \(symbol)")
        }
    }

    func testArabicTranslateToggleHintBelowToggleAndPersists() {
        let app = XCUIApplication()
        app.launchArguments = ["-MirsaUITestHarness", "-MirsaStylePage", "certificate-parity-29", "-MirsaProjectThemesFixture",
            "-mirsa.appLanguage", "ar", "-AppleLanguages", "(ar)", "-AppleLocale", "ar"]
        app.launch()
        let editor = app.scrollViews["mirsa.project.editor-scroll"]
        XCTAssertTrue(editor.waitForExistence(timeout: 20))
        let toggle = app.switches["project-sign-translate-ar"]
        let hint = app.staticTexts["project-sign-translate-ar-hint"]
        let sign = app.buttons["mirsa.project.sign"]
        // The themed fixture's accessibility row includes trailing padding outside the
        // native switch. CI 50722991634 recorded the old 0.93 tap at x346.53 while
        // the visible track ends near x341. Target its interior at x319.70 instead.
        // Keep the same point for scrolling clearance and both actual state changes.
        func switchPoint() -> XCUICoordinate {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        }
        func thumbIsClear() -> Bool {
            guard toggle.exists, toggle.isHittable, toggle.isEnabled, sign.exists else { return false }
            let point = switchPoint().screenPoint
            return point.y > editor.frame.minY + 20 &&
                point.y < min(editor.frame.maxY, sign.frame.minY) - 20
        }
        // Short, reversible drags cannot fling a small settings row past the viewport.
        // Full-page upward swipes could overshoot it, then keep moving away forever.
        for _ in 0..<40 {
            if thumbIsClear() && hint.exists { break }
            let viewport = editor.frame
            let upper = viewport.minY + 20
            let lower = sign.exists ? min(viewport.maxY, sign.frame.minY) - 20 : viewport.maxY - 20
            let rowAbove = toggle.exists && toggle.frame.midY < upper
            let startY = upper + (lower - upper) * (rowAbove ? 0.35 : 0.65)
            let endY = upper + (lower - upper) * (rowAbove ? 0.65 : 0.35)
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: viewport.midX, dy: startY))
                .press(forDuration: 0.1, thenDragTo: origin.withOffset(CGVector(dx: viewport.midX, dy: endY)))
        }
        capture("runtime-translate-before-thumb-guard")
        let geometry = XCTAttachment(string: "toggle=\(toggle.frame) editor=\(editor.frame) sign=\(sign.frame) enabled=\(toggle.isEnabled)")
        geometry.name = "runtime-translate-scroll-geometry"; geometry.lifetime = .keepAlways; add(geometry)
        XCTAssertTrue(thumbIsClear(), "Translation switch tap point must be above the export bar")
        XCTAssertTrue(toggle.exists && hint.exists)
        XCTAssertTrue(hint.label.contains("بعض النصوص بتحتاج إنترنت لتترجم"))
        let hint2 = app.staticTexts["project-sign-translate-ar-hint2"]
        XCTAssertTrue(hint2.exists)
        XCTAssertTrue(hint2.label.contains("النص يلي جوا الصور ما بيتعرب"))
        XCTAssertGreaterThanOrEqual(hint.frame.minY, toggle.frame.maxY - 1)
        XCTAssertGreaterThanOrEqual(hint2.frame.minY, hint.frame.maxY - 1)
        XCTAssertFalse(app.buttons["استيراد جلسة اختبار الترجمة"].exists)
        XCTAssertFalse(app.textFields["Runtime staging session"].exists)
        capture("runtime-translate-hint-initial")
        let start = toggle.value as? String
        XCTAssertEqual(start, "0", "Fixture must begin with translation disabled")
        let target = XCTAttachment(string: "switch tap=\(switchPoint().screenPoint)")
        target.name = "runtime-translate-switch-target"; target.lifetime = .keepAlways; add(target)
        switchPoint().tap()
        XCTAssertNotEqual(toggle.value as? String, start)
        XCTAssertEqual(toggle.value as? String, "1", "The actual switch must turn on")
        capture("runtime-translate-hint-toggled")
        switchPoint().tap()
        XCTAssertEqual(toggle.value as? String, start)
        capture("runtime-translate-hint-restored")
        XCTAttachment(string: app.debugDescription).lifetime = .keepAlways
        let ax = XCTAttachment(string: app.debugDescription); ax.name = "AX"; ax.lifetime = .keepAlways; add(ax)
    }

    func testArabicColoredProjectSettingsRowsKeepLabels() {
        let app = XCUIApplication()
        app.launchArguments = ["-MirsaUITestHarness", "-MirsaStylePage", "certificate-parity-29", "-MirsaProjectThemesFixture",
            "-mirsa.appLanguage", "ar", "-AppleLanguages", "(ar)", "-AppleLocale", "ar"]
        app.launch()
        let editor = app.scrollViews["mirsa.project.editor-scroll"]
        XCTAssertTrue(editor.waitForExistence(timeout: 20))
        for title in ["تمكين الوصول إلى الملفات", "مطابقة صارمة للبروفايل", "الإضافات الجديدة أولاً"] {
            let row = app.switches.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
            for _ in 0..<22 { if row.exists && row.isHittable { break }; editor.swipeUp() }
            XCTAssertTrue(row.exists && row.isHittable, title)
            capture("Arabic-settings-colored-symbols-" + title)
        }
        let entitlements = app.staticTexts["Entitlements مخصّصة"]
        for _ in 0..<10 { if entitlements.exists && entitlements.isHittable { break }; editor.swipeUp() }
        XCTAssertTrue(entitlements.exists)
        XCTAssertTrue(app.staticTexts["أدنى إصدار iOS"].exists)
        XCTAssertTrue(app.staticTexts["وضع الألعاب"].exists)
        capture("Arabic-settings-colored-symbols-bottom")
        let ax = XCTAttachment(string: app.debugDescription); ax.name = "AX-colored-settings"; ax.lifetime = .keepAlways; add(ax)
    }

    func testArabicEncryptedFixtureShowsProductionNotice() {
        let app = XCUIApplication()
        app.launchArguments = ["-MirsaUITestHarness", "-MirsaStylePage", "certificate-parity-29", "-MirsaProjectThemesFixture",
            "-MirsaRuntimeEncryptedFixture", "-mirsa.appLanguage", "ar", "-AppleLanguages", "(ar)", "-AppleLocale", "ar"]
        app.launch()
        let editor = app.scrollViews["mirsa.project.editor-scroll"]
        XCTAssertTrue(editor.waitForExistence(timeout: 20))
        let notice = app.staticTexts["project-sign-result-notice"]
        let hint = app.staticTexts["project-sign-translate-ar-hint"]
        let hint2 = app.staticTexts["project-sign-translate-ar-hint2"]
        for _ in 0..<30 { if notice.exists && notice.isHittable { break }; editor.swipeUp() }
        XCTAssertTrue(notice.exists)
        XCTAssertEqual(notice.label, "هالتطبيق مشفّر، وما فينا نعرّبه.\n[RT27-SCAN ENCRYPTED]")
        capture("runtime-encrypted-notice")
        for _ in 0..<30 { if hint.exists && hint2.exists { break }; editor.swipeDown() }
        XCTAssertTrue(hint.label.contains("بعض النصوص بتحتاج إنترنت لتترجم"))
        XCTAssertTrue(hint2.label.contains("النص يلي جوا الصور ما بيتعرب"))
        let ax = XCTAttachment(string: app.debugDescription); ax.name = "AX-encrypted"; ax.lifetime = .keepAlways; add(ax)
    }
}
