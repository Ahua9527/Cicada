import CryptoKit
import Foundation
import XCTest
@testable import CicadaCore
@testable import CicadaIPC
@testable import CicadaSystem

private final class StubProcessHandle: HeadlessTestProcessHandle, @unchecked Sendable {
    private let lock = NSLock()
    private var _cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _cancelled
    }

    func cancel() {
        lock.lock()
        _cancelled = true
        lock.unlock()
    }
}

private final class StubSentinelClient: SentinelControlClienting {
    private(set) var requests: [SentinelControlRequest] = []

    func request(_ request: SentinelControlRequest) throws -> SentinelControlResponse {
        requests.append(request)
        return SentinelControlResponse(
            ok: true,
            message: "ok:\(request.action.rawValue):\(request.theme ?? "default")",
            status: SentinelStatusSnapshot(
                state: "Idle",
                activityHint: "",
                recordingEnabled: false,
                sleepHoldActive: true,
                sleepHoldSessionId: "s-1",
                privacyShieldActive: true,
                privacyShieldTheme: "fluted_glass"
            )
        )
    }
}

private final class StubLock: NativeLockControlling {
    func lockScreen() -> Result<Void, NativeCommandError> { .success(()) }
    func isAccessibilityTrusted() -> Bool { true }
}

private final class StubPower: NativePowerControlling {
    var noSleepAssertionActive = false
    func startNoSleepAssertion() -> Result<String, NativeCommandError> {
        noSleepAssertionActive = true
        return .success("started")
    }
    func stopNoSleepAssertion() -> Result<String, NativeCommandError> {
        noSleepAssertionActive = false
        return .success("stopped")
    }
    func batteryDescription() -> String? { "92%" }
}

private final class StubDisplay: NativeDisplayControlling {
    func sleepDisplays() -> Result<Void, NativeCommandError> { .success(()) }
    func wakeDisplays() -> Result<Void, NativeCommandError> { .success(()) }
}

private final class StubSleepHold: SleepHoldLeasing {
    var isActive = false
    func start() -> Result<SleepHoldLeaseState, NativeCommandError> {
        isActive = true
        return .success(SleepHoldLeaseState(status: "active", sessionId: "lease-1"))
    }
    func stop() -> Result<SleepHoldLeaseState, NativeCommandError> {
        isActive = false
        return .success(SleepHoldLeaseState(status: "stopped", sessionId: "lease-1"))
    }
}

final class HeadlessTestAndControlTests: XCTestCase {
    func testFixedProfileCommandSpecsAndFilterValidation() {
        let swiftSpec = HeadlessTestRunner.commandSpec(
            profile: .swiftpm,
            filter: "CicadaUITests",
            workspacePath: "/tmp/repo"
        )
        XCTAssertEqual(swiftSpec.executablePath, "/usr/bin/swift")
        XCTAssertEqual(swiftSpec.arguments, ["test", "--package-path", "/tmp/repo/apps/agent/swift", "--filter", "CicadaUITests"])

        let xcodeSpec = HeadlessTestRunner.commandSpec(
            profile: .xcodebuild,
            filter: "SentryTests/SentryStabilityTests",
            workspacePath: "/tmp/repo"
        )
        XCTAssertEqual(xcodeSpec.executablePath, "/usr/bin/xcodebuild")
        XCTAssertTrue(xcodeSpec.arguments.contains("-only-testing:SentryTests/SentryStabilityTests"))

        XCTAssertTrue(HeadlessTestRunner.isValidFilter("CicadaUITests.PrivacyShieldTests"))
        XCTAssertFalse(HeadlessTestRunner.isValidFilter("foo; rm -rf /"))
        XCTAssertFalse(HeadlessTestRunner.isValidFilter("$(whoami)"))
        XCTAssertFalse(HeadlessTestRunner.isValidFilter("foo bar"))
    }

