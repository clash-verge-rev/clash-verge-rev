import XCTest
import Foundation
@testable import ClashVergeCore

final class ScriptRunnerTests: XCTestCase {
    private func helperPath() -> String? {
        guard let path = ProcessInfo.processInfo.environment["CLASH_VERGE_SCRIPT_RUNNER"], !path.isEmpty,
              FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return path
    }

    func testExternalScriptRunnerCompletesAndReturnsLogs() throws {
        guard helperPath() != nil else { throw XCTSkip("ClashVergeScriptRunner is not available") }
        let script = """
        function main(config, profileName) {
          console.log("running", profileName);
          config["from-runner"] = true;
          return config;
        }
        """
        XCTAssertTrue(try ConfigRenderer.validateScript(script))
        XCTAssertFalse(try ConfigRenderer.validateScript("const main = 1;"))
        XCTAssertThrowsError(try ConfigRenderer.validateScript("function main( {")) { error in
            XCTAssertTrue(error is ScriptError)
        }

        let rendered = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: try YAMLValue.parse("mode: rule\n"),
            profileName: "Runner Profile",
            profileScript: script,
            clashConfig: ClashConfig.template(),
            verge: VergeConfig()
        ))
        XCTAssertEqual(rendered.config["from-runner"]?.boolValue, true)
        let logs = rendered.scriptLogs["profile"] ?? []
        XCTAssertTrue(logs.contains { $0.message.contains("running Runner Profile") }, "\(logs)")
    }

    func testExternalScriptRunnerTimeoutIsReported() throws {
        guard helperPath() != nil else { throw XCTSkip("ClashVergeScriptRunner is not available") }
        let start = Date()
        XCTAssertThrowsError(try ConfigRenderer.validateScript("while (true) {}")) { error in
            XCTAssertTrue(error.localizedDescription.lowercased().contains("timed out"), error.localizedDescription)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 8.0)

        let startRender = Date()
        let rendered = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: try YAMLValue.parse("mode: rule\n"),
            profileName: "Timeout",
            profileScript: "function main(config) { while (true) {} }",
            clashConfig: ClashConfig.template(),
            verge: VergeConfig()
        ))
        XCTAssertLessThan(Date().timeIntervalSince(startRender), 8.0)
        // A timed-out script must leave the config unchanged and log an exception.
        XCTAssertEqual(rendered.config["mode"]?.stringValue, "rule")
        let logs = rendered.scriptLogs["profile"] ?? []
        XCTAssertTrue(logs.contains { $0.level == "exception" && $0.message.lowercased().contains("timed out") }, "\(logs)")
    }
}
