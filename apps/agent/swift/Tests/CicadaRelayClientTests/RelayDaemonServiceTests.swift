import Foundation
import XCTest
@testable import CicadaCore
@testable import CicadaRelayClient

private final class MockCommandGateway: CommandExecuting {
    private(set) var executedCommands: [String] = []

    func execute(command rawCommand: String) -> CommandExecutionResult {
        executedCommands.append(rawCommand)
        return CommandExecutionResult(success: true, message: "ok")
    }

    func execute(command rawCommand: String, params: [String: String]) -> CommandExecutionResult {
        execute(command: rawCommand)
    }
}

final class RelayDaemonServiceTests: XCTestCase {
    func testConnectionLifecycleChoosesStopOrReconnect() {
        XCTAssertEqual(
            RelayConnectionLifecycle.disconnectionAction(
                isStopping: true,
                autoConnect: true,
                enableAutoReconnect: true
            ),
            .stop
        )
        XCTAssertEqual(
            RelayConnectionLifecycle.disconnectionAction(
                isStopping: false,
                autoConnect: false,
                enableAutoReconnect: true
            ),
            .stop
        )
        XCTAssertEqual(
            RelayConnectionLifecycle.disconnectionAction(
                isStopping: false,
                autoConnect: true,
                enableAutoReconnect: false
            ),
            .stop
        )
        XCTAssertEqual(
            RelayConnectionLifecycle.disconnectionAction(
                isStopping: false,
                autoConnect: true,
                enableAutoReconnect: true
            ),
            .reconnect
        )
    }

    func testReconnectDelayGrowsPerAttemptAndCapsAtOneMinute() {
        XCTAssertEqual(RelayConnectionLifecycle.reconnectDelayMs(attempt: 1, reconnectIntervalMs: 500), 1_000)
        XCTAssertEqual(RelayConnectionLifecycle.reconnectDelayMs(attempt: 3, reconnectIntervalMs: 5_000), 15_000)
        XCTAssertEqual(RelayConnectionLifecycle.reconnectDelayMs(attempt: 10, reconnectIntervalMs: 10_000), 60_000)
        // 旧实现第 11 次即放弃重连；现在不设上限，等待时间封顶 60 秒。
        XCTAssertEqual(RelayConnectionLifecycle.reconnectDelayMs(attempt: 11, reconnectIntervalMs: 5_000), 55_000)
        XCTAssertEqual(RelayConnectionLifecycle.reconnectDelayMs(attempt: 1_000, reconnectIntervalMs: 5_000), 60_000)
    }

    func testPongTimeoutPolicyPreservesStrictThreshold() {
        // 无未完成 ping：永不超时。
        XCTAssertFalse(
            RelayConnectionLifecycle.isPongTimedOut(
                awaitingPongSince: nil,
                now: Date(timeIntervalSince1970: 1_000_000),
                timeoutMs: 2_000
            )
        )
        // 有未完成 ping：严格阈值，超过 timeoutMs 才算超时。
        let sentAt = Date(timeIntervalSince1970: 10)
        XCTAssertFalse(
            RelayConnectionLifecycle.isPongTimedOut(
                awaitingPongSince: sentAt,
                now: Date(timeIntervalSince1970: 12),
                timeoutMs: 2_000
            )
        )
        XCTAssertTrue(
            RelayConnectionLifecycle.isPongTimedOut(
                awaitingPongSince: sentAt,
                now: Date(timeIntervalSince1970: 12.001),
                timeoutMs: 2_000
            )
        )
    }

    func testRelayMessageCodecRecognizesIncomingMessages() {
        XCTAssertTrue(RelayMessageCodec.isPong("{\"type\":\"pong\"}"))
        XCTAssertFalse(RelayMessageCodec.isPong("{\"type\":\"ping\"}"))
        XCTAssertEqual(
            RelayMessageCodec.grantUpdateAcknowledgement(
                "{\"type\":\"grant_update_ack\",\"ok\":false,\"code\":\"rejected\"}"
            ),
            GrantUpdateAcknowledgement(accepted: false, code: "rejected")
        )
        XCTAssertEqual(
            RelayMessageCodec.controlCommand(
                "{\"type\":\"control_command\",\"id\":\"fallback\",\"data\":{\"grantId\":\"grant-1\",\"command\":\"ping\"}}"
            ),
            ControlRelayCommand(requestId: "fallback", grantId: "grant-1", command: "ping", params: [:])
        )
    }