    func testHeadlessTestRunnerLifecyclePaginationAndCancel() throws {
        final class CallbackBox: @unchecked Sendable {
            var onLine: (@Sendable (String) -> Void)?
            var onFinish: (@Sendable (Int32, Bool) -> Void)?
        }
        let callbacks = CallbackBox()
        let stubHandle = StubProcessHandle()

        let runner = HeadlessTestRunner(
            defaultWorkspaceProvider: { "/tmp/repo" },
            executor: { _, _, _, onLine, onFinish in
                callbacks.onLine = onLine
                callbacks.onFinish = onFinish
                return .success(stubHandle)
            }
        )

        let started = try runner.start(profile: .swiftpm, filter: "PrivacyShieldTests").get()
        XCTAssertEqual(started.profile, .swiftpm)
        XCTAssertEqual(started.state, .running)

        callbacks.onLine?("line-1")
        callbacks.onLine?("line-2")
        callbacks.onLine?("line-3")

        let page1 = try runner.logs(sessionId: started.testSessionId, cursor: 0, limit: 2).get()
        XCTAssertEqual(page1.lines, ["line-1", "line-2"])
        XCTAssertEqual(page1.nextCursor, 2)
        XCTAssertTrue(page1.hasMore)

        let page2 = try runner.logs(sessionId: started.testSessionId, cursor: page1.nextCursor, limit: 10).get()
        XCTAssertEqual(page2.lines, ["line-3"])
        XCTAssertEqual(page2.nextCursor, 3)
        XCTAssertFalse(page2.hasMore)

        callbacks.onFinish?(0, false)
        let done = try runner.status(sessionId: started.testSessionId).get()
        XCTAssertEqual(done.state, .passed)
        XCTAssertEqual(done.exitCode, 0)

        let second = try runner.start(profile: .xcodebuild).get()
        let cancelled = try runner.cancel(sessionId: second.testSessionId).get()
        XCTAssertEqual(cancelled.state, .cancelled)
        XCTAssertTrue(stubHandle.isCancelled)
    }

    func testBonjourAdvertisementMetadataNeverAutoAuthorizes() {
        let meta = BonjourAdvertisementMetadata(
            deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF",
            displayName: "MacBook Pro · Studio",
            publicKeyFingerprint: "abcdef0123456789fedcba9876543210"
        )
        let txt = meta.makeTXTDictionary()
        XCTAssertEqual(BonjourAdvertisementMetadata.serviceType, "_cicada._tcp")
        XCTAssertEqual(txt["device_id"], "MAC_0123456789ABCDEF0123456789ABCDEF")
        XCTAssertEqual(txt["name"], "MacBook Pro · Studio")
        XCTAssertEqual(txt["fp"], "abcdef0123456789")
        XCTAssertEqual(txt["v"], "2")
        XCTAssertEqual(txt["auth"], "required")
    }

