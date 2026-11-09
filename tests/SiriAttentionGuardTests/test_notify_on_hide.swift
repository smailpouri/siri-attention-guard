import XCTest
import Foundation

@testable import AttentionGuard

/// Tests for the optional "notify when the guard hides something" feature.
final class NotifyOnHideTests: XCTestCase {

    // MARK: - Notification script

    func testNotificationScriptDisplaysABannerNotAModalDialog() {
        let script = osascriptNotificationScript(message: "Hid MacParakeet", title: "Siri Attention Guard")
        XCTAssertTrue(script.contains("display notification"), script)
        XCTAssertFalse(script.contains("display dialog"), script)
        XCTAssertTrue(script.contains("Hid MacParakeet"), script)
    }

    func testNotificationScriptEscapesQuotesInMessageAndTitle() {
        let script = osascriptNotificationScript(message: "Hid \"Mac\"", title: "Say \"hi\"")
        XCTAssertTrue(script.contains("Hid \\\"Mac\\\""), script)
        XCTAssertTrue(script.contains("Say \\\"hi\\\""), script)
    }

    func testHideNotificationMessageNamesTheHiddenApp() {
        XCTAssertEqual(hideNotificationMessage(appName: "MacParakeet"), "Hid MacParakeet")
    }

    // MARK: - When to notify

    func testShouldNotifyOnHideOnlyWhenEnabledAndFreshHide() {
        XCTAssertTrue(shouldNotifyOnHide(enabled: true, freshHide: true))
        XCTAssertFalse(shouldNotifyOnHide(enabled: false, freshHide: true))
        XCTAssertFalse(shouldNotifyOnHide(enabled: true, freshHide: false))
        XCTAssertFalse(shouldNotifyOnHide(enabled: false, freshHide: false))
    }

    func testNotifyOnHideRunsTheScriptThroughTheRunner() {
        var captured: String?
        PreinputGuard().notifyOnHide("MacParakeet", runner: { captured = $0 })
        XCTAssertEqual(captured, osascriptNotificationScript(
            message: hideNotificationMessage(appName: "MacParakeet"), title: hideNotificationTitle))
    }

    func testPostNotificationBannerRunsTheScriptThroughTheRunner() {
        var captured: String?
        postNotificationBanner(message: notifyOnHideEnabledMessage, runner: { captured = $0 })
        XCTAssertEqual(captured, osascriptNotificationScript(
            message: notifyOnHideEnabledMessage, title: hideNotificationTitle))
    }

    func testNotifyOnHideEnabledMessageTellsYouItWorks() {
        XCTAssertEqual(notifyOnHideEnabledMessage, "Notifications on")
    }

    // MARK: - Persisted option

    func testNotifyOnHideDefaultsToOff() {
        let path = tempConfigPath()
        XCTAssertFalse(readConfigNotifyOnHide(at: path))
    }

    func testNotifyOnHideRoundTripsThroughTheConfigFile() {
        let path = tempConfigPath()
        XCTAssertTrue(writeConfigNotifyOnHide(true, at: path))
        XCTAssertTrue(readConfigNotifyOnHide(at: path))
        XCTAssertTrue(writeConfigNotifyOnHide(false, at: path))
        XCTAssertFalse(readConfigNotifyOnHide(at: path))
    }

    func testWritingTargetPreservesNotifyOnHide() {
        let path = tempConfigPath()
        _ = writeConfigNotifyOnHide(true, at: path)
        _ = writeConfigTarget("com.example.App", at: path)
        XCTAssertTrue(readConfigNotifyOnHide(at: path))
        XCTAssertEqual(readConfigTarget(at: path), "com.example.App")
    }

    func testWritingNotifyOnHidePreservesTarget() {
        let path = tempConfigPath()
        _ = writeConfigTarget("com.example.App", at: path)
        _ = writeConfigNotifyOnHide(true, at: path)
        XCTAssertEqual(readConfigTarget(at: path), "com.example.App")
        XCTAssertTrue(readConfigNotifyOnHide(at: path))
    }

    private func tempConfigPath() -> String {
        NSTemporaryDirectory() + "notify-on-hide-\(UUID().uuidString).conf"
    }
}
