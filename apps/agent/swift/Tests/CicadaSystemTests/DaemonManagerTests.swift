import Darwin
import Foundation
import XCTest
@testable import CicadaCore
@testable import CicadaSystem

private final class StubProcessRunner: ProcessRunning {
    struct Call: Equatable {
        let command: String
        let args: [String]
    }

    private(set) var calls: [Call] = []
    var result = ProcessResult(stdout: "", stderr: "", code: 113)

    func run(_ command: String, args: [String], timeoutMs _: Int) -> ProcessResult {
        calls.append(Call(command: command, args: args))
        return result
    }
}

final class DaemonManagerTests: XCTestCase {
    func testStatusShortCircuitsWithoutLaunchctlWhenDaemonSocketIsAlive() throws {
        let tempDir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cdm-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let socketPath = tempDir.appendingPathComponent("daemon.sock").path
        let listenFd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listenFd, 0)
        defer {
            close(listenFd)
            _ = unlink(socketPath)
        }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.initializeMemory(as: CChar.self, repeating: 0)
            _ = socketPath.withCString { src in
                strncpy(buf.baseAddress?.assumingMemoryBound(to: CChar.self), src, maxLen - 1)
            }
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenFd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(listen(listenFd, 4), 0)

        let runner = StubProcessRunner()
        let manager = DaemonManager(
            runner: runner,
            plistPath: tempDir.appendingPathComponent("missing.plist").path,
            socketPath: socketPath,
            daemonLabel: "com.cicada.agent.test"
        )

        let status = manager.status()
        XCTAssertTrue(status.running)
        XCTAssertTrue(status.installed)
        XCTAssertTrue(runner.calls.isEmpty, "Live daemon socket should short-circuit before spawning launchctl")
    }

    func testStatusUsesTargetedLaunchctlWhenSocketIsUnavailable() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cdm-fallback-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let runner = StubProcessRunner()
        runner.result = ProcessResult(
            stdout: """
            {
                "Label" = "com.cicada.agent.test";
                "LastExitStatus" = 0;
                "PID" = 4242;
            };
            """,
            stderr: "",
            code: 0
        )
        let manager = DaemonManager(
            runner: runner,
            plistPath: tempDir.appendingPathComponent("missing.plist").path,
            socketPath: tempDir.appendingPathComponent("missing.sock").path,
            daemonLabel: "com.cicada.agent.test"
        )

        let status = manager.status()
        XCTAssertTrue(status.running)
        XCTAssertTrue(status.installed)
        XCTAssertEqual(runner.calls, [.init(command: "/bin/launchctl", args: ["list", "com.cicada.agent.test"])])
    }

    func testHasLiveLaunchdServicePIDParsesTargetedOutputAccurately() {
        XCTAssertTrue(DaemonManager.hasLiveLaunchdServicePID(serviceOutput: "{\n\t\"PID\" = 708;\n};"))
        XCTAssertFalse(DaemonManager.hasLiveLaunchdServicePID(serviceOutput: "{\n\t\"LastExitStatus\" = 0;\n};"))
        XCTAssertFalse(DaemonManager.hasLiveLaunchdServicePID(serviceOutput: "{\n\t\"PID\" = 0;\n};"))
    }
}
