import Darwin
import Foundation
import XCTest
@testable import CicadaCore
@testable import CicadaIPC

final class DaemonControlTests: XCTestCase {
    func testPairingApprovalRespectsExplicitLegacyScopes() throws {
        let limited = Data(#"{"action":"pairing_approve","pairingScopes":["read:status"]}"#.utf8)
        let empty = Data(#"{"action":"pairing_approve","pairingScopes":[]}"#.utf8)
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(DaemonControlRequest.self, from: limited).approvedPairingCommands,
                       ControlScope.commands(for: [.readStatus]))
        XCTAssertTrue(try decoder.decode(DaemonControlRequest.self, from: empty).approvedPairingCommands.isEmpty)
        let current = DaemonControlRequest(action: .pairingApprove, pairingRequestId: "phone")
        let decoded = try decoder.decode(DaemonControlRequest.self, from: JSONEncoder().encode(current))
        XCTAssertEqual(Set(decoded.approvedPairingCommands), Set(RemoteCommand.allCases.map(\.rawValue)))
    }

    func testDaemonControlRequestAndResponseRoundTrip() throws {
        let request = DaemonControlRequest(action: .grantList)
        let decodedRequest = try JSONDecoder().decode(
            DaemonControlRequest.self,
            from: try JSONEncoder().encode(request)
        )
        XCTAssertEqual(decodedRequest.action, .grantList)

        let response = DaemonControlResponse(ok: true, clientGrants: [])
        let decodedResponse = try JSONDecoder().decode(
            DaemonControlResponse.self,
            from: try JSONEncoder().encode(response)
        )
        XCTAssertTrue(decodedResponse.ok)
        XCTAssertEqual(decodedResponse.clientGrants?.count, 0)
    }

    func testClientReportsUnavailableSocket() {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-cicada-daemon-\(UUID().uuidString).sock")
            .path
        let client = UdsDaemonControlClient(socketPath: path, timeoutMs: 100)

        XCTAssertThrowsError(try client.grantList())
        XCTAssertThrowsError(try client.powerAssertionStart())
        XCTAssertThrowsError(try client.sentryStart())
    }

    /// 回归：客户端等不到回包先断开后，服务端再回包不能让整个进程被 SIGPIPE 杀掉。
    func testServerSurvivesClientThatLeftBeforeTheReply() throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("cicada-ctl-\(UUID().uuidString.prefix(8)).sock")
            .path
        let server = UdsDaemonControlServer(socketPath: path)
        try server.start { _ in
            Thread.sleep(forTimeInterval: 0.3)
            return DaemonControlResponse(ok: true)
        }
        defer { server.stop() }

        let impatient = UdsDaemonControlClient(socketPath: path, timeoutMs: 100)
        XCTAssertThrowsError(try impatient.grantList())

        // 服务端按顺序处理连接：这次请求拿到回包，说明上一次向已断开连接的回包已经发生过。
        let patient = UdsDaemonControlClient(socketPath: path, timeoutMs: 2000)
        XCTAssertTrue(try patient.grantList().ok)
    }

    /// 回归：服务端在 accept 后立刻关闭连接，客户端带 SO_NOSIGPIPE 写入不能被 SIGPIPE 杀掉。
    func testClientSurvivesPeerClosingImmediatelyAfterAccept() throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("cicada-eof-\(UUID().uuidString.prefix(8)).sock")
            .path
        _ = unlink(path)

