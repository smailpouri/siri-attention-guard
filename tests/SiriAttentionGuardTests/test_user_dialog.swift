import XCTest
import Foundation

@testable import AttentionGuard

/// Tests for the user-facing dialog path. The UNUserNotificationCenter path
/// was removed entirely (it crashed outside an app bundle and never worked
/// under launchd); the osascript dialog is the single notification mechanism.
final class UserDialogTests: XCTestCase {

    func testDialogScriptUsesDisplayDialogAndEscapesQuotes() {
        let script = osascriptDialogScript(title: "Say \"hi\"", message: "body with \"quote\" inside")
        XCTAssertTrue(script.contains("display dialog"),
                      "script must be an AppleScript display dialog")
        XCTAssertTrue(script.contains("Say \\\"hi\\\""),
                      "title quotes must be escaped for AppleScript")
        XCTAssertFalse(script.contains("body with \"quote\" inside"),
                       "raw unescaped quotes must not survive into the script")
    }

    func testNotifyUserRunsTheDialogScriptThroughTheRunner() {
        var captured: String?
        PreinputGuard().notifyUser("Ready", "T", runner: { captured = $0 })
        XCTAssertEqual(captured, osascriptDialogScript(title: "T", message: "Ready"))
    }
}
