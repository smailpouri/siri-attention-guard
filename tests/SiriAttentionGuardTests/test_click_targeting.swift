import XCTest
import CoreGraphics

@testable import AttentionGuard

final class ClickTargetingTests: XCTestCase {
    private let siriPID: pid_t = 100
    private let targetPID: pid_t = 200
    private let dockPID: pid_t = 300

    private func classify(accessibilityPID: pid_t? = nil, windowPID: pid_t? = nil) -> ClickTarget {
        classifyClickTarget(
            accessibilityPID: accessibilityPID,
            siriPID: siriPID,
            targetPID: targetPID,
            dockPID: dockPID,
            windowPID: windowPID
        )
    }

    func testAccessibilityElementOwnedBySiriIsSiriClick() {
        let target = classify(accessibilityPID: siriPID)
        XCTAssertEqual(target, .siriAccessibility)
        XCTAssertTrue(target.isSiri)
    }

    func testSiriAccessibilityWinsOverAnotherWindowUnderTheCursor() {
        XCTAssertEqual(classify(accessibilityPID: siriPID, windowPID: targetPID), .siriAccessibility)
    }

    func testWindowGeometryOwnedBySiriIsSiriClick() {
        let target = classify(windowPID: siriPID)
        XCTAssertEqual(target, .siriWindow)
        XCTAssertTrue(target.isSiri)
    }

    func testAccessibilityElementOwnedByDockIsDock() {
        XCTAssertEqual(classify(accessibilityPID: dockPID), .dock)
        XCTAssertFalse(ClickTarget.dock.isSiri)
    }

    func testWindowGeometryOwnedByDockIsDock() {
        XCTAssertEqual(classify(windowPID: dockPID), .dock)
    }

    func testWindowOwnedByGuardedAppIsNotSiriClick() {
        let target = classify(windowPID: targetPID)
        XCTAssertEqual(target, .targetWindow)
        XCTAssertFalse(target.isSiri)
    }

    func testWindowOwnedByAnotherAppIsNotSiriClick() {
        let target = classify(windowPID: 999)
        XCTAssertEqual(target, .otherWindow)
        XCTAssertFalse(target.isSiri)
    }

    func testNoAccessibilityElementAndNoWindowIsUnknown() {
        XCTAssertEqual(classify(), .unknown)
    }

    func testLeftClickOnSiriTriggersHide() {
        XCTAssertEqual(
            inputTrigger(type: .leftMouseDown, keycode: nil,
                         frontmostBundleID: "com.example.other", clickTarget: .siriAccessibility),
            .siriClick
        )
        XCTAssertEqual(
            inputTrigger(type: .leftMouseDown, keycode: nil,
                         frontmostBundleID: nil, clickTarget: .siriWindow),
            .siriClick
        )
    }

    func testLeftClickAnywhereElseDoesNotTriggerHide() {
        for target in [ClickTarget.targetWindow, .otherWindow, .dock, .unknown] {
            XCTAssertNil(
                inputTrigger(type: .leftMouseDown, keycode: nil,
                             frontmostBundleID: siriID, clickTarget: target),
                "click target \(target) must not hide the guarded app"
            )
        }
    }

    func testRightClickNeverTriggersHide() {
        XCTAssertNil(
            inputTrigger(type: .rightMouseDown, keycode: nil,
                         frontmostBundleID: siriID, clickTarget: .siriAccessibility)
        )
    }

    func testReturnTriggersHideOnlyWhenSiriIsFrontmost() {
        XCTAssertEqual(
            inputTrigger(type: .keyDown, keycode: 36,
                         frontmostBundleID: siriID, clickTarget: .unknown),
            .siriReturn
        )
        XCTAssertEqual(
            inputTrigger(type: .keyDown, keycode: 76,
                         frontmostBundleID: siriID, clickTarget: .unknown),
            .siriReturn
        )
        XCTAssertNil(
            inputTrigger(type: .keyDown, keycode: 36,
                         frontmostBundleID: defaultTargetID,
                         clickTarget: .unknown)
        )
        XCTAssertNil(
            inputTrigger(type: .keyDown, keycode: 36,
                         frontmostBundleID: nil, clickTarget: .unknown)
        )
    }

    func testOtherKeysNeverTriggerHide() {
        XCTAssertNil(
            inputTrigger(type: .keyDown, keycode: 0,
                         frontmostBundleID: siriID, clickTarget: .unknown)
        )
    }

    func testOtherEventTypesNeverTriggerHide() {
        XCTAssertNil(
            inputTrigger(type: .flagsChanged, keycode: nil,
                         frontmostBundleID: siriID, clickTarget: .siriAccessibility)
        )
    }

    func testLeaseRestoresBeforeKnownNonSiriInput() {
        XCTAssertTrue(
            shouldRestoreBeforeInput(hasLease: true, trigger: nil, unknownMouse: false)
        )
    }

    func testUnknownMouseTargetKeepsLeaseUntilResolved() {
        XCTAssertFalse(
            shouldRestoreBeforeInput(hasLease: true, trigger: nil, unknownMouse: true)
        )
    }

    func testTriggerKeepsLeaseForTheHide() {
        XCTAssertFalse(
            shouldRestoreBeforeInput(hasLease: true, trigger: .siriClick, unknownMouse: false)
        )
    }

    func testNoLeaseNeverNeedsRestore() {
        XCTAssertFalse(
            shouldRestoreBeforeInput(hasLease: false, trigger: nil, unknownMouse: false)
        )
    }

    func testAccessibilityHitTestIsSkippedForAClickOnTheFrontmostAppsWindow() {
        // The click lands in the frontmost app's own window, so it cannot
        // reach Siri. Skipping the Accessibility hit test keeps clicks fast.
        XCTAssertTrue(
            skipAccessibilityHitTest(windowLayer: 0, windowPID: 999,
                                     frontmostPID: 999, targetPID: targetPID, siriPID: siriPID)
        )
    }

    func testAccessibilityHitTestStillRunsForTheGuardedAppsOverlay() {
        // The overlay can sit on top of Siri, so the hit test is still needed.
        XCTAssertFalse(
            skipAccessibilityHitTest(windowLayer: 3, windowPID: targetPID,
                                     frontmostPID: 999, targetPID: targetPID, siriPID: siriPID)
        )
    }

    func testAccessibilityHitTestStillRunsForMenuBarClicks() {
        XCTAssertFalse(
            skipAccessibilityHitTest(windowLayer: 25, windowPID: 999,
                                     frontmostPID: 999, targetPID: targetPID, siriPID: siriPID)
        )
    }

    func testAccessibilityHitTestStillRunsWhenNoWindowIsUnderTheCursor() {
        XCTAssertFalse(
            skipAccessibilityHitTest(windowLayer: nil, windowPID: nil,
                                     frontmostPID: 999, targetPID: targetPID, siriPID: siriPID)
        )
    }

    func testAccessibilityHitTestStillRunsForABackgroundAppsWindow() {
        XCTAssertFalse(
            skipAccessibilityHitTest(windowLayer: 0, windowPID: 888,
                                     frontmostPID: 999, targetPID: targetPID, siriPID: siriPID)
        )
    }

    func testAccessibilityHitTestStillRunsForSirisOwnWindow() {
        // Siri is the one app whose windows must always be hit tested.
        XCTAssertFalse(
            skipAccessibilityHitTest(windowLayer: 0, windowPID: siriPID,
                                     frontmostPID: siriPID, targetPID: targetPID, siriPID: siriPID)
        )
    }
}
