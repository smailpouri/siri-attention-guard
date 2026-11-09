import XCTest
import Foundation

@testable import AttentionGuard

/// Tests for how the guard reports and retries a failing event tap, and how
/// the front-end turns the diagnostic log into a human-readable status detail.
final class FailureReportingTests: XCTestCase {

    // MARK: - Event tap retry behaviour (failure under launchd)

    func testEventTapFailureUsesDistinctExitCode() {
        // 65 = EX_USAGE-adjacent "service problem"; it must not be 0 or 1 so
        // the front-end can tell a launchd/permissions problem from a stop.
        XCTAssertEqual(eventTapFailureExitCode, 65)
    }

    func testRetryLimitIsBounded() {
        // With KeepAlive the guard is respawned; unbounded retries would fill
        // the log forever before launchd throttles it.
        XCTAssertEqual(eventTapRetryLimit, 5)
    }

    func testRetryDelaysGrowExponentiallyAndAreCapped() {
        XCTAssertEqual(eventTapRetryDelay(attempt: 1), 1.0)
        XCTAssertEqual(eventTapRetryDelay(attempt: 2), 2.0)
        XCTAssertEqual(eventTapRetryDelay(attempt: 3), 4.0)
        for attempt in 1...eventTapRetryLimit {
            XCTAssertGreaterThan(eventTapRetryDelay(attempt: attempt), 0,
                                 "retry delay must be positive")
            XCTAssertLessThanOrEqual(eventTapRetryDelay(attempt: attempt), 8.0,
                                     "retry delay must stay bounded")
        }
    }

    func testEventTapSystemSummaryIsDescriptive() {
        XCTAssertTrue(eventTapSystemSummary().contains("system-taps="),
                      "diagnostic summary must report the system event tap state")
    }

    func testTapDomainDefaultsToHidAndHonorsSessionOverride() {
        XCTAssertEqual(tapDomain(override: nil), .hid)
        XCTAssertEqual(tapDomain(override: ""), .hid)
        XCTAssertEqual(tapDomain(override: "hid"), .hid)
        XCTAssertEqual(tapDomain(override: "session"), .session,
                       "SIRI_GUARD_TAP_DOMAIN=session must select the session tap")
    }

    func testTapPlaceDefaultsToHeadAndHonorsTailOverride() {
        XCTAssertEqual(tapPlace(override: nil), .head)
        XCTAssertEqual(tapPlace(override: ""), .head)
        XCTAssertEqual(tapPlace(override: "head"), .head)
        XCTAssertEqual(tapPlace(override: "tail"), .tail,
                       "SIRI_GUARD_TAP_PLACE=tail must select the tail-insert placement")
    }

    func testListenRequestGateIsDisabledByDefaultAndEnabledByEnvironment() {
        XCTAssertFalse(shouldRequestListenAccess(nil))
        XCTAssertFalse(shouldRequestListenAccess("0"))
        XCTAssertFalse(shouldRequestListenAccess(""))
        XCTAssertTrue(shouldRequestListenAccess("1"),
                      "SIRI_GUARD_LISTEN_REQUEST=1 must request listen-event access before tapCreate")
    }

    func testWaitForPermissionsReturnsImmediatelyWhenGranted() {
        var sleeps: [Double] = []
        var dialogs = 0
        let granted = waitForPermissions(
            check: { [] },
            sleep: { sleeps.append($0) },
            onFirstMissing: { _ in dialogs += 1 },
            maxPolls: 10
        )
        XCTAssertTrue(granted)
        XCTAssertTrue(sleeps.isEmpty, "granted on first check must not sleep")
        XCTAssertEqual(dialogs, 0)
    }

    func testMissingPermissionsIncludesAccessibility() {
        // An active event tap (.defaultTap) needs Accessibility in addition to
        // Input Monitoring; checking only the latter made the guard believe it
        // was ready and then fail tap creation under launchd.
        XCTAssertEqual(missingPermissions(accessibility: true, screenRecording: true, inputMonitoring: true), [])
        XCTAssertEqual(missingPermissions(accessibility: false, screenRecording: true, inputMonitoring: true),
                       ["Accessibility"])
        XCTAssertEqual(missingPermissions(accessibility: true, screenRecording: true, inputMonitoring: false),
                       ["Input Monitoring"])
        XCTAssertEqual(missingPermissions(accessibility: true, screenRecording: false, inputMonitoring: true),
                       ["Screen Recording"])
        XCTAssertEqual(missingPermissions(accessibility: false, screenRecording: false, inputMonitoring: false),
                       ["Accessibility", "Input Monitoring", "Screen Recording"])
    }

