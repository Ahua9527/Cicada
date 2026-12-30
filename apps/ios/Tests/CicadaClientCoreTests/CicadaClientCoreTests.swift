import CryptoKit
import Foundation
import XCTest
@testable import CicadaClientCore

private final class StubHTTPPerformer: HTTPPerforming, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private(set) var requests: [URLRequest] = []

    init(handler: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)) {
        self.handler = handler
    }

    func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let current = lock.withLock { () -> (@Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)) in
            requests.append(request)
            return handler
        }
        return try await current(request)
    }
}

final class CicadaClientCoreTests: XCTestCase {
    private let deviceA = "MAC_0123456789ABCDEF0123456789ABCDEF"
    private let deviceB = "MAC_FEDCBA9876543210FEDCBA9876543210"
    private let fpA = "abcdef0123456789abcdef0123456789"

    func testBonjourDiscoveryNeverAutoAuthorizesAndRequiresExplicitPairing() async throws {
        let directory = DeviceDirectory()
        let store = AuthorizationStore(keychain: InMemoryKeychainStore())
        let pairing = PairingManager(directory: directory, authorizationStore: store)

        let lanURL = try XCTUnwrap(URL(string: "https://192.168.1.20:8443"))
        pairing.recordDiscoveredDevice(
            BonjourDiscoveredDevice(
                deviceId: deviceA,
                displayName: "MacBook Pro · Studio",
                publicKeyFingerprint: fpA,
                lanEndpoint: lanURL
            )
        )

        XCTAssertEqual(pairing.discoveredDevices.count, 1)
        XCTAssertFalse(pairing.isAuthorized(deviceId: deviceA))
        XCTAssertNil(directory.device(for: deviceA))

        let uri = "cicada://pair?device=\(deviceA)&name=MacBook%20Pro&fp=\(fpA.prefix(16))&code=482-910&relay=https://relay.example.com&model=macbook_pro"
        let pass = try XCTUnwrap(PairingPassPayload.parse(uri: uri))
        XCTAssertEqual(pass.deviceId, deviceA)
        XCTAssertEqual(pass.pairingCode, "482-910")

        // 指纹不匹配必须拒绝
        let mismatch = await pairing.completePairing(pass: pass) { _ in
            .success(
                DeviceAuthorizationGrant(
                    grantId: "g-bad",
                    deviceId: self.deviceA,
                    publicKeyFingerprint: "0000000000000000",
                    bearerToken: "cicada_tk_bad",
                    scopes: ClientScope.allCases,
                    expiresAt: Date().addingTimeInterval(3600)
                )
            )
        }
        XCTAssertEqual(mismatch, .failure(.fingerprintMismatch))
        XCTAssertFalse(pairing.isAuthorized(deviceId: deviceA))

        // 正确确认后写入授权与设备目录，并自动继承已发现的 LAN 端点
        let ok = await pairing.completePairing(pass: pass) { _ in
            .success(
                DeviceAuthorizationGrant(
                    grantId: "g-ok",
                    deviceId: self.deviceA,
                    publicKeyFingerprint: self.fpA,
                    bearerToken: "cicada_tk_valid_token_a",
                    scopes: ClientScope.allCases,
                    expiresAt: Date().addingTimeInterval(3600)
                )
            )
        }
        let record = try ok.get()
        XCTAssertEqual(record.lanEndpoint, lanURL)
        XCTAssertTrue(pairing.isAuthorized(deviceId: deviceA))
        XCTAssertEqual(directory.allDevices.count, 1)

        try pairing.revokeDevice(deviceId: deviceA)
        XCTAssertFalse(pairing.isAuthorized(deviceId: deviceA))
        XCTAssertTrue(directory.allDevices.isEmpty)
    }

    func testRouteSelectorPrefersLanOverVpnOverRelayAndEnforcesFingerprintAndStickyLock() async throws {
        let lanURL = try XCTUnwrap(URL(string: "https://192.168.1.20:8443"))
        let vpnURL = try XCTUnwrap(URL(string: "https://100.64.0.8:8443"))
        let relayURL = try XCTUnwrap(URL(string: "https://relay.example.com"))

        let device = MacDeviceRecord(
            deviceId: deviceA,
            displayName: "Mac Studio",
            formFactor: .macStudio,
            publicKeyFingerprint: fpA,
            lanEndpoint: lanURL,
            vpnEndpoint: vpnURL,
            relayEndpoint: relayURL
        )

        // 1. 正常情况下 LAN > VPN > Relay
        let selector = RouteSelector { candidate in
            switch candidate.channel {
            case .lan:
                return RouteProbeResult(candidate: candidate, reachable: true, latencyMs: 3, observedFingerprint: self.fpA)
            case .vpn:
                return RouteProbeResult(candidate: candidate, reachable: true, latencyMs: 12, observedFingerprint: self.fpA)
            case .relay:
                return RouteProbeResult(candidate: candidate, reachable: true, latencyMs: 35, observedFingerprint: self.fpA)
            }
        }
        let firstRoute = await selector.selectRoute(for: device)
        XCTAssertEqual(firstRoute?.channel, .lan)

        // 2. 高风险操作期间锁定路由，避免中途切通道
        selector.beginHighRiskAction(deviceId: deviceA)
        let lockedRoute = await selector.selectRoute(for: device)
        XCTAssertEqual(lockedRoute?.channel, .lan)
        XCTAssertEqual(lockedRoute?.lockedForHighRisk, true)
        selector.endHighRiskAction(deviceId: deviceA)

        // 3. 局域网指纹伪造必须被丢弃并回退到已验证的 VPN
        let spoofProtected = RouteSelector { candidate in
            switch candidate.channel {
            case .lan:
                return RouteProbeResult(candidate: candidate, reachable: true, latencyMs: 1, observedFingerprint: "ffffffffffffffff")
            case .vpn:
                return RouteProbeResult(candidate: candidate, reachable: true, latencyMs: 14, observedFingerprint: self.fpA)
            case .relay:
                return RouteProbeResult(candidate: candidate, reachable: true, latencyMs: 40, observedFingerprint: self.fpA)
            }
        }
        let fallbackRoute = await spoofProtected.selectRoute(for: device)
        XCTAssertEqual(fallbackRoute?.channel, .vpn)
    }