        let listenFd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listenFd, 0)
        defer {
            close(listenFd)
            _ = unlink(path)
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        withUnsafeMutableBytes(of: &addr.sun_path) { buffer in
            buffer.initializeMemory(as: CChar.self, repeating: 0)
            _ = path.withCString { src in
                strncpy(buffer.baseAddress?.assumingMemoryBound(to: CChar.self), src, maxLen - 1)
            }
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenFd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(listen(listenFd, 4), 0)

        let accepted = expectation(description: "peer accepted and closed")
        DispatchQueue.global().async {
            let clientFd = accept(listenFd, nil, nil)
            if clientFd >= 0 {
                close(clientFd)
            }
            accepted.fulfill()
        }

        let client = UdsDaemonControlClient(socketPath: path, timeoutMs: 300)
        XCTAssertThrowsError(try client.powerAssertionStop())
        wait(for: [accepted], timeout: 2.0)
    }

    /// 回归：授权记录多了以后回包超过一次读取的大小（8192 字节），客户端必须读完整。
    func testClientReadsReplyLargerThanOneBuffer() throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("cicada-ctl-\(UUID().uuidString.prefix(8)).sock")
            .path
        let grants = (0..<40).map { index in
            ClientGrant(
                grantId: "grant-\(index)",
                deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF",
                name: "Phone",
                tokenHash: String(repeating: "h", count: 64),
                tokenPreview: "preview",
                allowedCommands: RemoteCommand.allCases.map(\.rawValue),
                expiresAt: 2,
                createdAt: 1,
                updatedAt: 1
            )
        }
        let server = UdsDaemonControlServer(socketPath: path)
        try server.start { _ in DaemonControlResponse(ok: true, clientGrants: grants) }
        defer { server.stop() }

        let response = try UdsDaemonControlClient(socketPath: path).grantList()

        XCTAssertEqual(response.clientGrants?.count, 40)
    }

    /// 回归：超大回包（>1MB、多块 recv）与分片请求帧（split-write）均必须正确解码。
    func testClientReadsMultiChunkMegabyteReplyAndServerHandlesSplitWriteRequest() throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("cicada-big-\(UUID().uuidString.prefix(8)).sock")
            .path
        let grants = (0 ..< 3000).map { index in
            ClientGrant(
                grantId: "grant-big-\(index)",
                deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF",
                name: "Phone \(index)",
                tokenHash: String(repeating: "h", count: 43),
                tokenPreview: "cicada_tk_prev...1234",
                allowedCommands: ["ping", "status", "work_session_start", "work_session_stop"],
                expiresAt: 2_000_000_000_000,
                createdAt: 1,
                updatedAt: 1
            )
        }
        let server = UdsDaemonControlServer(socketPath: path)
        try server.start { req in
            if req.action == .grantList {
                return DaemonControlResponse(ok: true, clientGrants: grants)
            }
            return DaemonControlResponse(ok: true, code: "action:\(req.action.rawValue)")
        }
        defer { server.stop() }

        let response = try UdsDaemonControlClient(socketPath: path, timeoutMs: 5_000).grantList()
        XCTAssertEqual(response.clientGrants?.count, 3000)
        XCTAssertEqual(response.clientGrants?.last?.grantId, "grant-big-2999")

        // 分片写入请求到 UdsDaemonControlServer，验证服务端循环 recv 至 0x0A
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.initializeMemory(as: CChar.self, repeating: 0)
            _ = path.withCString { src in
                strncpy(buf.baseAddress?.assumingMemoryBound(to: CChar.self), src, maxLen - 1)
            }
        }
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(connected, 0)

        let chunks = [
            Data(#"{"act"#.utf8),
            Data(#"ion":"work_ses"#.utf8),
            Data(#"sion_status"}"#.utf8) + Data([0x0A]),
        ]
        for chunk in chunks {
            let written = chunk.withUnsafeBytes { send(fd, $0.baseAddress, chunk.count, 0) }
            XCTAssertEqual(written, chunk.count)
            usleep(5_000)
        }
        var replyBuf = [UInt8](repeating: 0, count: 1024)
        let readLen = recv(fd, &replyBuf, replyBuf.count, 0)
        XCTAssertGreaterThan(readLen, 0)
        let replyData = Data(replyBuf.prefix(Int(readLen)).prefix(while: { $0 != 0x0A }))
        let decoded = try JSONDecoder().decode(DaemonControlResponse.self, from: replyData)
        XCTAssertTrue(decoded.ok)
        XCTAssertEqual(decoded.code, "action:work_session_status")
    }

    func testClientGrantControlPayloadsRoundTrip() throws {
        let request = DaemonControlRequest(
            action: .grantCreate,
            name: "Phone",
            commands: ["ping", "status"],
            ttlMs: 60_000
        )
        let decodedRequest = try JSONDecoder().decode(
            DaemonControlRequest.self,
            from: try JSONEncoder().encode(request)
        )
        XCTAssertEqual(decodedRequest.action, .grantCreate)
        XCTAssertEqual(decodedRequest.name, "Phone")
        XCTAssertEqual(decodedRequest.commands, ["ping", "status"])
        XCTAssertEqual(decodedRequest.ttlMs, 60_000)

        let grant = ClientGrant(
            grantId: "grant-1",
            deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF",
            name: "Phone",
            tokenHash: "hash",
            tokenPreview: "cicada_tk_ab...1234",
            allowedCommands: ["ping"],
            expiresAt: 2,
            createdAt: 1,
            updatedAt: 1
        )
        let response = DaemonControlResponse(ok: true, clientToken: "cicada_tk_secret", clientGrant: grant)
        let decodedResponse = try JSONDecoder().decode(
            DaemonControlResponse.self,
            from: try JSONEncoder().encode(response)
        )
        XCTAssertEqual(decodedResponse.clientToken, "cicada_tk_secret")
        XCTAssertEqual(decodedResponse.clientGrant?.grantId, "grant-1")
    }

    func testPowerAssertionControlPayloadsRoundTrip() throws {
        let request = DaemonControlRequest(action: .powerAssertionStart)
        let decodedRequest = try JSONDecoder().decode(
            DaemonControlRequest.self,
            from: try JSONEncoder().encode(request)
        )
        XCTAssertEqual(decodedRequest.action, .powerAssertionStart)

        let result = CommandExecutionResult(success: true, message: "防休眠已启动")
        let response = DaemonControlResponse(ok: true, commandResult: result)
        let decodedResponse = try JSONDecoder().decode(
            DaemonControlResponse.self,
            from: try JSONEncoder().encode(response)
        )
        XCTAssertEqual(decodedResponse.commandResult, result)
    }

    func testSentryControlPayloadsRoundTrip() throws {
        let request = DaemonControlRequest(action: .sentryStart)
        let decodedRequest = try JSONDecoder().decode(
            DaemonControlRequest.self,
            from: try JSONEncoder().encode(request)
        )
        XCTAssertEqual(decodedRequest.action, .sentryStart)

        let result = CommandExecutionResult(success: true, message: "Sentry started")
        let response = DaemonControlResponse(ok: true, commandResult: result)
        let decodedResponse = try JSONDecoder().decode(
            DaemonControlResponse.self,
            from: try JSONEncoder().encode(response)
        )
        XCTAssertEqual(decodedResponse.commandResult, result)
    }

    func testSentinelControlPayloadsRoundTrip() throws {
        let request = SentinelControlRequest(action: .start)
        let decodedRequest = try JSONDecoder().decode(
            SentinelControlRequest.self,
            from: try JSONEncoder().encode(request)
        )
        XCTAssertEqual(decodedRequest.action, .start)

        let response = SentinelControlResponse(
            ok: true,
            message: "Running",
            status: SentinelStatusSnapshot(
                state: "Running",
                activityHint: "",
                recordingEnabled: false,
                sleepHoldActive: true,
                sleepHoldSessionId: "cicada-daemon-power-assertion"
            )
        )
        let decodedResponse = try JSONDecoder().decode(
            SentinelControlResponse.self,
            from: try JSONEncoder().encode(response)
        )
        XCTAssertEqual(decodedResponse, response)
    }

    func testSentinelInstallRemovesLegacyNotifierLaunchAgentAndBinary() throws {
        let fixture = try SentinelAppManagerFixture()
        try fixture.createSourceApp()
        try fixture.createLegacyNotifierArtifacts()

        try fixture.manager.install(sourceAppPath: fixture.sourceAppPath)

        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.paths.legacyNotifierPlistPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.paths.legacyNotifierBinaryPath))
        XCTAssertTrue(fixture.runner.calls.contains(.init("/bin/launchctl", ["stop", fixture.paths.legacyNotifierLabel])))
        XCTAssertTrue(fixture.runner.calls.contains(.init("/bin/launchctl", ["unload", fixture.paths.legacyNotifierPlistPath])))
    }

    func testSentinelInstallUsesCrashOnlyKeepAlive() throws {
        let fixture = try SentinelAppManagerFixture()
        try fixture.createSourceApp()

        try fixture.manager.install(sourceAppPath: fixture.sourceAppPath)

        let data = try Data(contentsOf: URL(fileURLWithPath: fixture.paths.sentinelPlistPath))
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        )
        let keepAlive = try XCTUnwrap(plist["KeepAlive"] as? [String: Any])
        let programArguments = try XCTUnwrap(plist["ProgramArguments"] as? [String])
        let environmentVariables = try XCTUnwrap(plist["EnvironmentVariables"] as? [String: String])
        XCTAssertEqual(keepAlive["Crashed"] as? Bool, true)
        XCTAssertFalse(plist["KeepAlive"] is Bool)
        XCTAssertEqual(
            programArguments,
            [fixture.paths.sentinelAppPath + "/Contents/MacOS/Cicada"]
        )
        XCTAssertEqual(
            environmentVariables,
            [
                "CICADA_DAEMON_SOCKET": fixture.paths.daemonSocketPath,
                "CICADA_NOTIFIER_SOCKET": fixture.paths.notifierSocketPath,
                "CICADA_SENTINEL_SOCKET": fixture.paths.sentinelSocketPath,
            ]
        )
    }

    func testSentinelInstallRemovesLegacySentryApp() throws {
        let fixture = try SentinelAppManagerFixture()
        try fixture.createSourceApp()
        try fixture.createLegacySentinelApp()

        try fixture.manager.install(sourceAppPath: fixture.sourceAppPath)

        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.paths.sentinelAppPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.paths.legacySentinelAppPath))
    }

    func testSentinelInstallMigratesLegacySourceAppExecutableAndInfoPlist() throws {
        let fixture = try SentinelAppManagerFixture()
        try fixture.createLegacySentinelApp(includeInfoPlist: true)

        try fixture.manager.install(sourceAppPath: fixture.paths.legacySentinelAppPath)

        let executable = fixture.paths.sentinelAppPath + "/Contents/MacOS/Cicada"
        XCTAssertTrue(FileManager.default.fileExists(atPath: executable))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.paths.legacySentinelAppPath))

        let data = try Data(
            contentsOf: URL(fileURLWithPath: fixture.paths.sentinelAppPath)
                .appendingPathComponent("Contents/Info.plist")
        )
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        )
        XCTAssertEqual(plist["CFBundleExecutable"] as? String, "Cicada")
        XCTAssertEqual(plist["CFBundleDisplayName"] as? String, "Cicada")
        XCTAssertEqual(plist["CFBundleIdentifier"] as? String, "com.cicada.sentinel")
    }

    func testSentinelStopLeavesLaunchAgentLoaded() throws {
        let fixture = try SentinelAppManagerFixture()

        fixture.manager.stop()

        XCTAssertTrue(fixture.runner.calls.contains(.init("/bin/launchctl", ["stop", fixture.paths.sentinelLabel])))
        XCTAssertFalse(fixture.runner.calls.contains(.init("/bin/launchctl", ["unload", fixture.paths.sentinelPlistPath])))
    }

    func testSentinelEnsureStartedWaitsForNotifierSocketInsteadOfControlSocketOnly() throws {
        let fixture = try SentinelAppManagerFixture()
        try fixture.createInstalledSentinel()
        try FileManager.default.createDirectory(
            atPath: (fixture.paths.sentinelSocketPath as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: fixture.paths.sentinelSocketPath, contents: Data())
        fixture.runner.listStdout = fixture.paths.sentinelLabel

        XCTAssertFalse(fixture.manager.ensureStarted())
    }

    func testSentinelStatusIgnoresStaleNotifierSocketFile() throws {
        let fixture = try SentinelAppManagerFixture()
        try fixture.createInstalledSentinel()
        try FileManager.default.createDirectory(
            atPath: (fixture.paths.notifierSocketPath as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: fixture.paths.notifierSocketPath, contents: Data())
        fixture.runner.listStdout = fixture.paths.sentinelLabel

        let status = fixture.manager.status()

        XCTAssertFalse(status.notifierSocketReady)
        XCTAssertFalse(status.running)
        XCTAssertFalse(fixture.manager.ensureStarted())
    }

    func testSentinelStatusRequiresNotifierAndControlSockets() throws {
        let fixture = try SentinelAppManagerFixture()
        try fixture.createInstalledSentinel()
        fixture.runner.listStdout = fixture.paths.sentinelLabel

        let notifierServer = try UnixSocketServer(path: fixture.paths.notifierSocketPath)
        var status = fixture.manager.status()
        XCTAssertTrue(status.notifierSocketReady)
        XCTAssertFalse(status.sentinelSocketReady)
        XCTAssertFalse(status.running)

        let sentinelServer = try UnixSocketServer(path: fixture.paths.sentinelSocketPath)
        status = fixture.manager.status()
        XCTAssertTrue(status.notifierSocketReady)
        XCTAssertTrue(status.sentinelSocketReady)
        XCTAssertTrue(status.running)

        _ = notifierServer
        _ = sentinelServer
    }

    func testSentinelStatusRecognizesDirectLaunchApplicationBundleIdentifier() throws {
        let fixture = try SentinelAppManagerFixture()
        fixture.runner.listStdout = "12345\t0\tapplication.com.ahua.cicada.999999.1000000"

        let notifierServer = try UnixSocketServer(path: fixture.paths.notifierSocketPath)
        let sentinelServer = try UnixSocketServer(path: fixture.paths.sentinelSocketPath)
        let status = fixture.manager.status()

        XCTAssertTrue(status.notifierSocketReady)
        XCTAssertTrue(status.sentinelSocketReady)
        XCTAssertTrue(status.running)

        _ = notifierServer
        _ = sentinelServer
    }

    func testSentinelInstallSkipsLegacyLaunchctlWhenNoLegacyArtifactsExist() throws {
        let fixture = try SentinelAppManagerFixture()
        try fixture.createSourceApp()

        try fixture.manager.install(sourceAppPath: fixture.sourceAppPath)

        XCTAssertFalse(fixture.runner.calls.contains(.init("/bin/launchctl", ["stop", fixture.paths.legacyNotifierLabel])))
        XCTAssertFalse(fixture.runner.calls.contains(.init("/bin/launchctl", ["unload", fixture.paths.legacyNotifierPlistPath])))
    }

    func testSentinelStatusSkipsLaunchctlWhenSocketsAreNotReady() throws {
        let fixture = try SentinelAppManagerFixture()
        try fixture.createInstalledSentinel()

        let status = fixture.manager.status()

        XCTAssertFalse(status.running)
        XCTAssertTrue(status.installed)
        XCTAssertTrue(fixture.runner.calls.isEmpty, "Should not invoke launchctl when sockets are not ready")
    }
}

private struct ProcessCall: Equatable {
    let command: String
    let args: [String]

    init(_ command: String, _ args: [String]) {
        self.command = command
        self.args = args
    }
}

private final class RecordingProcessRunner: ProcessRunning {
    private(set) var calls: [ProcessCall] = []
    var listStdout = ""

    func run(_ command: String, args: [String], timeoutMs _: Int) -> ProcessResult {
        calls.append(.init(command, args))
        if command == "/bin/launchctl", args == ["list"] {
            return ProcessResult(stdout: listStdout, stderr: "", code: 0)
        }
        return ProcessResult(stdout: "", stderr: "", code: 0)
    }
}

private final class SentinelAppManagerFixture {
    let root: URL
    let paths: SentinelAppRuntimePaths
    let runner = RecordingProcessRunner()
    let manager: SentinelAppManager
    let sourceAppPath: String

    init() throws {
        root = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("csm-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let cicadaHome = home.appendingPathComponent(".cicada", isDirectory: true)
        let runDir = cicadaHome.appendingPathComponent("run", isDirectory: true)
        let appsDir = cicadaHome.appendingPathComponent("apps", isDirectory: true)
        let binDir = cicadaHome.appendingPathComponent("bin", isDirectory: true)
        let applicationsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let launchAgentsDir = home.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        paths = SentinelAppRuntimePaths(
            runDir: runDir.path,
            sentinelLabel: "com.cicada.sentinel.test",
            sentinelAppPath: applicationsDir.appendingPathComponent("Cicada.app", isDirectory: true).path,
            legacySentinelAppPath: appsDir.appendingPathComponent("Sentry.app", isDirectory: true).path,
            sentinelExecutableName: "Cicada",
            sentinelPlistPath: launchAgentsDir.appendingPathComponent("com.cicada.sentinel.test.plist").path,
            sentinelStdoutPath: cicadaHome.appendingPathComponent("sentinel.stdout.log").path,
            sentinelStderrPath: cicadaHome.appendingPathComponent("sentinel.stderr.log").path,
            notifierSocketPath: runDir.appendingPathComponent("notifier.sock").path,
            sentinelSocketPath: runDir.appendingPathComponent("sentinel.sock").path,
            daemonSocketPath: runDir.appendingPathComponent("daemon.sock").path,
            legacyNotifierLabel: "com.cicada.notifier.test",
            legacyNotifierPlistPath: launchAgentsDir.appendingPathComponent("com.cicada.notifier.test.plist").path,
            legacyNotifierBinaryPath: binDir.appendingPathComponent("cicada-notifier").path
        )
        sourceAppPath = root.appendingPathComponent("source/Cicada.app", isDirectory: true).path
        manager = SentinelAppManager(
            runner: runner,
            paths: paths,
            waitForNotifierAttempts: 1,
            waitIntervalMicros: 0
        )
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    func createSourceApp() throws {
        let executable = URL(fileURLWithPath: sourceAppPath)
            .appendingPathComponent("Contents/MacOS/Cicada")
        try FileManager.default.createDirectory(
            at: executable.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: executable.path, contents: Data())
    }

    func createLegacyNotifierArtifacts() throws {
        try FileManager.default.createDirectory(
            atPath: (paths.legacyNotifierPlistPath as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            atPath: (paths.legacyNotifierBinaryPath as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: paths.legacyNotifierPlistPath, contents: Data())
        FileManager.default.createFile(atPath: paths.legacyNotifierBinaryPath, contents: Data())
    }

    func createInstalledSentinel() throws {
        let executable = URL(fileURLWithPath: paths.sentinelAppPath)
            .appendingPathComponent("Contents/MacOS/Cicada")
        try FileManager.default.createDirectory(
            at: executable.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: executable.path, contents: Data())
        try FileManager.default.createDirectory(
            atPath: (paths.sentinelPlistPath as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: paths.sentinelPlistPath, contents: Data())
    }

    func createLegacySentinelApp(includeInfoPlist: Bool = false) throws {
        let executable = URL(fileURLWithPath: paths.legacySentinelAppPath)
            .appendingPathComponent("Contents/MacOS/Sentry")
        try FileManager.default.createDirectory(
            at: executable.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: executable.path, contents: Data())
        if includeInfoPlist {
            let infoPlist = executable
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Info.plist")
            let plist: [String: Any] = [
                "CFBundleDisplayName": "Sentry",
                "CFBundleExecutable": "Sentry",
                "CFBundleIdentifier": "com.cicada.sentinel",
            ]
            let data = try PropertyListSerialization.data(
                fromPropertyList: plist,
                format: .xml,
                options: 0
            )
            try data.write(to: infoPlist)
        }
    }
}

private final class UnixSocketServer {
    private let fd: Int32
    private let path: String

    init(path: String) throws {
        self.path = path
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )

        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        if fd < 0 {
            throw POSIXError(.EIO)
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxPathLength = MemoryLayout.size(ofValue: addr.sun_path)
        guard path.utf8.count < maxPathLength else {
            close(fd)
            throw DaemonControlError.socketPathTooLong
        }

        unlink(path)
        withUnsafeMutableBytes(of: &addr.sun_path) { buffer in
            buffer.initializeMemory(as: CChar.self, repeating: 0)
            _ = path.withCString { source in
                strncpy(buffer.baseAddress?.assumingMemoryBound(to: CChar.self), source, maxPathLength - 1)
            }
        }

        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if bound != 0 {
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        if listen(fd, 4) != 0 {
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    deinit {
        close(fd)
        unlink(path)
    }
}
