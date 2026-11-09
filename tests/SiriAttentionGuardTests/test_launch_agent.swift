import XCTest
import Foundation
import ServiceManagement

@testable import AttentionGuard

/// Tests for the launchd login service the menu bar UI installs and removes.
final class LaunchAgentTests: XCTestCase {

    func testBundleAgentPlistUsesBundleProgramAndAgentEnvironment() {
        // SMAppService.agent requires the plist inside the app bundle and a
        // BundleProgram path relative to the bundle. BTM rejects
        // ProgramArguments for agent plists, so the guard mode is selected
        // through an environment variable instead.
        let xml = guardAgentPlistXML(bundleProgram: "Contents/MacOS/SiriAttentionGuard")
        guard let data = xml.data(using: .utf8),
              let parsed = CFPropertyListCreateWithData(nil, data as CFData, 0, nil, nil)?
                .takeUnretainedValue() as? [String: Any] else {
            XCTFail("bundle agent plist must parse")
            return
        }

        XCTAssertEqual(parsed["Label"] as? String, guardAgentLabel)
        XCTAssertEqual(parsed["BundleProgram"] as? String, "Contents/MacOS/SiriAttentionGuard")
        XCTAssertNil(parsed["ProgramArguments"])
        XCTAssertEqual(parsed["EnvironmentVariables"] as? [String: String],
                       ["SIRI_GUARD_AGENT": "1"])
        XCTAssertEqual(parsed["KeepAlive"] as? Bool, true)
        XCTAssertEqual(parsed["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(parsed["ThrottleInterval"] as? Int, 10)
    }

    func testBundleAgentPlistContainsNoAbsolutePaths() {
        // This plist is written at build time and sealed into the app bundle,
        // so it must work for every user. A per-user log path here would leak
        // the builder's home directory and break other machines.
        let xml = guardAgentPlistXML(bundleProgram: "Contents/MacOS/SiriAttentionGuard")
        XCTAssertFalse(xml.contains("<key>StandardOutPath</key>"))
        XCTAssertFalse(xml.contains("<key>StandardErrorPath</key>"))
        for line in xml.split(separator: "\n") where line.contains("<string>/") {
            XCTFail("bundle plist must not contain absolute paths: \(line)")
        }
    }

    func testAppendLogLineCreatesAndAppendsToTheLog() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let path = directory.appendingPathComponent("guard.log").path
        defer { try? FileManager.default.removeItem(at: directory) }

        appendLogLine("first", to: path)
        appendLogLine("second", to: path)

        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8),
                       "first\nsecond\n")
    }

    func testBundleAgentPlistNameAndPath() {
        XCTAssertEqual(guardAgentPlistName, "\(guardAgentLabel).plist")
        XCTAssertEqual(bundleAgentPlistRelativePath,
                       "Contents/Library/LaunchAgents/\(guardAgentPlistName)")
        XCTAssertEqual(bundleProgramRelativePath, "Contents/MacOS/SiriAttentionGuard")
    }

    func testAgentStatusDescriptions() {
        XCTAssertEqual(agentStatusDescription(.enabled), "enabled")
        XCTAssertEqual(agentStatusDescription(.requiresApproval), "requires approval")
        XCTAssertEqual(agentStatusDescription(.notRegistered), "not registered")
        XCTAssertEqual(agentStatusDescription(.notFound), "not found")
    }

    func testAgentPathIsInLaunchAgentsDirectory() {
        let path = guardAgentPath()
        XCTAssertTrue(path.hasSuffix("/Library/LaunchAgents/\(guardAgentLabel).plist"),
                      "agent must live in ~/Library/LaunchAgents (got \(path))")
        XCTAssertEqual(guardAgentLabel, "com.github.siri-attention-guard")
    }

    func testGeneratedPlistContainsExpectedServiceKeys() {
        let xml = guardAgentPlistXML(
            executablePath: "/Applications/Siri Attention Guard.app/Contents/MacOS/SiriAttentionGuard"
        )

        XCTAssertTrue(xml.contains("<key>Label</key>"))
        XCTAssertTrue(xml.contains(guardAgentLabel))
        XCTAssertTrue(xml.contains("--run"))
        XCTAssertTrue(xml.contains("--quiet"))
        XCTAssertTrue(xml.contains("<key>KeepAlive</key>"))
        XCTAssertTrue(xml.contains("<key>RunAtLoad</key>"))
        XCTAssertTrue(xml.contains("<key>ThrottleInterval</key>"))
    }

    func testGeneratedPlistParsesAsAPropertyList() {
        let xml = guardAgentPlistXML(
            executablePath: "/Applications/My App.app/Contents/MacOS/Guard"
        )
        guard let data = xml.data(using: .utf8) else {
            XCTFail("plist XML must be UTF-8 encodable")
            return
        }

        let parsedRef = CFPropertyListCreateWithData(nil, data as CFData, 0, nil, nil)
        guard let parsed = parsedRef?.takeUnretainedValue() else {
            XCTFail("generated plist must parse as a property list")
            return
        }
        guard let dict = parsed as? [String: Any] else {
            XCTFail("generated plist must parse as a dictionary")
            return
        }

        XCTAssertEqual(dict["Label"] as? String, guardAgentLabel)
        let arguments = dict["ProgramArguments"] as? [String]
        XCTAssertEqual(arguments, [
            "/Applications/My App.app/Contents/MacOS/Guard",
            "--run",
            "--quiet",
        ])
        XCTAssertEqual(dict["KeepAlive"] as? Bool, true)
        XCTAssertEqual(dict["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(dict["ThrottleInterval"] as? Int, 10)
        XCTAssertNil(dict["StandardOutPath"])
    }

    func testGeneratedPlistEscapesSpecialCharactersInPaths() {
        let xml = guardAgentPlistXML(
            executablePath: "/Applications/A & B <app>/guard"
        )
        XCTAssertTrue(xml.contains("A &amp; B &lt;app&gt;/guard"),
                      "path with & < > must be XML-escaped")
        XCTAssertFalse(xml.contains("A & B <app>"), "raw ampersand/angle brackets must not appear")
    }

    func testGuardLogPathIsIndependentOfAppLocation() {
        // The log must not be derived from the app bundle location: installing
        // the app to /Applications must not point the log at an unwritable path.
        XCTAssertEqual(guardLogPath, NSHomeDirectory() + "/Library/Logs/siri-attention-guard.log")
    }

    func testPlistForCurrentProcessHasNoAbsoluteLogPath() {
        // --print-agent-plist output: the single source of truth that both
        // guard-control.py and the menu bar UI write. It must not redirect
        // stdout, because the guard writes the log itself.
        let xml = agentPlistXMLForCurrentProcess(
            executablePath: "/Applications/My App.app/Contents/MacOS/Guard"
        )
        guard let data = xml.data(using: .utf8),
              let parsedRef = CFPropertyListCreateWithData(nil, data as CFData, 0, nil, nil)?.takeUnretainedValue(),
              let parsed = parsedRef as? [String: Any] else {
            XCTFail("plist for current process must parse as a property list")
            return
        }

        XCTAssertEqual(parsed["ProgramArguments"] as? [String], [
            "/Applications/My App.app/Contents/MacOS/Guard",
            "--run",
            "--quiet",
        ])
        XCTAssertNil(parsed["StandardOutPath"])
        XCTAssertNil(parsed["StandardErrorPath"])
    }
}