    func testControlClientDispatchesAndFailsFastWhenOffline() async throws {
        let relayURL = try XCTUnwrap(URL(string: "https://relay.example.com"))
        let directory = DeviceDirectory(initialDevices: [
            MacDeviceRecord(
                deviceId: deviceA,
                displayName: "MacBook Pro",
                formFactor: .macBookPro,
                publicKeyFingerprint: fpA,
                relayEndpoint: relayURL,
                isOnline: true
            ),
            MacDeviceRecord(
                deviceId: deviceB,
                displayName: "Mac mini",
                formFactor: .macMini,
                publicKeyFingerprint: "9999888877776666",
                relayEndpoint: relayURL,
                isOnline: true
            ),
        ])

        let store = AuthorizationStore(keychain: InMemoryKeychainStore())
        try store.save(
            DeviceAuthorizationGrant(
                grantId: "g-a",
                deviceId: deviceA,
                publicKeyFingerprint: fpA,
                bearerToken: "cicada_tk_token_a",
                scopes: ClientScope.allCases,
                expiresAt: Date().addingTimeInterval(3600)
            )
        )

        let selector = RouteSelector { candidate in
            RouteProbeResult(candidate: candidate, reachable: true, latencyMs: 18, observedFingerprint: self.fpA)
        }

        let http = StubHTTPPerformer { request in
            let url = request.url ?? relayURL
            let body = try XCTUnwrap(request.httpBody)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            if (json["command"] as? String) == "privacy_shield_enable" {
                let responseData = #"{"ok":true,"command":"privacy_shield_enable","message":"ok","latency_ms":15}"#.data(using: .utf8)!
                let httpResp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (responseData, httpResp)
            }
            let offlineData = #"{"ok":false,"code":"agent_unavailable","error":"Agent is not online."}"#.data(using: .utf8)!
            let httpResp = HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: nil)!
            return (offlineData, httpResp)
        }

        let client = CicadaControlClient(
            directory: directory,
            authorizationStore: store,
            routeSelector: selector,
            http: http
        )

        // 未授权设备（deviceB）必须失败
        let unauth = await client.execute(ControlCommandRequest(deviceId: deviceB, command: "status"))
        XCTAssertEqual(unauth, .failure(.unauthorizedDevice))

        // 已授权设备成功下发
        let success = await client.execute(
            ControlCommandRequest(deviceId: deviceA, command: "privacy_shield_enable", params: ["theme": "sheer_silk"])
        )
        let output = try success.get()
        XCTAssertTrue(output.response.ok)
        XCTAssertEqual(output.route.channel, .relay)
        XCTAssertEqual(directory.device(for: deviceA)?.latencyMs, 15)

        // 离线设备直接返回 agentUnavailable，不做离线排队
        let offline = await client.execute(ControlCommandRequest(deviceId: deviceA, command: "work_session_start"))
        XCTAssertEqual(offline, .failure(.agentUnavailable))
        XCTAssertEqual(directory.device(for: deviceA)?.isOnline, false)

