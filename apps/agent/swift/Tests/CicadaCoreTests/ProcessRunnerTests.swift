import Foundation
import XCTest
@testable import CicadaCore

final class ProcessRunnerTests: XCTestCase {
    func testRunHandlesStdoutLargerThan64KiBWithoutDeadlock() {
        let runner = ProcessRunner()
        let start = Date()
        let result = runner.run("/usr/bin/perl", args: ["-e", "print 'A' x 80000"], timeoutMs: 3_000)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(result.stdout.utf8.count, 80_000)
        XCTAssertTrue(result.stderr.isEmpty)
        XCTAssertLessThan(elapsed, 1.5, "Should drain >64KiB pipe concurrently without deadlocking")
    }

    func testRunHandlesLargeStdoutAndStderrSimultaneously() {
        let runner = ProcessRunner()
        let script = "print STDOUT 'O' x 72000; print STDERR 'E' x 72000;"
        let result = runner.run("/usr/bin/perl", args: ["-e", script], timeoutMs: 3_000)

        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(result.stdout.utf8.count, 72_000)
        XCTAssertEqual(result.stderr.utf8.count, 72_000)
    }

    func testRunTerminatesTimedOutSubprocessCleanly() {
        let runner = ProcessRunner()
        let start = Date()
        let result = runner.run("/bin/sleep", args: ["5"], timeoutMs: 120)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(result.code, 124)
        XCTAssertTrue(result.stderr.contains("超时"))
        XCTAssertLessThan(elapsed, 1.0)
    }

    func testRunReturns127ForMissingExecutable() {
        let runner = ProcessRunner()
        let result = runner.run("/nonexistent/cicada-missing-binary-\(UUID().uuidString)", timeoutMs: 1_000)

        XCTAssertEqual(result.code, 127)
        XCTAssertFalse(result.stderr.isEmpty)
    }

    func testCommandExistsResolvesPathAndRejectsDirectoriesOrMissing() {
        let runner = ProcessRunner()

        XCTAssertTrue(runner.commandExists("sh"))
        XCTAssertTrue(runner.commandExists("/bin/sh"))
        XCTAssertFalse(runner.commandExists(""))
        XCTAssertFalse(runner.commandExists("/usr/bin"))
        XCTAssertFalse(runner.commandExists("cicada_nonexistent_cmd_\(UUID().uuidString)"))
    }

    func testIsProcessRunningDetectsLiveProcessAndRejectsMissing() throws {
        let runner = ProcessRunner()
        let currentName = ProcessInfo.processInfo.processName

        XCTAssertTrue(runner.isProcessRunning(currentName))
        XCTAssertFalse(runner.isProcessRunning(""))
        XCTAssertFalse(runner.isProcessRunning("cicada_missing_proc_\(UUID().uuidString)"))
    }
}
