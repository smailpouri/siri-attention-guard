import XCTest
import Foundation

@testable import AttentionGuard

/// Tests for the single-target selection used by the menu bar UI.
final class ConfigSelectionTests: XCTestCase {
    // Save/restore the real config so tests never clobber the user's target.
    private var savedConfig: Data?
    private var savedLock: Data?

    override func setUp() {
        super.setUp()
        savedConfig = try? Data(contentsOf: URL(fileURLWithPath: guardConfigPath))
        savedLock = try? Data(contentsOf: URL(fileURLWithPath: guardLockPath))
    }

    override func tearDown() {
        let configURL = URL(fileURLWithPath: guardConfigPath)
        if let saved = savedConfig {
            try? saved.write(to: configURL)
        } else {
            try? FileManager.default.removeItem(at: configURL)
        }

        let lockURL = URL(fileURLWithPath: guardLockPath)
        if let saved = savedLock {
            try? saved.write(to: lockURL)
        } else {
            try? FileManager.default.removeItem(at: lockURL)
        }
        super.tearDown()
    }

    // MARK: - Known target list

    func testKnownTargetsContainOnlyVerifiedApps() {
        let ids = knownTargets.map { $0.bundleID }
        XCTAssertEqual(ids, ["com.macparakeet.MacParakeet"],
                       "knownTargets must list only locally verified bundle IDs")
    }

    func testKnownTargetsAreWellFormed() {
        XCTAssertEqual(knownTargets.count, 1)
        for target in knownTargets {
            XCTAssertFalse(target.name.isEmpty, "target display name must not be empty")
            XCTAssertFalse(target.bundleID.isEmpty, "target bundle id must not be empty")
            XCTAssertTrue(target.bundleID.contains("."), "bundle id should contain a dot")
        }
    }

    func testDefaultTargetIsMacParakeet() {
        XCTAssertEqual(defaultTargetID, "com.macparakeet.MacParakeet")
    }

    // MARK: - Config round-trip

    func testWriteThenReadConfigRoundTrip() {
        let custom = "com.example.custom-app"
        XCTAssertTrue(writeConfigTarget(custom))
        XCTAssertEqual(readConfigTarget(), custom)
    }

    func testWriteConfigTrimsWhitespace() {
        XCTAssertTrue(writeConfigTarget("  com.example.spaced  "))
        XCTAssertEqual(readConfigTarget(), "com.example.spaced")
    }

    func testWriteConfigRejectsEmptyValueAndKeepsPrevious() {
        XCTAssertTrue(writeConfigTarget("com.example.original"))
        XCTAssertFalse(writeConfigTarget(""))
        XCTAssertFalse(writeConfigTarget("   "))
        XCTAssertEqual(readConfigTarget(), "com.example.original")
    }

    func testReadConfigFallsBackToDefaultWhenMissing() {
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: guardConfigPath))
        XCTAssertEqual(readConfigTarget(), defaultTargetID)
    }

    func testReadConfigFallsBackToDefaultOnInvalidJson() {
        try? "not json".write(toFile: guardConfigPath, atomically: true, encoding: .utf8)
        XCTAssertEqual(readConfigTarget(), defaultTargetID)
    }

    // MARK: - Running-instance detection

    func testGuardRunningPIDIsNilWhenNoLockFile() {
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: guardLockPath))
        XCTAssertNil(guardRunningPID())
    }

    func testGuardRunningPIDIsNilForStalePid() {
        // A PID that is not running must not be reported as a live guard.
        try? "999999".write(toFile: guardLockPath, atomically: true, encoding: .utf8)
        XCTAssertNil(guardRunningPID())
    }

    func testGuardRunningPIDDetectsOwnProcess() {
        try? "\(getpid())".write(toFile: guardLockPath, atomically: true, encoding: .utf8)
        XCTAssertEqual(guardRunningPID(), getpid())
    }
}