        // Relay 传输层走统一 `/v1/control/command` 路由
        XCTAssertTrue(http.requests.allSatisfy { $0.url?.path.hasSuffix("/v1/control/command") == true })
    }

    func testBonjourTXTParsingAndHTTPHealthRouteProberPinning() async throws {
        let lanURL = try XCTUnwrap(URL(string: "http://192.168.1.25:8787"))
        let relayURL = try XCTUnwrap(URL(string: "https://relay.example.com"))

        // 1. TXT 记录必须声明 auth=required 与合法 device_id
        let validDiscovered = BonjourDeviceBrowser.parseTXTRecord(
            ["device_id": deviceA, "name": "Studio Mac", "fp": fpA, "v": "2", "auth": "required"],
            endpoint: lanURL
        )
        XCTAssertEqual(validDiscovered?.deviceId, deviceA)
        XCTAssertNil(
            BonjourDeviceBrowser.parseTXTRecord(
                ["device_id": deviceA, "name": "Studio Mac", "fp": fpA, "v": "2"],
                endpoint: lanURL
            )
        )

        // 2. HTTPHealthRouteProber 通过 `/v1/local/health` 强制验证 Ed25519 签名与公钥指纹
        let signingKey = Curve25519.Signing.PrivateKey()
        let pubB64 = signingKey.publicKey.rawRepresentation.base64EncodedString()
        let signedFp = SHA256.hash(data: signingKey.publicKey.rawRepresentation)
            .map { String(format: "%02x", $0) }
            .joined()
        let http = StubHTTPPerformer { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasSuffix("/v1/local/health") {
                let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
                let nonce = comps?.queryItems?.first(where: { $0.name == "nonce" })?.value ?? ""
                let tsMs = Int64(Date().timeIntervalSince1970 * 1000)
                let challenge = "cicada-local-health-v1|\(self.deviceA)|\(nonce)|\(tsMs)"
                let sig = try signingKey.signature(for: Data(challenge.utf8)).base64EncodedString()
                let data = """
                {"ok":true,"device_id":"\(self.deviceA)","public_key_fingerprint":"\(signedFp)","auth_required":true,"public_key":"\(pubB64)","nonce":"\(nonce)","timestamp_ms":\(tsMs),"signature":"\(sig)"}
                """.data(using: .utf8)!
                return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            let data = #"{"ok":true}"#.data(using: .utf8)!
            return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        let selector = RouteSelector(
            prober: HTTPHealthRouteProber.makeProber(
                http: http,
                relayExpectedFingerprint: { _ in signedFp }
            )
        )
        let device = MacDeviceRecord(
            deviceId: deviceA,
            displayName: "Studio Mac",
            formFactor: .macStudio,
            publicKeyFingerprint: signedFp,
            lanEndpoint: lanURL,
            relayEndpoint: relayURL
        )
        let selected = await selector.selectRoute(for: device)
        XCTAssertEqual(selected?.channel, .lan)

        // 3. 未签名 `/v1/local/health` 响应默认必须被拒绝，防局域网仿冒
        let unsignedHttp = StubHTTPPerformer { request in
            let url = try XCTUnwrap(request.url)
            let data = """
            {"ok":true,"device_id":"\(self.deviceA)","public_key_fingerprint":"\(signedFp)","auth_required":true}
            """.data(using: .utf8)!
            return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let lanOnlyDevice = MacDeviceRecord(
            deviceId: deviceA,
            displayName: "Studio Mac",
            formFactor: .macStudio,
            publicKeyFingerprint: signedFp,
            lanEndpoint: lanURL
        )
        let spoofSelector = RouteSelector(prober: HTTPHealthRouteProber.makeProber(http: unsignedHttp))
        let rejectedRoute = await spoofSelector.selectRoute(for: lanOnlyDevice)
        XCTAssertNil(rejectedRoute)
    }

    func testLocalHTTPPairingClientTwoStepConfirmationHandshake() async throws {
        final class PollCounter: @unchecked Sendable {
            private let lock = NSLock()
            var count = 0
            func next() -> Int {
                lock.withLock {
                    count += 1
                    return count
                }
            }
        }
        let counter = PollCounter()
        let lanURL = try XCTUnwrap(URL(string: "http://192.168.1.25:8787"))

        let http = StubHTTPPerformer { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasSuffix("/v1/local/pair") {
                let data = """
                {"ok":true,"status":"pending_confirmation","pairing_request_id":"pair_abc123","public_key_fingerprint":"\(self.fpA)"}
                """.data(using: .utf8)!
                return (data, HTTPURLResponse(url: url, statusCode: 202, httpVersion: nil, headerFields: nil)!)
            }
            if url.path.hasSuffix("/v1/local/pair/status") {
                if counter.next() == 1 {
                    let pending = #"{"ok":true,"status":"pending_confirmation"}"#.data(using: .utf8)!
                    return (pending, HTTPURLResponse(url: url, statusCode: 202, httpVersion: nil, headerFields: nil)!)
                }
                let approved = """
                {"ok":true,"status":"approved","grant_id":"grant-lan-1","token":"cicada_tk_lan_approved","public_key_fingerprint":"\(self.fpA)","expires_at":\(Int64(Date().timeIntervalSince1970 * 1000) + 3_600_000)}
                """.data(using: .utf8)!
                return (approved, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            return (Data(), HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
        }

        let directory = DeviceDirectory()
        let store = AuthorizationStore(keychain: InMemoryKeychainStore())
        let pairing = PairingManager(directory: directory, authorizationStore: store)
        let pairingClient = LocalHTTPPairingClient(
            http: http,
            clientId: "ios-test",
            clientName: "iPhone 16 Pro",
            maxPollAttempts: 3,
            pollIntervalNanoseconds: 0
        )

        let pass = PairingPassPayload(
            deviceId: deviceA,
            displayName: "Studio Mac",
            formFactor: .macStudio,
            publicKeyFingerprint: fpA,
            pairingCode: "482 · 910",
            lanEndpoint: lanURL
        )

        let result = await pairing.completePairing(pass: pass) { payload in
            await pairingClient.confirm(pass: payload)
        }
        let record = try result.get()
        XCTAssertEqual(record.deviceId, deviceA)
        XCTAssertTrue(pairing.isAuthorized(deviceId: deviceA))
        XCTAssertEqual(store.activeGrant(for: deviceA)?.bearerToken, "cicada_tk_lan_approved")
    }

    func testDeviceDirectoryPersistenceAndMultiMacRelayFallback() async throws {
        let storageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cicada-ios-dir-\(UUID().uuidString)")
            .appendingPathComponent("devices.json")
        let relayURL = try XCTUnwrap(URL(string: "https://relay.example.com"))

        // 1. Persist two paired Macs and reload from a fresh DeviceDirectory instance.
        let dir1 = DeviceDirectory(storageURL: storageURL)
        dir1.upsert(
            MacDeviceRecord(
                deviceId: deviceA,
                displayName: "Studio Mac",
                formFactor: .macStudio,
                publicKeyFingerprint: fpA,
                relayEndpoint: relayURL
            )
        )
        dir1.upsert(
            MacDeviceRecord(
                deviceId: deviceB,
                displayName: "Build Mac mini",
                formFactor: .macMini,
                publicKeyFingerprint: "9999888877776666",
                relayEndpoint: relayURL
            )
        )
        XCTAssertTrue(dir1.select(deviceId: deviceB))

        let dir2 = DeviceDirectory(storageURL: storageURL)
        XCTAssertEqual(dir2.allDevices.count, 2)
        XCTAssertEqual(dir2.activeDevice?.deviceId, deviceB)

        // 2. Default HTTPHealthRouteProber works for multi-Mac Relay fallback without custom closure.
        let http = StubHTTPPerformer { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasSuffix("/health") {
                return (Data(#"{"ok":true}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            let startResp = #"{"ok":true,"command":"work_session_start","message":"started","data":{"session_id":"ws_99887766","lease_minutes":"120"}}"#
            return (Data(startResp.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        let store = AuthorizationStore(keychain: InMemoryKeychainStore())
        try store.save(
            DeviceAuthorizationGrant(
                grantId: "g-b",
                deviceId: deviceB,
                publicKeyFingerprint: "9999888877776666",
                bearerToken: "cicada_tk_token_b",
                scopes: ClientScope.allCases,
                expiresAt: Date().addingTimeInterval(3600)
            )
        )
        let selector = RouteSelector(prober: HTTPHealthRouteProber.makeProber(http: http, requireSignedHealth: false))
        let client = CicadaControlClient(
            directory: dir2,
            authorizationStore: store,
            routeSelector: selector,
            http: http
        )

        let res = await client.execute(ControlCommandRequest(deviceId: deviceB, command: "work_session_start", params: ["lease_minutes": "120"]))
        let output = try res.get()
        XCTAssertEqual(output.route.channel, .relay)
        XCTAssertEqual(output.response.data?["session_id"], "ws_99887766")
    }

    func testEd25519SignedLANHealthHMACTransportAndRichStatusHydration() async throws {
        let lanURL = try XCTUnwrap(URL(string: "http://192.168.1.30:8787"))
        let signingKey = Curve25519.Signing.PrivateKey()
        let pubRaw = signingKey.publicKey.rawRepresentation
        let pubB64 = pubRaw.base64EncodedString()
        let fp = SHA256.hash(data: pubRaw).map { String(format: "%02x", $0) }.joined()

        let http = StubHTTPPerformer { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasSuffix("/v1/local/health") {
                let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
                let nonce = comps?.queryItems?.first(where: { $0.name == "nonce" })?.value ?? ""
                let tsMs = Int64(Date().timeIntervalSince1970 * 1000)
                let challenge = "cicada-local-health-v1|\(self.deviceA)|\(nonce)|\(tsMs)"
                let sig = try signingKey.signature(for: Data(challenge.utf8)).base64EncodedString()
                let obj: [String: Any] = [
                    "ok": true,
                    "device_id": self.deviceA,
                    "public_key_fingerprint": fp,
                    "public_key": pubB64,
                    "nonce": nonce,
                    "timestamp_ms": tsMs,
                    "signature": sig,
                    "auth_required": true,
                ]
                return (try JSONSerialization.data(withJSONObject: obj), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }

            // LAN command MUST NOT send plaintext Authorization: Bearer, MUST send X-Cicada-Signature.
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Cicada-Grant-Id"), "grant-lan-sec")
            XCTAssertNotNil(request.value(forHTTPHeaderField: "X-Cicada-Signature"))

            let statusResp = """
            {"ok":true,"command":"status","message":"ok","latency_ms":2,"data":{"away_mode":"privacy_shield","shield_theme":"fluted_glass","lid_guard_active":"true","sentry_state":"running","lease_remaining_sec":"5400"}}
            """
            return (Data(statusResp.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        let directory = DeviceDirectory(initialDevices: [
            MacDeviceRecord(
                deviceId: deviceA,
                displayName: "Secure Mac",
                formFactor: .macBookPro,
                publicKeyFingerprint: fp,
                lanEndpoint: lanURL
            ),
        ])
        let store = AuthorizationStore(keychain: InMemoryKeychainStore())
        try store.save(
            DeviceAuthorizationGrant(
                grantId: "grant-lan-sec",
                deviceId: deviceA,
                publicKeyFingerprint: fp,
                bearerToken: "cicada_tk_secret_never_on_lan",
                scopes: ClientScope.allCases,
                expiresAt: Date().addingTimeInterval(3600)
            )
        )
        let selector = RouteSelector(prober: HTTPHealthRouteProber.makeProber(http: http, requireSignedHealth: false))
        let client = CicadaControlClient(directory: directory, authorizationStore: store, routeSelector: selector, http: http)

        let out = try await client.execute(ControlCommandRequest(deviceId: deviceA, command: "status")).get()
        XCTAssertEqual(out.route.channel, .lan)
        let hydrated = try XCTUnwrap(directory.device(for: deviceA))
        XCTAssertEqual(hydrated.protectionMode, .privacyShield)
        XCTAssertEqual(hydrated.shieldTheme, .flutedGlass)
        XCTAssertTrue(hydrated.lidCloseGuardEnabled)
        XCTAssertTrue(hydrated.sentryArmed)
        XCTAssertEqual(hydrated.leaseMinutes, 90)
    }

    func testUnauthorizedResponseMarksDeviceOfflineAndAuthorizationExpired() async throws {
        let lanURL = try XCTUnwrap(URL(string: "http://192.168.1.33:18787"))
        let http = StubHTTPPerformer { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasSuffix("/v1/local/health") {
                let body = """
                {"ok":true,"auth_required":true,"device_id":"\(self.deviceA)","public_key_fingerprint":"\(self.fpA)"}
                """
                return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            return (Data(#"{"ok":false,"code":"grant_revoked"}"#.utf8), HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!)
        }

        let directory = DeviceDirectory(initialDevices: [
            MacDeviceRecord(
                deviceId: deviceA,
                displayName: "Huxley",
                formFactor: .macBookPro,
                publicKeyFingerprint: fpA,
                lanEndpoint: lanURL,
                isOnline: true,
                activeRoute: .lan,
                latencyMs: 3
            ),
        ])
        let store = AuthorizationStore(keychain: InMemoryKeychainStore())
        try store.save(
            DeviceAuthorizationGrant(
                grantId: "grant-revoked-old",
                deviceId: deviceA,
                publicKeyFingerprint: fpA,
                bearerToken: "cicada_tk_revoked",
                scopes: ClientScope.allCases,
                expiresAt: Date().addingTimeInterval(3600)
            )
        )
        let selector = RouteSelector(prober: HTTPHealthRouteProber.makeProber(http: http, requireSignedHealth: false))
        let client = CicadaControlClient(directory: directory, authorizationStore: store, routeSelector: selector, http: http)

        let res = await client.execute(ControlCommandRequest(deviceId: deviceA, command: "status"))
        guard case .failure(.unauthorizedDevice) = res else {
            return XCTFail("Expected unauthorizedDevice, got \(res)")
        }
        let updated = try XCTUnwrap(directory.device(for: deviceA))
        XCTAssertFalse(updated.isOnline)
        XCTAssertTrue(updated.authorizationExpired)
        XCTAssertNil(updated.latencyMs)
    }

    func testRouteSelectorShortCircuitsLANAndCachesWithinTTL() async throws {
        final class ProbeRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var channels: [RouteChannel] = []
            func record(_ channel: RouteChannel) {
                lock.withLock { channels.append(channel) }
            }
            var snapshot: [RouteChannel] { lock.withLock { channels } }
        }

        let lanURL = try XCTUnwrap(URL(string: "http://192.168.1.40:8787"))
        let vpnURL = try XCTUnwrap(URL(string: "http://100.64.0.9:8787"))
        let relayURL = try XCTUnwrap(URL(string: "https://relay.example.com"))
        let device = MacDeviceRecord(
            deviceId: deviceA,
            displayName: "Studio",
            formFactor: .macStudio,
            publicKeyFingerprint: fpA,
            lanEndpoint: lanURL,
            vpnEndpoint: vpnURL,
            relayEndpoint: relayURL
        )

        let recorder = ProbeRecorder()
        let selector = RouteSelector(cacheTTL: 30) { candidate in
            recorder.record(candidate.channel)
            return RouteProbeResult(candidate: candidate, reachable: true, latencyMs: 4, observedFingerprint: self.fpA)
        }

        let r1 = await selector.selectRoute(for: device)
        XCTAssertEqual(r1?.channel, .lan)
        XCTAssertEqual(recorder.snapshot, [.lan], "LAN hit should short-circuit without probing VPN or Relay")

        let r2 = await selector.selectRoute(for: device)
        XCTAssertEqual(r2?.channel, .lan)
        XCTAssertEqual(recorder.snapshot, [.lan], "Second selectRoute within TTL should reuse cached route")

        selector.invalidateStickyRoute(deviceId: deviceA)
        let r3 = await selector.selectRoute(for: device)
        XCTAssertEqual(r3?.channel, .lan)
        XCTAssertEqual(recorder.snapshot, [.lan, .lan], "Invalidate should force fresh probe")
    }

    func testCommandNotAllowed403DoesNotMarkDeviceExpiredOrOffline() async throws {
        let relayURL = try XCTUnwrap(URL(string: "https://relay.example.com"))
        let http = StubHTTPPerformer { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasSuffix("/health") {
                return (Data(#"{"ok":true}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            let body = #"{"ok":false,"code":"command_not_allowed","error":"Command sentry_stop is not in grant"}"#
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!)
        }

        let directory = DeviceDirectory(initialDevices: [
            MacDeviceRecord(
                deviceId: deviceA,
                displayName: "Work Mac",
                formFactor: .macBookPro,
                publicKeyFingerprint: fpA,
                relayEndpoint: relayURL,
                isOnline: true,
                activeRoute: .relay,
                latencyMs: 25
            ),
        ])
        let store = AuthorizationStore(keychain: InMemoryKeychainStore())
        try store.save(
            DeviceAuthorizationGrant(
                grantId: "grant-limited",
                deviceId: deviceA,
                publicKeyFingerprint: fpA,
                bearerToken: "cicada_tk_limited_scope",
                scopes: [.readStatus],
                expiresAt: Date().addingTimeInterval(3600)
            )
        )
        let selector = RouteSelector(prober: HTTPHealthRouteProber.makeProber(http: http, requireSignedHealth: false))
        let client = CicadaControlClient(directory: directory, authorizationStore: store, routeSelector: selector, http: http)

        let res = await client.execute(ControlCommandRequest(deviceId: deviceA, command: "sentry_stop"))
        guard case let .failure(.commandNotAllowed(detail)) = res else {
            return XCTFail("Expected commandNotAllowed, got \(res)")
        }
        XCTAssertEqual(detail, "Command sentry_stop is not in grant")
        let updated = try XCTUnwrap(directory.device(for: deviceA))
        XCTAssertTrue(updated.isOnline, "Single denied command must keep device online")
        XCTAssertFalse(updated.authorizationExpired, "Single denied command must not mark device authorizationExpired")
    }

    func testHighRiskCommandFailsOverFromStaleStickyLANToRelay() async throws {
        final class NetworkToggle: @unchecked Sendable {
            private let lock = NSLock()
            var lanAlive = true
            func isLanAlive() -> Bool { lock.withLock { lanAlive } }
            func killLan() { lock.withLock { lanAlive = false } }
        }

        let lanURL = try XCTUnwrap(URL(string: "http://192.168.1.44:8787"))
        let relayURL = try XCTUnwrap(URL(string: "https://relay.example.com"))
        let toggle = NetworkToggle()

        let http = StubHTTPPerformer { request in
            let url = try XCTUnwrap(request.url)
            if url.host == "192.168.1.44" {
                if !toggle.isLanAlive() {
                    throw URLError(.cannotConnectToHost)
                }
                if url.path.hasSuffix("/v1/local/health") {
                    let body = """
                    {"ok":true,"auth_required":true,"device_id":"\(self.deviceA)","public_key_fingerprint":"\(self.fpA)"}
                    """
                    return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                return (Data(#"{"ok":true,"command":"status","message":"ok"}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            if url.path.hasSuffix("/health") {
                return (Data(#"{"ok":true}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            return (Data(#"{"ok":true,"command":"lock","message":"已锁屏","latency_ms":28}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        let directory = DeviceDirectory(initialDevices: [
            MacDeviceRecord(
                deviceId: deviceA,
                displayName: "Mobile Mac",
                formFactor: .macBookPro,
                publicKeyFingerprint: fpA,
                lanEndpoint: lanURL,
                relayEndpoint: relayURL
            ),
        ])
        let store = AuthorizationStore(keychain: InMemoryKeychainStore())
        try store.save(
            DeviceAuthorizationGrant(
                grantId: "grant-failover",
                deviceId: deviceA,
                publicKeyFingerprint: fpA,
                bearerToken: "cicada_tk_failover",
                scopes: ClientScope.allCases,
                expiresAt: Date().addingTimeInterval(3600)
            )
        )
        let selector = RouteSelector(cacheTTL: 60, prober: HTTPHealthRouteProber.makeProber(http: http, requireSignedHealth: false))
        let client = CicadaControlClient(directory: directory, authorizationStore: store, routeSelector: selector, http: http)

        // First status succeeds on LAN and primes the sticky/cached route.
        let initial = try await client.execute(ControlCommandRequest(deviceId: deviceA, command: "status")).get()
        XCTAssertEqual(initial.route.channel, .lan)

        // Simulate leaving Wi-Fi onto cellular; high-risk lock must invalidate stale LAN and fail over to Relay.
        toggle.killLan()
        let lockOut = try await client.execute(ControlCommandRequest(deviceId: deviceA, command: "lock"), isHighRisk: true).get()
        XCTAssertTrue(lockOut.response.ok)
        XCTAssertEqual(lockOut.route.channel, .relay)
        XCTAssertEqual(directory.device(for: deviceA)?.activeRoute, .relay)
    }

    func testTruthfulShortLeaseHydrationAndKeychainOrphanNotAuthorized() async throws {
        let lanURL = try XCTUnwrap(URL(string: "http://192.168.1.99:18787"))
        let http = StubHTTPPerformer { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasSuffix("/v1/local/health") {
                let body = """
                {"ok":true,"auth_required":true,"device_id":"\(self.deviceA)","public_key_fingerprint":"\(self.fpA)"}
                """
                return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            let body = """
            {"ok":true,"command":"status","message":"ok","latency_ms":2,"data":{"away_mode":"awake","lid_guard_active":"true","lease_remaining_sec":"300"}}
            """
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        // Orphan Keychain grant with empty DeviceDirectory must NOT report isAuthorized == true.
        let emptyDirectory = DeviceDirectory(initialDevices: [])
        let store = AuthorizationStore(keychain: InMemoryKeychainStore())
        try store.save(
            DeviceAuthorizationGrant(
                grantId: "grant-orphan",
                deviceId: deviceA,
                publicKeyFingerprint: fpA,
                bearerToken: "cicada_tk_orphan",
                scopes: ClientScope.allCases,
                expiresAt: Date().addingTimeInterval(3600)
            )
        )
        let pairing = PairingManager(directory: emptyDirectory, authorizationStore: store)
        XCTAssertFalse(pairing.isAuthorized(deviceId: deviceA))

        // Add device to directory and confirm 300s (5 min) lease hydrates truthfully without 15m/30m floor.
        emptyDirectory.upsert(
            MacDeviceRecord(
                deviceId: deviceA,
                displayName: "Short Lease Mac",
                formFactor: .macBookPro,
                publicKeyFingerprint: fpA,
                lanEndpoint: lanURL
            )
        )
        XCTAssertTrue(pairing.isAuthorized(deviceId: deviceA))

        let selector = RouteSelector(prober: HTTPHealthRouteProber.makeProber(http: http, requireSignedHealth: false))
        let client = CicadaControlClient(directory: emptyDirectory, authorizationStore: store, routeSelector: selector, http: http)
        _ = try await client.execute(ControlCommandRequest(deviceId: deviceA, command: "status")).get()
        XCTAssertEqual(emptyDirectory.device(for: deviceA)?.leaseMinutes, 5)
    }

    func testRelayEndpointNormalizerAndBonjourHostSanitization() {
        XCTAssertEqual(
            RelayEndpointNormalizer.normalize("wss://my-relay.workers.dev/relay/live")?.absoluteString,
            "https://my-relay.workers.dev"
        )
        XCTAssertEqual(
            RelayEndpointNormalizer.normalize("my-relay.workers.dev/health?foo=1")?.absoluteString,
            "https://my-relay.workers.dev"
        )
        XCTAssertNil(RelayEndpointNormalizer.normalize("http://my-relay.workers.dev"))
        XCTAssertNil(RelayEndpointNormalizer.normalize("https://example.com"))
        XCTAssertNil(RelayEndpointNormalizer.normalize("https://relay.example.com"))

        XCTAssertEqual(BonjourDeviceBrowser.sanitizeMDNSLabel("Huxley’s MacBook Pro (2)"), "Huxleys-MacBook-Pro-2")
        XCTAssertEqual(BonjourDeviceBrowser.sanitizeMDNSLabel("张三的电脑"), "cicada-mac")
        XCTAssertEqual(
            BonjourDeviceBrowser.makeEndpointURL(host: "2409:8a00::1", port: 18787)?.absoluteString,
            "http://[2409:8a00::1]:18787"
        )
    }

    func testPairingRejectsEmptyGrantFingerprintAndMapsRateLimit429() async throws {
        let lanURL = try XCTUnwrap(URL(string: "http://192.168.1.30:18787"))
        let directory = DeviceDirectory()
        let store = AuthorizationStore(keychain: InMemoryKeychainStore())
        let pairing = PairingManager(directory: directory, authorizationStore: store)
        let pass = PairingPassPayload(
            deviceId: deviceA,
            displayName: "Studio Mac",
            formFactor: .macStudio,
            publicKeyFingerprint: fpA,
            pairingCode: "482910",
            lanEndpoint: lanURL
        )

        let emptyFpResult = await pairing.completePairing(pass: pass) { _ in
            .success(
                DeviceAuthorizationGrant(
                    grantId: "g-empty",
                    deviceId: self.deviceA,
                    publicKeyFingerprint: "",
                    bearerToken: "cicada_tk_empty_fp",
                    scopes: ClientScope.allCases,
                    expiresAt: Date().addingTimeInterval(3600)
                )
            )
        }
        XCTAssertEqual(emptyFpResult, .failure(.fingerprintMismatch))

        let rateLimitHTTP = StubHTTPPerformer { request in
            let url = try XCTUnwrap(request.url)
            let body = #"{"ok":false,"code":"pairing_rate_limited","error":"too many attempts"}"#.data(using: .utf8)!
            return (body, HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: nil)!)
        }
        let client = LocalHTTPPairingClient(http: rateLimitHTTP, maxPollAttempts: 1, pollIntervalNanoseconds: 0)
        let rateResult = await client.confirm(pass: pass)
        XCTAssertEqual(rateResult, .failure(.rateLimited))
    }

    func testHighRiskActionRefCountAndClockSkewDoesNotMarkOffline() async throws {
        let lanURL = try XCTUnwrap(URL(string: "http://192.168.1.40:18787"))
        let device = MacDeviceRecord(
            deviceId: deviceA,
            displayName: "Studio Mac",
            formFactor: .macStudio,
            publicKeyFingerprint: fpA,
            lanEndpoint: lanURL,
            isOnline: true
        )
        let selector = RouteSelector { candidate in
            RouteProbeResult(candidate: candidate, reachable: true, latencyMs: 5, observedFingerprint: self.fpA)
        }
        _ = await selector.selectRoute(for: device)
        selector.beginHighRiskAction(deviceId: deviceA)
        selector.beginHighRiskAction(deviceId: deviceA)
        selector.endHighRiskAction(deviceId: deviceA)
        let stillLocked = await selector.selectRoute(for: device)
        XCTAssertEqual(stillLocked?.lockedForHighRisk, true)
        selector.endHighRiskAction(deviceId: deviceA)
        let unlocked = await selector.selectRoute(for: device)
        XCTAssertEqual(unlocked?.lockedForHighRisk, false)

        let directory = DeviceDirectory(initialDevices: [device])
        let store = AuthorizationStore(keychain: InMemoryKeychainStore())
        try store.save(
            DeviceAuthorizationGrant(
                grantId: "g-skew",
                deviceId: deviceA,
                publicKeyFingerprint: fpA,
                bearerToken: "cicada_tk_skew",
                scopes: ClientScope.allCases,
                expiresAt: Date().addingTimeInterval(3600)
            )
        )
        let skewHTTP = StubHTTPPerformer { request in
            let url = try XCTUnwrap(request.url)
            let body = #"{"ok":false,"code":"signature_expired","error":"clock skew"}"#.data(using: .utf8)!
            return (body, HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!)
        }
        let control = CicadaControlClient(directory: directory, authorizationStore: store, routeSelector: selector, http: skewHTTP)
        let res = await control.execute(ControlCommandRequest(deviceId: deviceA, command: "status"))
        XCTAssertEqual(res, .failure(.clockSkew))
        XCTAssertEqual(directory.device(for: deviceA)?.isOnline, true)
    }

    func testSleepDisplaysResponseHydratesSystemLockAndSentryState() async throws {
        let lanURL = try XCTUnwrap(URL(string: "http://192.168.1.41:18787"))
        let http = StubHTTPPerformer { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasSuffix("/v1/local/health") {
                let body = """
                {"ok":true,"auth_required":true,"device_id":"\(self.deviceA)","public_key_fingerprint":"\(self.fpA)"}
                """
                return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            let body = """
            {"ok":true,"command":"sleep_displays","message":"已锁屏、开启离席守护并熄灭屏幕","data":{"away_mode":"system_lock","shield_active":"false","sentry_state":"running"}}
            """
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        let directory = DeviceDirectory(initialDevices: [
            MacDeviceRecord(
                deviceId: deviceA,
                displayName: "Studio Mac",
                formFactor: .macStudio,
                publicKeyFingerprint: fpA,
                lanEndpoint: lanURL,
                isOnline: true,
                protectionMode: .privacyShield,
                sentryArmed: false
            ),
        ])
        let store = AuthorizationStore(keychain: InMemoryKeychainStore())
        try store.save(
            DeviceAuthorizationGrant(
                grantId: "g-sleep-displays",
                deviceId: deviceA,
                publicKeyFingerprint: fpA,
                bearerToken: "cicada_tk_sleep_displays",
                scopes: ClientScope.allCases,
                expiresAt: Date().addingTimeInterval(3600)
            )
        )
        let selector = RouteSelector(prober: HTTPHealthRouteProber.makeProber(http: http, requireSignedHealth: false))
        let client = CicadaControlClient(directory: directory, authorizationStore: store, routeSelector: selector, http: http)

        let out = try await client.execute(
            ControlCommandRequest(deviceId: deviceA, command: "sleep_displays"),
            isHighRisk: true
        ).get()
        XCTAssertTrue(out.response.ok)
        let hydrated = try XCTUnwrap(directory.device(for: deviceA))
        XCTAssertEqual(hydrated.protectionMode, .systemLock)
        XCTAssertTrue(hydrated.sentryArmed)
        XCTAssertFalse(hydrated.sentryAlarming)
    }

    func testContinuousProtectionSyncsAcrossStartTimedAndStopAndDecodesLegacyJSON() async throws {
        // 1. 旧版持久化 JSON 缺少 continuousProtection 字段时应平滑向后兼容为 false
        let legacyJSON = """
        {
          "deviceId": "\(deviceA)",
          "displayName": "Legacy Mac",
          "formFactor": "macbook_pro",
          "publicKeyFingerprint": "\(fpA)",
          "leaseMinutes": 0,
          "lidCloseGuardEnabled": false
        }
        """
        let decodedLegacy = try JSONDecoder().decode(MacDeviceRecord.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(decodedLegacy.continuousProtection)

        // 2. 完整闭环：开启无限 -> 切定时 -> 关闭（含守护仍在运行但 manual 已关闭场景）
        let lanURL = try XCTUnwrap(URL(string: "http://192.168.1.48:18787"))
        final class PhaseBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = "start_inf"
            func get() -> String { lock.withLock { value } }
            func set(_ next: String) { lock.withLock { value = next } }
        }
        let phaseBox = PhaseBox()

        let http = StubHTTPPerformer { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasSuffix("/v1/local/health") {
                let body = """
                {"ok":true,"auth_required":true,"device_id":"\(self.deviceA)","public_key_fingerprint":"\(self.fpA)"}
                """
                return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            let phase = phaseBox.get()
            let resp: String
            switch phase {
            case "start_inf":
                resp = """
                {"ok":true,"command":"work_session_start","message":"已持续开启防合盖","data":{"lid_guard_active":"true","continuous":"true","lease_remaining_sec":"0","sleep_hold_state":"active"}}
                """
            case "switch_timed":
                resp = """
                {"ok":true,"command":"work_session_start","message":"将保持唤醒 120 分钟","data":{"lid_guard_active":"true","continuous":"false","lease_remaining_sec":"7200","sleep_hold_state":"active"}}
                """
            default:
                resp = """
                {"ok":true,"command":"work_session_stop","message":"已结束唤醒保护","data":{"lid_guard_active":"true","continuous":"false","lease_remaining_sec":"0","no_sleep_state":"active"}}
                """
            }
            return (Data(resp.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        let directory = DeviceDirectory(initialDevices: [
            MacDeviceRecord(
                deviceId: deviceA,
                displayName: "Huxley MacBook Pro",
                formFactor: .macBookPro,
                publicKeyFingerprint: fpA,
                lanEndpoint: lanURL
            ),
        ])
        let store = AuthorizationStore(keychain: InMemoryKeychainStore())
        try store.save(
            DeviceAuthorizationGrant(
                grantId: "g-inf-sync",
                deviceId: deviceA,
                publicKeyFingerprint: fpA,
                bearerToken: "cicada_tk_inf_sync",
                scopes: ClientScope.allCases,
                expiresAt: Date().addingTimeInterval(3600)
            )
        )
        let selector = RouteSelector(prober: HTTPHealthRouteProber.makeProber(http: http, requireSignedHealth: false))
        let client = CicadaControlClient(directory: directory, authorizationStore: store, routeSelector: selector, http: http)

        // Step A: 开启无限防合盖
        _ = try await client.execute(
            ControlCommandRequest(deviceId: deviceA, command: "work_session_start", params: ["continuous": "true"])
        ).get()
        let afterInf = try XCTUnwrap(directory.device(for: deviceA))
        XCTAssertTrue(afterInf.continuousProtection)
        XCTAssertTrue(afterInf.lidCloseGuardEnabled)
        XCTAssertEqual(afterInf.leaseMinutes, 0)

        // Step B: 拖回 2 小时定时
        phaseBox.set("switch_timed")
        _ = try await client.execute(
            ControlCommandRequest(deviceId: deviceA, command: "work_session_start", params: ["lease_minutes": "120"])
        ).get()
        let afterTimed = try XCTUnwrap(directory.device(for: deviceA))
        XCTAssertFalse(afterTimed.continuousProtection)
        XCTAssertTrue(afterTimed.lidCloseGuardEnabled)
        XCTAssertEqual(afterTimed.leaseMinutes, 120)

        // Step C: 关闭防合盖（即便 Sentry 仍持有电源锁，用户开关与无限状态均应回落为 false）
        phaseBox.set("stop")
        _ = try await client.execute(
            ControlCommandRequest(deviceId: deviceA, command: "work_session_stop", params: ["disable_privacy_shield": "false"])
        ).get()
        let afterStop = try XCTUnwrap(directory.device(for: deviceA))
        XCTAssertFalse(afterStop.continuousProtection)
        XCTAssertFalse(afterStop.lidCloseGuardEnabled)
        XCTAssertEqual(afterStop.leaseMinutes, 0)
    }
}