    func testGatewayExecutesWorkSessionPrivacyShieldAndHeadlessTestCommands() {
        let sentinel = StubSentinelClient()
        let runner = HeadlessTestRunner(
            defaultWorkspaceProvider: { "/tmp/repo" },
            executor: { _, _, _, onLine, onFinish in
                onLine("Test Suite 'All tests' passed")
                onFinish(0, false)
                return .success(StubProcessHandle())
            }
        )
        let policyDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-policy-\(UUID().uuidString)")
        let policyStore = LocalPolicyStore(path: policyDir.appendingPathComponent("local-policy.json").path)
        try? policyStore.save(LocalPolicy(bonjourEnabled: true, swiftpmEnabled: true, xcodebuildEnabled: false, defaultLeaseMinutes: 150))

        let gateway = MacOSCommandGateway(
            lockController: StubLock(),
            powerController: StubPower(),
            displayController: StubDisplay(),
            sleepHoldLeaseController: StubSleepHold(),
            sentinelControlClient: sentinel,
            headlessTestRunner: runner,
            localPolicyStore: policyStore
        )

        let wsStart = gateway.execute(
            command: "work_session_start",
            params: ["lease_minutes": 180, "privacy_shield": true, "theme": "fluted_glass"]
        )
        XCTAssertTrue(wsStart.success)
        XCTAssertEqual(wsStart.data?["lease_minutes"], "180")
        XCTAssertEqual(wsStart.data?["privacy_shield"], "active")
        XCTAssertEqual(sentinel.requests.last, SentinelControlRequest(action: .privacyShieldEnable, theme: "fluted_glass"))

        let wsStop = gateway.execute(command: "work_session_stop")
        XCTAssertTrue(wsStop.success)
        XCTAssertEqual(sentinel.requests.last, SentinelControlRequest(action: .privacyShieldDisable, theme: nil))

        let badProfile = gateway.execute(command: "test_run_start", params: ["profile": "bash"])
        XCTAssertFalse(badProfile.success)

        // Local policy disables xcodebuild by default.
        let blockedXcode = gateway.execute(command: "test_run_start", params: ["profile": "xcodebuild"])
        XCTAssertFalse(blockedXcode.success)
        XCTAssertTrue(blockedXcode.message.contains("本机策略未开放"))

        let runStart = gateway.execute(command: "test_run_start", params: ["profile": "swiftpm"])
        XCTAssertTrue(runStart.success)
        let sessionId = runStart.data?["test_session_id"] ?? ""
        XCTAssertTrue(sessionId.hasPrefix("tst_"))

        let runLogs = gateway.execute(command: "test_run_logs", params: ["test_session_id": sessionId, "cursor": 0])
        XCTAssertTrue(runLogs.success)
        XCTAssertTrue(runLogs.data?["logs"]?.contains("All tests") == true)

        // Rich structured status snapshot includes away_mode, shield_theme, lid_guard_active & active_test_session_id.
        let statusRes = gateway.execute(command: "status")
        XCTAssertTrue(statusRes.success)
        XCTAssertEqual(statusRes.data?["away_mode"], "privacy_shield")
        XCTAssertEqual(statusRes.data?["shield_theme"], "fluted_glass")
        XCTAssertEqual(statusRes.data?["active_test_session_id"], sessionId)
    }

    func testLocalControlServerExplicitPairingAndBearerCommandAuth() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-local-\(UUID().uuidString)")
        let grantStore = ClientGrantStore(path: tempDir.appendingPathComponent("grants.json").path)
        let deviceId = "MAC_0123456789ABCDEF0123456789ABCDEF"
        let fingerprint = "abcdef0123456789fedcba9876543210abcdef0123456789fedcba9876543210"
        let metadata = BonjourAdvertisementMetadata(
            deviceId: deviceId,
            displayName: "Studio Mac",
            publicKeyFingerprint: fingerprint
        )

        let server = LocalControlServer(
            metadata: metadata,
            grantStore: grantStore,
            commandExecutor: { command, _ in
                CommandExecutionResult(success: true, message: "executed:\(command)", data: ["cmd": command])
            }
        )