    func testAccessibilityPromptOnlyWhenMissingAndNotQuiet() {
        XCTAssertTrue(shouldPromptForAccessibility(["Accessibility"], quietMode: false))
        XCTAssertFalse(shouldPromptForAccessibility(["Accessibility"], quietMode: true),
                       "quiet launchd starts must not raise dialogs")
        XCTAssertFalse(shouldPromptForAccessibility(["Input Monitoring"], quietMode: false))
        XCTAssertFalse(shouldPromptForAccessibility([], quietMode: false))
    }

    func testPermissionSettingsURLs() {
        XCTAssertEqual(permissionSettingsURL("Accessibility"),
                       "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        XCTAssertEqual(permissionSettingsURL("Input Monitoring"),
                       "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
        XCTAssertEqual(permissionSettingsURL("Screen Recording"),
                       "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        XCTAssertNil(permissionSettingsURL("Something Else"))
    }

    func testWaitForPermissionsWaitsWithBackoffUntilGranted() {
        var checks = 0
        var sleeps: [Double] = []
        var reportedMissing: [[String]] = []
        let granted = waitForPermissions(
            check: {
                checks += 1
                return checks < 3 ? ["Input Monitoring"] : []
            },
            sleep: { sleeps.append($0) },
            onFirstMissing: { reportedMissing.append($0) },
            maxPolls: 10
        )
        XCTAssertTrue(granted)
        XCTAssertEqual(checks, 3)
        XCTAssertEqual(reportedMissing, [["Input Monitoring"]],
                       "the 'missing' guidance must be shown exactly once, with the missing list")
        XCTAssertFalse(sleeps.isEmpty, "must sleep between checks, giving the user time to grant")
        XCTAssertEqual(sleeps.first, eventTapRetryDelay(attempt: 1))
    }

    func testPermissionRestartCycleSettings() {
        // A process started before a grant never sees it (macOS re-evaluates
        // TCC only for fresh processes). After one patient wait cycle the
        // guard must restart itself so the grant is picked up.
        XCTAssertEqual(permissionWaitPollsPerCycle, 5)
        XCTAssertEqual(permissionRestartEnvKey, "SIRI_GUARD_ALREADY_PROMPTED")
    }

    func testMissingGuidanceShowsOnceAcrossRestarts() {
        // Each exec-restart must not re-show the dialog: the restarted
        // process sees the marker env var.
        XCTAssertTrue(shouldShowMissingGuidance(nil))
        XCTAssertTrue(shouldShowMissingGuidance("0"))
        XCTAssertFalse(shouldShowMissingGuidance("1"))
    }

    func testWaitForPermissionsGivesUpOnlyAfterMaxPolls() {
        var polls = 0
        let granted = waitForPermissions(
            check: { ["Input Monitoring", "Screen Recording"] },
            sleep: { _ in polls += 1 },
            onFirstMissing: { _ in },
            maxPolls: 4
        )
        XCTAssertFalse(granted, "exhausting maxPolls must report not-granted")
        XCTAssertEqual(polls, 3, "sleep happens between polls, not after the last one")
    }

    // MARK: - Failure reason from the diagnostic log

    func testFailureReasonMapsEventTapFailure() {
        let log = """
        2026-11-06T03:57:58.837Z ERROR: failed to create event tap
        """
        XCTAssertEqual(failureReason(fromLog: log), "event tap unavailable")
    }

    func testFailureReasonMapsMissingPermissions() {
        let log = "2026-11-06T03:57:58.742Z WARNING: Permissions missing: [\"Input Monitoring\"]. Exiting."
        XCTAssertEqual(failureReason(fromLog: log), "permissions missing")
    }

    func testFailureReasonIsNilWhenLogShowsNoKnownFailure() {
        XCTAssertNil(failureReason(fromLog: "2026-11-06T03:57:58.742Z guard started; mode=--run"))
    }

    // MARK: - Reading the log tail for status detail

    func testRecentLogReturnsRequestedNumberOfTrailingLines() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sag-recent-log-test-\(UUID().uuidString).log")
        try "one\ntwo\nthree\nfour".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertEqual(recentLog(lines: 2, from: url.path).split(separator: "\n").map(String.init),
                       ["three", "four"])
    }

    func testRecentLogIsEmptyWhenFileMissing() {
        XCTAssertEqual(recentLog(lines: 5, from: NSTemporaryDirectory() + "sag-missing-\(UUID().uuidString).log"), "")
    }
}
