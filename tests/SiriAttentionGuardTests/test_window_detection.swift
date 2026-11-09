import XCTest
import AppKit
import CoreGraphics

@testable import AttentionGuard

final class SiriAttentionGuardTests: XCTestCase {
    func testMacParakeetBundleID() {
        // targetID comes from the user's config; it must be a non-empty bundle ID.
        XCTAssertFalse(AttentionGuard.targetID.isEmpty)
        XCTAssertEqual(AttentionGuard.defaultTargetID, "com.macparakeet.MacParakeet")
    }

    func testSiriBundleID() {
        XCTAssertEqual(AttentionGuard.siriID, "com.apple.campo")
    }

    func testWindowStateDefaultValues() {
        let state = WindowState()
        XCTAssertFalse(state.hub)
        XCTAssertFalse(state.status)
        XCTAssertFalse(state.anyWindow)
        XCTAssertFalse(state.titlesAvailable)
    }

    func testAnyWindowIsTrueForANormalWindow() {
        let testRows: [[String: Any]] = [
            [
                kCGWindowOwnerPID as String: 12345,
                kCGWindowName as String: "Notes",
                kCGWindowLayer as String: 0,
            ],
        ]
        let state = windowsFromRows(testRows, pid: 12345)
        XCTAssertTrue(state.anyWindow)
    }

    func testAnyWindowIgnoresMenuBarExtraWindows() {
        // A menu bar extra stays on screen when the app is hidden, so it must
        // not count as a window the guard needs to hide.
        let testRows: [[String: Any]] = [
            [
                kCGWindowOwnerPID as String: 12345,
                kCGWindowName as String: "",
                kCGWindowLayer as String: 25,
            ],
        ]
        let state = windowsFromRows(testRows, pid: 12345)
        XCTAssertFalse(state.anyWindow)
    }

    func testShouldHideForSiriInputUsesTheOverlayRuleWhenStatusIsVisible() {
        var closed = WindowState()
        closed.status = true
        closed.anyWindow = true
        closed.titlesAvailable = true
        XCTAssertTrue(shouldHideForSiriInput(closed))

        var open = WindowState()
        open.hub = true
        open.status = true
        open.anyWindow = true
        open.titlesAvailable = true
        XCTAssertFalse(shouldHideForSiriInput(open))
    }

    func testShouldHideForSiriInputLeavesAnAppWithItsMainWindowOpen() {
        // The user opened the app's own window. Hiding it here is what made the
        // app unreachable from the Dock and from its own settings.
        var open = WindowState()
        open.hub = true
        open.anyWindow = true
        open.titlesAvailable = true
        XCTAssertFalse(shouldHideForSiriInput(open))
    }

    func testShouldHideForSiriInputDoesNotHideWithoutReadableWindowTitles() {
        // Without Screen Recording the window server withholds titles, so the
        // guard cannot tell an open main window from a floating overlay. It
        // must not guess and hide.
        var overlay = WindowState()
        overlay.status = true
        overlay.anyWindow = true
        overlay.titlesAvailable = false
        XCTAssertFalse(shouldHideForSiriInput(overlay))
    }

    func testTitlesAreAvailableWhenTheWindowServerSharesNames() {
        let testRows: [[String: Any]] = [
            [
                kCGWindowOwnerPID as String: 12345,
                kCGWindowName as String: "",
                kCGWindowLayer as String: 3,
            ],
        ]
        XCTAssertTrue(windowsFromRows(testRows, pid: 12345).titlesAvailable)
    }

    func testTitlesAreUnavailableWhenTheWindowServerWithholdsNames() {
        let testRows: [[String: Any]] = [
            [
                kCGWindowOwnerPID as String: 12345,
                kCGWindowLayer as String: 3,
            ],
        ]
        XCTAssertFalse(windowsFromRows(testRows, pid: 12345).titlesAvailable)
    }

    func testWindowsReturnsCorrectStateForMacParakeet() {
        let testRows: [[String: Any]] = [
            [
                kCGWindowOwnerPID as String: 12345,
                kCGWindowName as String: "",
                kCGWindowLayer as String: 3,
            ],
        ]
        let state = windowsFromRows(testRows, pid: 12345)
        XCTAssertFalse(state.hub)
        XCTAssertTrue(state.status)
    }

    func testWindowsWithEmptyTitleAtLayer3IsStatus() {
        let testRows: [[String: Any]] = [
            [
                kCGWindowOwnerPID as String: 12345,
                kCGWindowName as String: "",
                kCGWindowLayer as String: 3,
            ],
        ]
        let state = windowsFromRows(testRows, pid: 12345)
        XCTAssertTrue(state.status)
        XCTAssertFalse(state.hub)
    }

    func testWindowsWithNonEmptyTitleAtLayer0IsHub() {
        let testRows: [[String: Any]] = [
            [
                kCGWindowOwnerPID as String: 12345,
                kCGWindowName as String: "MacParakeet",
                kCGWindowLayer as String: 0,
            ],
        ]
        let state = windowsFromRows(testRows, pid: 12345)
        XCTAssertTrue(state.hub)
        XCTAssertFalse(state.status)
    }

    func testWindowsIgnoresOtherPIDs() {
        let testRows: [[String: Any]] = [
            [
                kCGWindowOwnerPID as String: 99999,
                kCGWindowName as String: "",
                kCGWindowLayer as String: 3,
            ],
        ]
        let state = windowsFromRows(testRows, pid: 12345)
        XCTAssertFalse(state.hub)
        XCTAssertFalse(state.status)
    }
}