        // 1. Health endpoint exposes fingerprint & auth_required=true without granting control.
        let health = server.handleHTTPRequest(LocalControlHTTPRequest(method: "GET", path: "/v1/local/health"))
        XCTAssertEqual(health.status, 200)
        let healthJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: health.body) as? [String: Any])
        XCTAssertEqual(healthJSON["device_id"] as? String, deviceId)
        XCTAssertEqual(healthJSON["public_key_fingerprint"] as? String, fingerprint)
        XCTAssertEqual(healthJSON["auth_required"] as? Bool, true)

        // 2. Unauthenticated command is rejected.
        let unauthCmd = server.handleHTTPRequest(LocalControlHTTPRequest(
            method: "POST",
            path: "/v1/local/command",
            body: try JSONSerialization.data(withJSONObject: ["device_id": deviceId, "command": "status"])
        ))
        XCTAssertEqual(unauthCmd.status, 401)

        // 3. Pairing requires valid one-time 6-digit code and STILL waits for Mac local approval.
        let challenge = server.pairingCoordinator.createChallenge(ttlSeconds: 180)
        let wrongCodeRes = server.handleHTTPRequest(LocalControlHTTPRequest(
            method: "POST",
            path: "/v1/local/pair",
            body: try JSONSerialization.data(withJSONObject: [
                "client_id": "ios-1",
                "client_name": "iPhone 16 Pro",
                "pairing_code": "000000",
            ])
        ))
        XCTAssertEqual(wrongCodeRes.status, 403)

        let submitRes = server.handleHTTPRequest(LocalControlHTTPRequest(
            method: "POST",
            path: "/v1/local/pair",
            body: try JSONSerialization.data(withJSONObject: [
                "client_id": "ios-1",
                "client_name": "iPhone 16 Pro",
                "pairing_code": challenge.displayCode,
                "client_fingerprint": "ios-fp-1234",
            ])
        ))
        XCTAssertEqual(submitRes.status, 202)
        let submitJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: submitRes.body) as? [String: Any])
        let requestId = try XCTUnwrap(submitJSON["pairing_request_id"] as? String)
        XCTAssertEqual(server.pairingCoordinator.pendingRequests().count, 1)

        // Still pending before Mac confirms.
        let pendingPoll = server.handleHTTPRequest(LocalControlHTTPRequest(
            method: "GET",
            path: "/v1/local/pair/status",
            query: ["request_id": requestId],
            headers: ["X-Pairing-Code": challenge.displayCode]
        ))
        XCTAssertEqual(pendingPoll.status, 202)

        // Mac explicitly approves -> creates real grant in ClientGrantStore.
        let approvedGrant = try server.pairingCoordinator.approve(requestId: requestId) { pending in
            try grantStore.create(
                deviceId: deviceId,
                name: pending.clientName,
                commands: ["status", "ping"],
                ttlMs: ClientGrantStore.defaultTtlMs
            )
        }.get()

        let approvedPoll = server.handleHTTPRequest(LocalControlHTTPRequest(
            method: "GET",
            path: "/v1/local/pair/status",
            query: ["request_id": requestId],
            headers: ["X-Pairing-Code": challenge.displayCode]
        ))
        XCTAssertEqual(approvedPoll.status, 200)
        let approvedJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: approvedPoll.body) as? [String: Any])
        let token = try XCTUnwrap(approvedJSON["token"] as? String)
        XCTAssertTrue(token.hasPrefix("cicada_tk_"))

        // Second poll cannot re-claim the one-time token.
        let replayPoll = server.handleHTTPRequest(LocalControlHTTPRequest(
            method: "GET",
            path: "/v1/local/pair/status",
            query: ["request_id": requestId],
            headers: ["X-Pairing-Code": challenge.displayCode]
        ))
        XCTAssertEqual(replayPoll.status, 404)

        // 4. Authorized LAN command succeeds, disallowed command fails, revoked token fails.
        let okCmd = server.handleHTTPRequest(LocalControlHTTPRequest(
            method: "POST",
            path: "/v1/local/command",
            headers: ["Authorization": "Bearer \(token)"],
            body: try JSONSerialization.data(withJSONObject: ["device_id": deviceId, "command": "status"])
        ))
        XCTAssertEqual(okCmd.status, 200)

        let deniedCmd = server.handleHTTPRequest(LocalControlHTTPRequest(
            method: "POST",
            path: "/v1/local/command",
            headers: ["Authorization": "Bearer \(token)"],
            body: try JSONSerialization.data(withJSONObject: ["device_id": deviceId, "command": "lock"])
        ))
        XCTAssertEqual(deniedCmd.status, 403)

        _ = try grantStore.revoke(grantId: approvedGrant.grantId)
        let revokedCmd = server.handleHTTPRequest(LocalControlHTTPRequest(
            method: "POST",
            path: "/v1/local/command",
            headers: ["Authorization": "Bearer \(token)"],
            body: try JSONSerialization.data(withJSONObject: ["device_id": deviceId, "command": "status"])
        ))
        XCTAssertEqual(revokedCmd.status, 403)
    }

    func testLocalControlServerDetectsFragmentedTCPHTTPBody() {
        let body = #"{"device_id":"MAC_0123456789ABCDEF0123456789ABCDEF","command":"status"}"#
        let headers = "POST /v1/local/command HTTP/1.1\r\nHost: 192.168.1.10\r\nContent-Length: \(body.utf8.count)\r\n\r\n"

        // Headers alone (body not yet arrived) must NOT be treated as complete.
        XCTAssertFalse(LocalControlServer.isCompleteHTTPRequest(Data(headers.utf8)))

        // Partial body must NOT be treated as complete.
        let partial = headers + String(body.prefix(12))
        XCTAssertFalse(LocalControlServer.isCompleteHTTPRequest(Data(partial.utf8)))

        // Full body IS complete and parses cleanly.
        let full = Data((headers + body).utf8)
        XCTAssertTrue(LocalControlServer.isCompleteHTTPRequest(full))
        let parsed = LocalControlServer.parseHTTPRequest(full)
        XCTAssertEqual(parsed?.method, "POST")
        XCTAssertEqual(parsed?.path, "/v1/local/command")
        XCTAssertEqual(parsed?.body, Data(body.utf8))
    }

    func testHardenedLANCryptoHealthSignatureEncryptedPairingAndHMACReplayDefense() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-hardened-\(UUID().uuidString)")
        let grantStore = ClientGrantStore(path: tempDir.appendingPathComponent("grants.json").path)
        let identityStore = RelayIdentityStore(path: tempDir.appendingPathComponent("identity.json").path)
        let deviceId = "MAC_0123456789ABCDEF0123456789ABCDEF"
        let identity = try identityStore.loadOrCreate(identityId: deviceId)
        let metadata = BonjourAdvertisementMetadata(
            deviceId: deviceId,
            displayName: "Hardened Mac",
            publicKeyFingerprint: identity.publicKeyFingerprint
        )
        let server = LocalControlServer(
            metadata: metadata,
            identity: identity,
            grantStore: grantStore,
            commandExecutor: { command, _ in
                CommandExecutionResult(success: true, message: "ok:\(command)")
            }
        )

        // 1. Signed /v1/local/health?nonce=... verifies with Ed25519 public key.
        let nonce = "aabbccdd11223344"
        let health = server.handleHTTPRequest(LocalControlHTTPRequest(method: "GET", path: "/v1/local/health", query: ["nonce": nonce]))
        XCTAssertEqual(health.status, 200)
        let healthJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: health.body) as? [String: Any])
        let pubB64 = try XCTUnwrap(healthJSON["public_key"] as? String)
        let sigB64 = try XCTUnwrap(healthJSON["signature"] as? String)
        let tsMs = try XCTUnwrap((healthJSON["timestamp_ms"] as? NSNumber)?.int64Value)
        let pubKey = try Curve25519.Signing.PublicKey(rawRepresentation: XCTUnwrap(Data(base64Encoded: pubB64)))
        let challenge = "cicada-local-health-v1|\(deviceId)|\(nonce)|\(tsMs)"
        XCTAssertTrue(pubKey.isValidSignature(try XCTUnwrap(Data(base64Encoded: sigB64)), for: Data(challenge.utf8)))

        // 2. Encrypted pairing token delivery via ephemeral X25519 + AES-GCM (no plaintext token on wire).
        let code = server.pairingCoordinator.createChallenge(ttlSeconds: 180).displayCode
        let clientEph = Curve25519.KeyAgreement.PrivateKey()
        let pairSubmit = server.handleHTTPRequest(LocalControlHTTPRequest(
            method: "POST",
            path: "/v1/local/pair",
            body: try JSONSerialization.data(withJSONObject: [
                "client_id": "ios-hardened",
                "client_name": "iPhone 16 Pro",
                "pairing_code": code,
                "client_ephemeral_public_key": clientEph.publicKey.rawRepresentation.base64EncodedString(),
            ])
        ))
        XCTAssertEqual(pairSubmit.status, 202)
        let reqId = try XCTUnwrap((JSONSerialization.jsonObject(with: pairSubmit.body) as? [String: Any])?["pairing_request_id"] as? String)
        let grant = try server.pairingCoordinator.approve(requestId: reqId) { pending in
            try grantStore.create(
                deviceId: deviceId,
                name: pending.clientName,
                commands: ControlScope.commands(for: ControlScope.mcpDefaultScopes),
                ttlMs: ClientGrantStore.defaultTtlMs
            )
        }.get()

        let pairPoll = server.handleHTTPRequest(LocalControlHTTPRequest(
            method: "GET",
            path: "/v1/local/pair/status",
            query: ["request_id": reqId],
            headers: ["X-Pairing-Code": code]
        ))
        XCTAssertEqual(pairPoll.status, 200)
        let pollJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: pairPoll.body) as? [String: Any])
        XCTAssertNil(pollJSON["token"], "Encrypted pairing must NOT transmit plaintext token")
        let encToken = try XCTUnwrap(pollJSON["encrypted_token"] as? String)
        let serverEphB64 = try XCTUnwrap(pollJSON["server_ephemeral_public_key"] as? String)
        let serverPub = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: XCTUnwrap(Data(base64Encoded: serverEphB64)))
        let shared = try clientEph.sharedSecretFromKeyAgreement(with: serverPub)
        let symKey = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data(code.filter(\.isNumber).utf8),
            sharedInfo: Data("cicada-pair-token-v1".utf8),
            outputByteCount: 32
        )
        let box = try AES.GCM.SealedBox(combined: XCTUnwrap(Data(base64Encoded: encToken)))
        let decryptedToken = String(decoding: try AES.GCM.open(box, using: symKey), as: UTF8.self)
        XCTAssertTrue(decryptedToken.hasPrefix("cicada_tk_"))

        // 3. HMAC-SHA256 signed LAN command (no Authorization header), plus replay rejection.
        let cmdBody = try JSONSerialization.data(withJSONObject: ["device_id": deviceId, "command": "status"])
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let cmdNonce = "nonce_unique_001"
        let bodyHex = SHA256.hash(data: cmdBody).map { String(format: "%02x", $0) }.joined()
        let msg = "POST\n/v1/local/command\n\(nowMs)\n\(cmdNonce)\n\(bodyHex)"
        let sig = ClientGrantStore.lanHMACSignature(tokenHash: ClientGrantStore.hashToken(decryptedToken), message: msg).base64EncodedString()

        let okResp = server.handleHTTPRequest(LocalControlHTTPRequest(
            method: "POST",
            path: "/v1/local/command",
            headers: [
                "X-Cicada-Grant-Id": grant.grantId,
                "X-Cicada-Timestamp": String(nowMs),
                "X-Cicada-Nonce": cmdNonce,
                "X-Cicada-Signature": sig,
            ],
            body: cmdBody
        ))
        XCTAssertEqual(okResp.status, 200)

        let replayResp = server.handleHTTPRequest(LocalControlHTTPRequest(
            method: "POST",
            path: "/v1/local/command",
            headers: [
                "X-Cicada-Grant-Id": grant.grantId,
                "X-Cicada-Timestamp": String(nowMs),
                "X-Cicada-Nonce": cmdNonce,
                "X-Cicada-Signature": sig,
            ],
            body: cmdBody
        ))
        XCTAssertEqual(replayResp.status, 401)
    }

    func testWorkSessionTimerExpiresAutomaticallyAndCustomTestProfileSpec() {
        final class ExpiryBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Bool?
            func set(_ v: Bool) { lock.withLock { value = v } }
            func get() -> Bool? { lock.withLock { value } }
        }
        let manager = WorkSessionManager()
        let exp = expectation(description: "work session expires")
        let box = ExpiryBox()
        _ = manager.start(leaseMinutes: 30, autoLockOnExpiry: true, durationOverrideSeconds: 0.08) { autoLock in
            box.set(autoLock)
            exp.fulfill()
        }
        XCTAssertNotNil(manager.currentSnapshot())
        wait(for: [exp], timeout: 1.5)
        XCTAssertEqual(box.get(), true)
        XCTAssertNil(manager.currentSnapshot())

        let customProfile = LocalTestProfileConfig(
            id: "swiftpm",
            kind: .swiftpm,
            enabled: true,
            workspacePath: "/Users/dev/MyOtherRepo",
            packageSubpath: "."
        )
        let spec = HeadlessTestRunner.commandSpec(
            profile: .swiftpm,
            filter: "SmokeTests",
            workspacePath: "/Users/dev/MyOtherRepo",
            profileConfig: customProfile
        )
        XCTAssertEqual(spec.executablePath, "/usr/bin/swift")
        XCTAssertEqual(spec.arguments, ["test", "--package-path", "/Users/dev/MyOtherRepo", "--filter", "SmokeTests"])
    }
}