    func testRelayMessageCodecPreservesOutgoingWireShape() throws {
        let ping = try XCTUnwrap(RelayMessageCodec.ping(timestamp: 123))
        let pingObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(ping.utf8)) as? [String: Any]
        )
        XCTAssertEqual(pingObject["type"] as? String, "ping")
        XCTAssertEqual(pingObject["timestamp"] as? String, "123")

        let result = try XCTUnwrap(RelayMessageCodec.controlResult(
            requestId: "req-1",
            command: "ping",
            ok: true,
            success: true,
            message: "ok",
            data: ["value": "ready"],
            sentAt: 456
        ))
        let resultObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any]
        )
        let resultData = try XCTUnwrap(resultObject["data"] as? [String: Any])
        XCTAssertEqual(resultObject["type"] as? String, "control_result")
        XCTAssertEqual(resultObject["sent_at"] as? Int64, 456)
        XCTAssertEqual(resultData["requestId"] as? String, "req-1")
        XCTAssertEqual(resultData["success"] as? Bool, true)
    }

    func testStartStaysIdleWhenAutoConnectDisabled() {
        let config = makeConfig(autoConnect: false)
        let commandGateway = MockCommandGateway()
        let service = RelayDaemonService(config: config, commandGateway: commandGateway)

        service.start()

        XCTAssertEqual(service.mode, "idle")
        XCTAssertEqual(service.connectionState, .idle)

        service.stop()
    }

    func testPongMessageDoesNotExecuteCommand() {
        let config = makeConfig(autoConnect: false)
        let commandGateway = MockCommandGateway()
        let service = RelayDaemonService(config: config, commandGateway: commandGateway)

        service.debugHandleRawMessage("{\"type\":\"pong\",\"timestamp\":123,\"data\":{\"deviceId\":\"MAC_0123456789ABCDEF0123456789ABCDEF\"}}")

        XCTAssertEqual(commandGateway.executedCommands, [])

        service.stop()
    }

    func testGrantUpdateAckDoesNotExecuteCommand() {
        let config = makeConfig(autoConnect: false)
        let commandGateway = MockCommandGateway()
        let service = RelayDaemonService(config: config, commandGateway: commandGateway)

        service.debugHandleRawMessage("{\"type\":\"grant_update_ack\",\"ok\":true,\"sent_at\":123}")

        XCTAssertEqual(commandGateway.executedCommands, [])

        service.stop()
    }

    func testControlCommandExecutesAndReturnsPlainResult() throws {
        let config = makeConfig(autoConnect: false)
        let commandGateway = MockCommandGateway()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-grant-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let grantStore = ClientGrantStore(path: tempDir.appendingPathComponent("client-grants.json").path)
        let grant = try grantStore.create(
            deviceId: config.deviceId,
            name: "test",
            commands: ["ping"],
            ttlMs: 60_000
        ).grant
        let service = RelayDaemonService(
            config: config,
            commandGateway: commandGateway,
            clientGrantStore: grantStore
        )

        service.debugHandleRawMessage("""
        {"type":"control_command","id":"req-1","data":{"requestId":"req-1","grantId":"\(grant.grantId)","command":"ping"}}
        """)

        XCTAssertEqual(commandGateway.executedCommands, ["ping"])
        let outgoing = service.debugOutgoingMessages()
        XCTAssertEqual(outgoing.count, 1)
        let response = try JSONSerialization.jsonObject(with: Data(outgoing[0].utf8)) as? [String: Any]
        let data = response?["data"] as? [String: Any]
        XCTAssertEqual(response?["type"] as? String, "control_result")
        XCTAssertEqual(data?["requestId"] as? String, "req-1")
        XCTAssertEqual(data?["success"] as? Bool, true)

        service.stop()
    }

    func testControlCommandDeniedByScopeDoesNotExecute() throws {
        let config = makeConfig(autoConnect: false)
        let commandGateway = MockCommandGateway()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-grant-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let grantStore = ClientGrantStore(path: tempDir.appendingPathComponent("client-grants.json").path)
        let grant = try grantStore.create(
            deviceId: config.deviceId,
            name: "test",
            commands: ["ping"],
            ttlMs: 60_000
        ).grant
        let service = RelayDaemonService(
            config: config,
            commandGateway: commandGateway,
            clientGrantStore: grantStore
        )

        service.debugHandleRawMessage("""
        {"type":"control_command","id":"req-2","data":{"requestId":"req-2","grantId":"\(grant.grantId)","command":"lock"}}
        """)

        XCTAssertEqual(commandGateway.executedCommands, [])
        let response = try JSONSerialization.jsonObject(with: Data(service.debugOutgoingMessages()[0].utf8)) as? [String: Any]
        let data = response?["data"] as? [String: Any]
        XCTAssertEqual(data?["ok"] as? Bool, false)
        XCTAssertEqual(data?["code"] as? String, "command_not_allowed")

        service.stop()
    }

    func testExecuteLocalCommandUsesCommandGateway() {
        let config = makeConfig(autoConnect: false)
        let commandGateway = MockCommandGateway()
        let service = RelayDaemonService(
            config: config,
            commandGateway: commandGateway
        )

        let result = service.executeLocalCommand("work_session_start")

        XCTAssertTrue(result.success)
        XCTAssertEqual(commandGateway.executedCommands, ["work_session_start"])
        service.stop()
    }

    func testConnectionTimeoutTransitionsToReconnectWait() {
        let config = makeConfig(
            autoConnect: true,
            enableAutoReconnect: true,
            reconnectInterval: 5000,
            connectionTimeout: 2000
        )
        let service = RelayDaemonService(
            config: config,
            commandGateway: MockCommandGateway()
        )

        service.debugSetConnectionState(.connected)
        service.debugSetAwaitingPong(Date(timeIntervalSince1970: 0))
        service.debugCheckConnectionHealth(now: Date(timeIntervalSince1970: 3))

        XCTAssertEqual(service.connectionState, .reconnectWait)

        service.stop()
    }

    func testStaleTaskPongTimeoutDoesNotTearDownActiveConnection() {
        let config = makeConfig(
            autoConnect: true,
            enableAutoReconnect: true,
            reconnectInterval: 5000,
            connectionTimeout: 2000
        )
        let service = RelayDaemonService(
            config: config,
            commandGateway: MockCommandGateway()
        )
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let staleTask = session.webSocketTask(with: URL(string: "wss://relay.example.com/relay/old")!)
        let currentTask = session.webSocketTask(with: URL(string: "wss://relay.example.com/relay/new")!)
        defer {
            staleTask.cancel()
            currentTask.cancel()
        }

        service.debugInstallTask(currentTask)
        service.debugSetConnectionState(.connected)
        service.debugSetAwaitingPong(Date(timeIntervalSince1970: 0))

        // Health check originating from staleTask must NOT tear down currentTask.
        service.debugCheckConnectionHealth(now: Date(timeIntervalSince1970: 10), expectedTask: staleTask)
        XCTAssertEqual(service.connectionState, .connected)

        // Health check matching currentTask still transitions cleanly.
        service.debugCheckConnectionHealth(now: Date(timeIntervalSince1970: 10), expectedTask: currentTask)
        XCTAssertEqual(service.connectionState, .reconnectWait)

        service.stop()
    }

    func testSinglePassRelayMessageCodecDecodesAllFrameKinds() {
        XCTAssertEqual(RelayMessageCodec.decodeIncoming(#"{"type":"pong"}"#), .pong)
        XCTAssertEqual(RelayMessageCodec.decodeIncoming(#"{"type":"pong","timestamp":42}"#), .pong)
        XCTAssertEqual(
            RelayMessageCodec.decodeIncoming(#"{"type":"grant_update_ack","ok":true,"code":"ok"}"#),
            .grantUpdateAck(GrantUpdateAcknowledgement(accepted: true, code: "ok"))
        )
        XCTAssertEqual(
            RelayMessageCodec.decodeIncoming(#"{"type":"control_command","id":"r1","data":{"grantId":"g1","command":"status","params":{"k":"v"}}}"#),
            .controlCommand(ControlRelayCommand(requestId: "r1", grantId: "g1", command: "status", params: ["k": "v"]))
        )
        XCTAssertEqual(RelayMessageCodec.decodeIncoming(#"{"type":"unknown_event"}"#), .ignored)
    }

    func testFastJitteredReconnectBackoffRecoversQuicklyOnTransientDropAndBacksOffOnHttp4xx() {
        // Transient disconnect: starts at 250ms and doubles up to 60s cap (with neutral jitter 0.5 -> 1.0x).
        XCTAssertEqual(
            RelayConnectionLifecycle.fastJitteredReconnectDelayMs(attempt: 1, reconnectIntervalMs: 5_000, reason: "agent_retryable_absence_4004", jitterUnit: 0.5),
            250
        )
        XCTAssertEqual(
            RelayConnectionLifecycle.fastJitteredReconnectDelayMs(attempt: 2, reconnectIntervalMs: 5_000, reason: "receive_failed", jitterUnit: 0.5),
            500
        )
        XCTAssertEqual(
            RelayConnectionLifecycle.fastJitteredReconnectDelayMs(attempt: 3, reconnectIntervalMs: 5_000, reason: "pong_timeout", jitterUnit: 0.5),
            1_000
        )
        XCTAssertEqual(
            RelayConnectionLifecycle.fastJitteredReconnectDelayMs(attempt: 20, reconnectIntervalMs: 5_000, reason: "receive_failed", jitterUnit: 1.0),
            60_000
        )

        // Jitter stays within ±15% band.
        let low = RelayConnectionLifecycle.fastJitteredReconnectDelayMs(attempt: 1, reconnectIntervalMs: 5_000, reason: "receive_failed", jitterUnit: 0.0)
        let high = RelayConnectionLifecycle.fastJitteredReconnectDelayMs(attempt: 1, reconnectIntervalMs: 5_000, reason: "receive_failed", jitterUnit: 1.0)
        XCTAssertEqual(low, 213)
        XCTAssertEqual(high, 288)

        // HTTP 4xx rejection preserves conservative configured backoff instead of hammering auth.
        XCTAssertEqual(
            RelayConnectionLifecycle.fastJitteredReconnectDelayMs(attempt: 1, reconnectIntervalMs: 5_000, reason: "http_401", jitterUnit: 0.5),
            5_000
        )
    }

    func testSteadyStateHeartbeatPongsThrottleRuntimeSnapshotDiskWrites() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-pong-throttle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let statePath = tempDir.appendingPathComponent("daemon.state.json").path

        let service = RelayDaemonService(
            config: makeConfig(autoConnect: false),
            commandGateway: MockCommandGateway(),
            statePath: statePath
        )

        func inode(_ path: String) -> UInt64 {
            var st = stat()
            guard stat(path, &st) == 0 else { return 0 }
            return st.st_ino
        }

        service.debugSetConnectionState(.connected)
        let afterConnectInode = inode(statePath)
        XCTAssertNotEqual(afterConnectInode, 0)

        // First pong transitions lastRttMs nil -> non-nil and persists once so UI sees RTT immediately.
        service.debugSetAwaitingPong(Date().addingTimeInterval(-0.02))
        service.debugHandleRawMessage(#"{"type":"pong"}"#)
        XCTAssertNotNil(service.lastRttMs)
        let afterFirstPongInode = inode(statePath)
        XCTAssertNotEqual(afterFirstPongInode, afterConnectInode)

        // Subsequent steady-state pongs update in-memory lastRttMs without rewriting daemon.state.json.
        for _ in 0 ..< 5 {
            service.debugSetAwaitingPong(Date().addingTimeInterval(-0.05))
            service.debugHandleRawMessage(#"{"type":"pong"}"#)
        }
        XCTAssertEqual(inode(statePath), afterFirstPongInode, "Steady-state pongs must throttle atomic state rewrites")

        // State transition still persists immediately.
        service.stop()
        XCTAssertNotEqual(inode(statePath), afterFirstPongInode)
    }

    private func makeConfig(
        autoConnect: Bool,
        enableAutoReconnect: Bool = true,
        reconnectInterval: Int = 5000,
        connectionTimeout: Int = 10000
    ) -> CicadaConfig {
        CicadaConfig(
            relayURL: "https://relay.example.com",
            deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF",
            autoConnect: autoConnect,
            enableAutoReconnect: enableAutoReconnect,
            reconnectInterval: reconnectInterval,
            heartbeatInterval: 30000,
            connectionTimeout: connectionTimeout
        )
    }
}
