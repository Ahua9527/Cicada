import CryptoKit
import Foundation
import XCTest
@testable import CicadaClientCore

private final class CountingKeychainStore: KeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]
    private(set) var saveCalls = 0
    private(set) var loadCalls = 0
    private(set) var deleteCalls = 0
    private(set) var listCalls = 0
    var transientLoadError: Error?

    func save(data: Data, for account: String) throws {
        lock.withLock {
            saveCalls += 1
            storage[account] = data
        }
    }

    func load(account: String) throws -> Data? {
        try lock.withLock {
            loadCalls += 1
            if let err = transientLoadError {
                throw err
            }
            return storage[account]
        }
    }

    func delete(account: String) throws {
        lock.withLock {
            deleteCalls += 1
            storage.removeValue(forKey: account)
        }
    }

    func listAccounts() -> [String] {
        lock.withLock {
            listCalls += 1
            return Array(storage.keys)
        }
    }

    func setRaw(data: Data, for account: String) {
        lock.withLock { storage[account] = data }
    }

    func counts() -> (save: Int, load: Int, delete: Int, list: Int) {
        lock.withLock { (saveCalls, loadCalls, deleteCalls, listCalls) }
    }
}

private final class RecordingHTTPPerformer: HTTPPerforming, @unchecked Sendable {
    private let lock = NSLock()
    private let handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private var captured: [URLRequest] = []

    init(handler: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)) {
        self.handler = handler
    }

    func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { captured.append(request) }
        return try await handler(request)
    }

    var requests: [URLRequest] {
        lock.withLock { captured }
    }
}

final class CicadaClientCorePerformanceAndRoutingTests: XCTestCase {
    private let deviceA = "MAC_0123456789ABCDEF0123456789ABCDEF"
    private let deviceB = "MAC_FEDCBA9876543210FEDCBA9876543210"
    private let fpA = "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789"

    func testRouteSelectorHappyEyeballsHealthyLANWinsWithoutProbingFallback() async throws {
        final class ChannelRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var channels: [RouteChannel] = []
            func append(_ c: RouteChannel) { lock.withLock { channels.append(c) } }
            var snapshot: [RouteChannel] { lock.withLock { channels } }
        }

        let lanURL = try XCTUnwrap(URL(string: "http://192.168.1.20:18787"))
        let vpnURL = try XCTUnwrap(URL(string: "http://100.64.0.8:18787"))
        let relayURL = try XCTUnwrap(URL(string: "https://relay.cicada.dev"))
        let device = MacDeviceRecord(
            deviceId: deviceA, displayName: "Studio", formFactor: .macStudio,
            publicKeyFingerprint: fpA, lanEndpoint: lanURL, vpnEndpoint: vpnURL, relayEndpoint: relayURL
        )

        let recorder = ChannelRecorder()
        let selector = RouteSelector(cacheTTL: 20, lanHeadStart: 0.12, vpnGracePeriod: 0.12) { cand in
            recorder.append(cand.channel)
            if cand.channel == .lan {
                try? await Task.sleep(nanoseconds: 5_000_000)
                return RouteProbeResult(candidate: cand, reachable: true, latencyMs: 5, observedFingerprint: self.fpA)
            }
            return RouteProbeResult(candidate: cand, reachable: true, latencyMs: 25, observedFingerprint: self.fpA)
        }

        let started = Date()
        let selected = await selector.selectRoute(for: device)
        let elapsedMs = Date().timeIntervalSince(started) * 1000.0

        XCTAssertEqual(selected?.channel, .lan)
        XCTAssertLessThan(elapsedMs, 100, "Healthy LAN should finish quickly without waiting for fallback timers")
        XCTAssertEqual(recorder.snapshot, [.lan], "Fast healthy LAN must short-circuit without launching VPN or Relay probes")
    }

    func testRouteSelectorHappyEyeballsDeadLANAndDeadVPNFastFallbackAndNegativeCache() async throws {
        final class ChannelCounter: @unchecked Sendable {
            private let lock = NSLock()
            var counts: [RouteChannel: Int] = [:]
            func inc(_ c: RouteChannel) { lock.withLock { counts[c, default: 0] += 1 } }
            func get(_ c: RouteChannel) -> Int { lock.withLock { counts[c, default: 0] } }
        }

        let lanURL = try XCTUnwrap(URL(string: "http://192.168.1.99:18787"))
        let vpnURL = try XCTUnwrap(URL(string: "http://100.64.0.99:18787"))
        let relayURL = try XCTUnwrap(URL(string: "https://relay.cicada.dev"))
        let device = MacDeviceRecord(
            deviceId: deviceA, displayName: "Studio", formFactor: .macStudio,
            publicKeyFingerprint: fpA, lanEndpoint: lanURL, vpnEndpoint: vpnURL, relayEndpoint: relayURL
        )

        let counter = ChannelCounter()
        let selector = RouteSelector(cacheTTL: 0.01, negativeCacheTTL: 60, lanHeadStart: 0.06, vpnGracePeriod: 0.06) { cand in
            counter.inc(cand.channel)
            switch cand.channel {
            case .lan:
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                return RouteProbeResult(candidate: cand, reachable: false, latencyMs: 9999, observedFingerprint: "")
            case .vpn:
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                return RouteProbeResult(candidate: cand, reachable: false, latencyMs: 9999, observedFingerprint: "")
            case .relay:
                try? await Task.sleep(nanoseconds: 15_000_000)
                return RouteProbeResult(candidate: cand, reachable: true, latencyMs: 15, observedFingerprint: self.fpA)
            }
        }

        let t0 = Date()
        let first = await selector.selectRoute(for: device)
        let firstMs = Date().timeIntervalSince(t0) * 1000.0
        XCTAssertEqual(first?.channel, .relay)
        XCTAssertLessThan(firstMs, 500, "Staggered Happy-Eyeballs must cancel dead LAN & VPN instead of waiting 3.5s")
        XCTAssertEqual(counter.get(.lan), 1)
        XCTAssertEqual(counter.get(.vpn), 1)
        XCTAssertEqual(counter.get(.relay), 1)

        // Expire route TTL (10ms) while keeping 60s negative cache active.
        try await Task.sleep(nanoseconds: 25_000_000)
        let t1 = Date()
        let second = await selector.selectRoute(for: device)
        let secondMs = Date().timeIntervalSince(t1) * 1000.0
        XCTAssertEqual(second?.channel, .relay)
        XCTAssertLessThan(secondMs, 120, "Negatively cached LAN/VPN should go straight to Relay")
        XCTAssertEqual(counter.get(.lan), 1, "Negatively cached LAN must not be re-probed")
        XCTAssertEqual(counter.get(.vpn), 1, "Negatively cached VPN must not be re-probed")
        XCTAssertEqual(counter.get(.relay), 2)
    }

    func testRouteSelectorHappyEyeballsHealthyVPNBeatsFasterRelay() async throws {
        let lanURL = try XCTUnwrap(URL(string: "http://192.168.1.99:18787"))
        let vpnURL = try XCTUnwrap(URL(string: "http://100.64.0.8:18787"))
        let relayURL = try XCTUnwrap(URL(string: "https://relay.cicada.dev"))
        let device = MacDeviceRecord(
            deviceId: deviceA, displayName: "Studio", formFactor: .macStudio,
            publicKeyFingerprint: fpA, lanEndpoint: lanURL, vpnEndpoint: vpnURL, relayEndpoint: relayURL
        )

        let selector = RouteSelector(cacheTTL: 20, lanHeadStart: 0.05, vpnGracePeriod: 0.12) { cand in
            switch cand.channel {
            case .lan:
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                return RouteProbeResult(candidate: cand, reachable: false, latencyMs: 9999, observedFingerprint: "")
            case .vpn:
                try? await Task.sleep(nanoseconds: 45_000_000)
                return RouteProbeResult(candidate: cand, reachable: true, latencyMs: 45, observedFingerprint: self.fpA)
            case .relay:
                try? await Task.sleep(nanoseconds: 10_000_000)
                return RouteProbeResult(candidate: cand, reachable: true, latencyMs: 10, observedFingerprint: self.fpA)
            }
        }

        let selected = await selector.selectRoute(for: device)
        XCTAssertEqual(selected?.channel, .vpn, "Healthy VPN within grace window must still beat faster Relay")
    }

    func testRouteSelectorNegativeCacheInvalidatesOnNetworkChangeManualReprobeAndFallbackRecovery() async throws {
        final class RouteState: @unchecked Sendable {
            private let lock = NSLock()
            var lanAlive = false
            var relayAlive = true
            var lanProbes = 0
            func snapshot() -> (lanAlive: Bool, relayAlive: Bool) {
                lock.withLock { (lanAlive, relayAlive) }
            }
            func set(lanAlive: Bool, relayAlive: Bool) {
                lock.withLock { self.lanAlive = lanAlive; self.relayAlive = relayAlive }
            }
            func bumpLan() { lock.withLock { lanProbes += 1 } }
            var totalLanProbes: Int { lock.withLock { lanProbes } }
        }

        let lanURL = try XCTUnwrap(URL(string: "http://192.168.1.55:18787"))
        let relayURL = try XCTUnwrap(URL(string: "https://relay.cicada.dev"))
        let device = MacDeviceRecord(
            deviceId: deviceA, displayName: "Studio", formFactor: .macStudio,
            publicKeyFingerprint: fpA, lanEndpoint: lanURL, relayEndpoint: relayURL
        )

        let state = RouteState()
        let selector = RouteSelector(cacheTTL: 0, negativeCacheTTL: 60, lanHeadStart: 0.05, vpnGracePeriod: 0.05) { cand in
            let snap = state.snapshot()
            if cand.channel == .lan {
                state.bumpLan()
                return RouteProbeResult(candidate: cand, reachable: snap.lanAlive, latencyMs: snap.lanAlive ? 3 : 9999, observedFingerprint: snap.lanAlive ? self.fpA : "")
            }
            return RouteProbeResult(candidate: cand, reachable: snap.relayAlive, latencyMs: snap.relayAlive ? 20 : 9999, observedFingerprint: snap.relayAlive ? self.fpA : "")
        }

        selector.handleNetworkPathChange(isCellularOnly: false, signature: "satisfied|wifi:true|cell:false|other:false")

        // 1. LAN dead -> negatively cached
        let r1 = await selector.selectRoute(for: device)
        XCTAssertEqual(r1?.channel, .relay)
        XCTAssertEqual(state.totalLanProbes, 1)

        // 2. LAN recovers, but negative cache skips LAN on same network signature
        state.set(lanAlive: true, relayAlive: true)
        let r2 = await selector.selectRoute(for: device)
        XCTAssertEqual(r2?.channel, .relay)
        XCTAssertEqual(state.totalLanProbes, 1)

        // 3. Network change clears negative cache -> LAN probed and chosen
        selector.handleNetworkPathChange(isCellularOnly: false, signature: "satisfied|wifi:true|cell:true|other:false")
        let r3 = await selector.selectRoute(for: device)
        XCTAssertEqual(r3?.channel, .lan)
        XCTAssertEqual(state.totalLanProbes, 2)

        // 4. Mark LAN dead again, then manual forceReprobe clears negative cache
        state.set(lanAlive: false, relayAlive: true)
        _ = await selector.selectRoute(for: device)
        XCTAssertEqual(state.totalLanProbes, 3)

        state.set(lanAlive: true, relayAlive: true)
        let r4 = await selector.selectRoute(for: device, forceReprobe: true)
        XCTAssertEqual(r4?.channel, .lan)
        XCTAssertEqual(state.totalLanProbes, 4)

        // 5. Mark LAN dead again; if Relay later goes down, selector falls back to negatively-cached LAN and recovers!
        state.set(lanAlive: false, relayAlive: true)
        _ = await selector.selectRoute(for: device)
        XCTAssertEqual(state.totalLanProbes, 5)

        state.set(lanAlive: true, relayAlive: false)
        let r5 = await selector.selectRoute(for: device)
        XCTAssertEqual(r5?.channel, .lan, "When primary candidates fail, negatively cached LAN must be tried as fallback")
        XCTAssertEqual(state.totalLanProbes, 6)
    }

    func testControlTransportFailoverExcludesFailedChannelWithoutReprobingIt() async throws {
        final class FailoverState: @unchecked Sendable {
            private let lock = NSLock()
            var lanCommandShouldFail = false
            var lanHealthProbesAfterFailure = 0
            func triggerLanFailure() { lock.withLock { lanCommandShouldFail = true } }
            func isFailed() -> Bool { lock.withLock { lanCommandShouldFail } }
            func recordLanHealthProbe() {
                lock.withLock {
                    if lanCommandShouldFail { lanHealthProbesAfterFailure += 1 }
                }
            }
            var probesAfterFailure: Int { lock.withLock { lanHealthProbesAfterFailure } }
        }

        let lanURL = try XCTUnwrap(URL(string: "http://192.168.1.44:18787"))
        let relayURL = try XCTUnwrap(URL(string: "https://relay.cicada.dev"))
        let state = FailoverState()

        let http = RecordingHTTPPerformer { request in
            let url = try XCTUnwrap(request.url)
            if url.host == "192.168.1.44" {
                if url.path.hasSuffix("/v1/local/health") {
                    state.recordLanHealthProbe()
                    if state.isFailed() {
                        throw URLError(.cannotConnectToHost)
                    }
                    let body = #"{"ok":true,"auth_required":true,"device_id":"\#(self.deviceA)","public_key_fingerprint":"\#(self.fpA)"}"#
                    return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if state.isFailed() {
                    throw URLError(.networkConnectionLost)
                }
                return (Data(#"{"ok":true,"command":"status","message":"ok"}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            if url.path.hasSuffix("/health") {
                return (Data(#"{"ok":true}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            return (Data(#"{"ok":true,"command":"status","message":"via relay"}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        let directory = DeviceDirectory(initialDevices: [
            MacDeviceRecord(
                deviceId: deviceA, displayName: "Mobile Mac", formFactor: .macBookPro,
                publicKeyFingerprint: fpA, lanEndpoint: lanURL, relayEndpoint: relayURL
            ),
        ])
        let store = AuthorizationStore(keychain: InMemoryKeychainStore())
        try store.save(DeviceAuthorizationGrant(
            grantId: "g-fo", deviceId: deviceA, publicKeyFingerprint: fpA,
            bearerToken: "cicada_tk_fo", scopes: ClientScope.allCases,
            expiresAt: Date().addingTimeInterval(3600)
        ))
        let selector = RouteSelector(cacheTTL: 60, prober: HTTPHealthRouteProber.makeProber(http: http, requireSignedHealth: false))
        let client = CicadaControlClient(directory: directory, authorizationStore: store, routeSelector: selector, http: http)

        let first = try await client.execute(ControlCommandRequest(deviceId: deviceA, command: "status")).get()
        XCTAssertEqual(first.route.channel, .lan)

        state.triggerLanFailure()
        let failover = try await client.execute(ControlCommandRequest(deviceId: deviceA, command: "status")).get()
        XCTAssertEqual(failover.route.channel, .relay)
        XCTAssertEqual(state.probesAfterFailure, 0, "Failover must exclude the just-failed LAN channel and never re-probe it")
    }

    func testRouteSelectorSingleFlightCoalescingAndPartialCallerCancellation() async throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var probes = 0
            func inc() { lock.withLock { probes += 1 } }
            var value: Int { lock.withLock { probes } }
        }

        let device = MacDeviceRecord(
            deviceId: deviceA, displayName: "Studio", formFactor: .macStudio,
            publicKeyFingerprint: fpA,
            lanEndpoint: URL(string: "http://192.168.1.99:18787"),
            relayEndpoint: URL(string: "https://relay.cicada.dev")
        )

        // 1. 10 concurrent callers coalesce into 1 flight (2 probes: LAN + Relay, not 20)
        let counter = Counter()
        let selector = RouteSelector(cacheTTL: 20, lanHeadStart: 0.05, vpnGracePeriod: 0.05) { cand in
            counter.inc()
            try? await Task.sleep(nanoseconds: 40_000_000)
            return RouteProbeResult(
                candidate: cand,
                reachable: cand.channel == .relay,
                latencyMs: 40,
                observedFingerprint: cand.channel == .relay ? self.fpA : ""
            )
        }

        let routes: [SelectedRoute?] = await withTaskGroup(of: SelectedRoute?.self) { group in
            for _ in 0 ..< 10 {
                group.addTask { await selector.selectRoute(for: device) }
            }
            var out: [SelectedRoute?] = []
            for await r in group { out.append(r) }
            return out
        }
        XCTAssertEqual(routes.count, 10)
        XCTAssertTrue(routes.allSatisfy { $0?.channel == .relay })
        XCTAssertEqual(counter.value, 2, "10 concurrent callers must share 1 single-flight probe")

        // 2. Cancelling 1 waiter while 3 others wait must NOT abort the shared flight
        let counter2 = Counter()
        let selector2 = RouteSelector(cacheTTL: 20, lanHeadStart: 0.05, vpnGracePeriod: 0.05) { cand in
            counter2.inc()
            try? await Task.sleep(nanoseconds: 80_000_000)
            return RouteProbeResult(candidate: cand, reachable: cand.channel == .lan, latencyMs: 80, observedFingerprint: self.fpA)
        }
        let cancelledTask = Task { await selector2.selectRoute(for: device) }
        let survivor1 = Task { await selector2.selectRoute(for: device) }
        let survivor2 = Task { await selector2.selectRoute(for: device) }
        let survivor3 = Task { await selector2.selectRoute(for: device) }
        try await Task.sleep(nanoseconds: 15_000_000)
        cancelledTask.cancel()

        let cancelledResult = await cancelledTask.value
        let s1 = await survivor1.value
        let s2 = await survivor2.value
        let s3 = await survivor3.value

        XCTAssertNil(cancelledResult)
        XCTAssertEqual(s1?.channel, .lan)
        XCTAssertEqual(s2?.channel, .lan)
        XCTAssertEqual(s3?.channel, .lan)
        XCTAssertLessThanOrEqual(counter2.value, 2, "Surviving waiters must still share the single in-flight probe")
    }

    func testFastHexMatchesReferenceFormattingAndDefaultSessionPoolConfig() {
        let samples = [Data(), Data("hello cicada".utf8), Data((0 ..< 256).map(UInt8.init))]
        for sample in samples {
            let digest = SHA256.hash(data: sample)
            let expected = digest.map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(FastHex.lowercaseHex(digest), expected)
        }

        let cfg = URLSessionHTTPPerformer.defaultSession.configuration
        XCTAssertEqual(cfg.httpMaximumConnectionsPerHost, 24)
        XCTAssertNil(cfg.urlCache)
    }

    func testAuthorizationStoreWriteThroughCacheNegativeCacheRevokeAndTransientErrors() throws {
        let kc = CountingKeychainStore()
        let store = AuthorizationStore(keychain: kc)

        let grantA = DeviceAuthorizationGrant(
            grantId: "g-a", deviceId: deviceA, publicKeyFingerprint: fpA,
            bearerToken: "cicada_tk_a", scopes: ClientScope.allCases,
            expiresAt: Date().addingTimeInterval(3600)
        )
        let grantB = DeviceAuthorizationGrant(
            grantId: "g-b", deviceId: deviceB, publicKeyFingerprint: fpA,
            bearerToken: "cicada_tk_b", scopes: ClientScope.allCases,
            expiresAt: Date().addingTimeInterval(3600)
        )
        let expiredGrant = DeviceAuthorizationGrant(
            grantId: "g-exp", deviceId: "MAC_11111111111111111111111111111111",
            publicKeyFingerprint: fpA, bearerToken: "cicada_tk_exp",
            scopes: ClientScope.allCases, expiresAt: Date().addingTimeInterval(-60)
        )

        try store.save(grantA)
        try store.save(grantB)
        try store.save(expiredGrant)

        // Write-through cache hits: 50 lookups -> 0 Keychain loads
        for _ in 0 ..< 50 {
            XCTAssertEqual(store.activeGrant(for: deviceA)?.grantId, "g-a")
            XCTAssertEqual(store.grant(for: deviceB)?.grantId, "g-b")
            XCTAssertNil(store.activeGrant(for: expiredGrant.deviceId))
        }
        XCTAssertEqual(kc.counts().load, 0)

        // Negative cache for missing account: 20 lookups -> only 1 Keychain load
        let unknownId = "MAC_22222222222222222222222222222222"
        for _ in 0 ..< 20 {
            XCTAssertNil(store.activeGrant(for: unknownId))
        }
        XCTAssertEqual(kc.counts().load, 1)

        // authorizedDeviceIds hydrates once, then hits memory on repeated calls
        XCTAssertEqual(store.authorizedDeviceIds(), [deviceA, deviceB].sorted())
        XCTAssertEqual(kc.counts().list, 1)
        XCTAssertEqual(kc.counts().load, 1, "Already write-through cached grants must not re-load from Keychain")

        XCTAssertEqual(store.authorizedDeviceIds(), [deviceA, deviceB].sorted())
        XCTAssertEqual(kc.counts().list, 1, "Second authorizedDeviceIds() must be served from memory")

        // Revoke updates cache immediately without touching Keychain reads
        try store.revoke(deviceId: deviceA)
        XCTAssertNil(store.activeGrant(for: deviceA))
        XCTAssertEqual(store.authorizedDeviceIds(), [deviceB])
        XCTAssertEqual(kc.counts().load, 1)

        // Transient Keychain load error must NOT be negative-cached
        let lockedId = "MAC_33333333333333333333333333333333"
        let lockedGrant = DeviceAuthorizationGrant(
            grantId: "g-locked", deviceId: lockedId, publicKeyFingerprint: fpA,
            bearerToken: "cicada_tk_locked", scopes: ClientScope.allCases,
            expiresAt: Date().addingTimeInterval(3600)
        )
        kc.setRaw(data: try JSONEncoder().encode(lockedGrant), for: "grant.\(lockedId)")
        kc.transientLoadError = KeychainStoreError.osStatus(errSecInteractionNotAllowed)
        XCTAssertNil(store.activeGrant(for: lockedId))
        kc.transientLoadError = nil
        XCTAssertEqual(store.activeGrant(for: lockedId)?.grantId, "g-locked", "Transient Keychain failure must not poison negative cache")

        // Explicit invalidateCache reloads from Keychain
        store.invalidateCache()
        XCTAssertEqual(store.activeGrant(for: deviceB)?.grantId, "g-b")
        XCTAssertEqual(store.authorizedDeviceIds(), [deviceB, lockedId].sorted())
    }

    func testDeviceDirectoryBatchingDebouncedPersistenceNoOpSkipAndUpsertAndSelect() throws {
        let dirURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cicada-pr8-dir-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("devices.json")
        defer { try? FileManager.default.removeItem(at: dirURL.deletingLastPathComponent()) }

        // 1. upsertAndSelect persists device and selection immediately
        let dir = DeviceDirectory(storageURL: dirURL, flushDebounceInterval: 0.05)
        let recA = MacDeviceRecord(deviceId: deviceA, displayName: "Mac A", formFactor: .macStudio, publicKeyFingerprint: fpA)
        let recB = MacDeviceRecord(deviceId: deviceB, displayName: "Mac B", formFactor: .macBookPro, publicKeyFingerprint: fpA)
        dir.upsert(recA)
        dir.upsertAndSelect(recB)

        let reload1 = DeviceDirectory(storageURL: dirURL)
        XCTAssertEqual(reload1.allDevices.count, 2)
        XCTAssertEqual(reload1.activeDevice?.deviceId, deviceB)

        // 2. batchUpdate + flush persists all mutations cleanly
        dir.batchUpdate { ctx in
            ctx.update(deviceId: deviceA) { $0.isOnline = true; $0.latencyMs = 4 }
            ctx.update(deviceId: deviceB) { $0.isOnline = true; $0.latencyMs = 9; $0.protectionMode = .privacyShield }
        }
        XCTAssertEqual(dir.device(for: deviceA)?.latencyMs, 4)
        XCTAssertEqual(dir.device(for: deviceB)?.protectionMode, .privacyShield)
        dir.flush()

        let reload2 = DeviceDirectory(storageURL: dirURL)
        XCTAssertEqual(reload2.device(for: deviceA)?.latencyMs, 4)
        XCTAssertEqual(reload2.device(for: deviceB)?.latencyMs, 9)
        XCTAssertEqual(reload2.device(for: deviceB)?.protectionMode, .privacyShield)

        // 3. No-op update does not rewrite disk file mtime
        let beforeMtime = try FileManager.default.attributesOfItem(atPath: dirURL.path)[.modificationDate] as? Date
        dir.update(deviceId: deviceA) { _ in }
        dir.flush()
        let afterMtime = try FileManager.default.attributesOfItem(atPath: dirURL.path)[.modificationDate] as? Date
        XCTAssertEqual(beforeMtime, afterMtime)

        // 4. O(N) init dedup handles missing/duplicate orderedIds without duplicates
        struct RawState: Codable {
            let orderedIds: [String]
            let selectedDeviceId: String?
            let records: [MacDeviceRecord]
        }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dupState = RawState(orderedIds: [deviceB, deviceB, "MAC_MISSING"], selectedDeviceId: deviceB, records: [recA, recB])
        try enc.encode(dupState).write(to: dirURL, options: .atomic)
        let deduped = DeviceDirectory(storageURL: dirURL)
        XCTAssertEqual(deduped.allDevices.map(\.deviceId), [deviceB, deviceA])
    }

    func testBonjourZeroRegexValidationAndEqualityDiffDeduplication() throws {
        let endpoint = try XCTUnwrap(URL(string: "http://192.168.1.50:18787"))

        // Validation edge cases
        XCTAssertNotNil(BonjourDeviceBrowser.parseTXTRecord(
            ["device_id": "MAC_0123456789abcdefABCDEF0123456789", "fp": fpA, "auth": "required", "name": "  Studio  "],
            endpoint: endpoint
        ))
        XCTAssertEqual(
            BonjourDeviceBrowser.parseTXTRecord(
                ["device_id": deviceA, "fp": fpA, "auth": "required", "name": "  Studio  "],
                endpoint: endpoint
            )?.displayName,
            "Studio"
        )
        XCTAssertEqual(
            BonjourDeviceBrowser.parseTXTRecord(
                ["device_id": deviceA, "fp": fpA, "auth": "required", "name": "   "],
                endpoint: endpoint
            )?.displayName,
            "Mac"
        )
        // Reject invalid device IDs (wrong length, non-hex, trailing newline, lowercase prefix)
        for badId in [
            "MAC_0123456789ABCDEF0123456789ABCDE",     // 31 hex chars
            "MAC_0123456789ABCDEF0123456789ABCDEFF",   // 33 hex chars
            "MAC_0123456789ABCDEF0123456789ABCDEG",    // 'G' non-hex
            "MAC_0123456789ABCDEF0123456789ABCDEF\n",  // trailing newline
            "mac_0123456789ABCDEF0123456789ABCDEF",    // lowercase prefix
        ] {
            XCTAssertNil(
                BonjourDeviceBrowser.parseTXTRecord(["device_id": badId, "fp": fpA, "auth": "required"], endpoint: endpoint),
                "Expected rejection for device_id: \(badId.debugDescription)"
            )
            XCTAssertNil(
                PairingPassPayload.parse(uri: "cicada://pair?device=\(badId)&fp=\(fpA)&code=482910"),
                "Expected PairingPassPayload rejection for device_id: \(badId.debugDescription)"
            )
        }

        // Equality diff deduplication across 50 unchanged ticks
        final class EmitCounter: @unchecked Sendable {
            private let lock = NSLock()
            var snapshots: [[BonjourDiscoveredDevice]] = []
            func record(_ s: [BonjourDiscoveredDevice]) { lock.withLock { snapshots.append(s) } }
            var count: Int { lock.withLock { snapshots.count } }
        }
        let emits = EmitCounter()
        let pm = PairingManager(directory: DeviceDirectory(), authorizationStore: AuthorizationStore(keychain: InMemoryKeychainStore()))
        let browser = BonjourDeviceBrowser(pairingManager: pm, onDevicesChanged: { devices in
            emits.record(devices)
        })

        let dev1 = BonjourDiscoveredDevice(deviceId: deviceA, displayName: "Alpha Mac", publicKeyFingerprint: fpA, lanEndpoint: endpoint)
        let dev2 = BonjourDiscoveredDevice(deviceId: deviceB, displayName: "Beta Mac", publicKeyFingerprint: fpA, lanEndpoint: endpoint)

        for _ in 0 ..< 50 {
            browser.applyDiscoveredDevices([dev2, dev1])
        }
        XCTAssertEqual(emits.count, 1, "50 identical mDNS batches must emit onDevicesChanged only once")
        XCTAssertEqual(pm.discoveredDevices.map(\.deviceId), [deviceA, deviceB])

        // Port/endpoint change triggers a new emission
        let updatedEndpoint = try XCTUnwrap(URL(string: "http://192.168.1.50:19999"))
        let dev1Moved = BonjourDiscoveredDevice(deviceId: deviceA, displayName: "Alpha Mac", publicKeyFingerprint: fpA, lanEndpoint: updatedEndpoint)
        browser.applyDiscoveredDevices([dev2, dev1Moved])
        XCTAssertEqual(emits.count, 2)

        // Device disappears -> triggers a new emission and removes ghost device
        browser.applyDiscoveredDevices([dev1Moved])
        XCTAssertEqual(emits.count, 3)
        XCTAssertEqual(pm.discoveredDevices.map(\.deviceId), [deviceA])
    }

    func testLocalHTTPPairingClientSendsLongPollWaitMsAndSupportsLegacyServers() async throws {
        final class PollCounter: @unchecked Sendable {
            private let lock = NSLock()
            var count = 0
            func next() -> Int { lock.withLock { count += 1; return count } }
        }

        let lanURL = try XCTUnwrap(URL(string: "http://192.168.1.25:18787"))
        let pass = PairingPassPayload(
            deviceId: deviceA, displayName: "Studio", formFactor: .macStudio,
            publicKeyFingerprint: fpA, pairingCode: "482910", lanEndpoint: lanURL
        )

        // 1. Default client sends wait_ms=15000, timeout >= 20s, and handles legacy immediate 202 fallback
        let counter = PollCounter()
        let http = RecordingHTTPPerformer { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasSuffix("/v1/local/pair") {
                let body = #"{"ok":true,"status":"pending_confirmation","pairing_request_id":"pair_lp_test","public_key_fingerprint":"\#(self.fpA)"}"#
                return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 202, httpVersion: nil, headerFields: nil)!)
            }
            if counter.next() == 1 {
                return (Data(#"{"ok":true,"status":"pending_confirmation"}"#.utf8), HTTPURLResponse(url: url, statusCode: 202, httpVersion: nil, headerFields: nil)!)
            }
            let exp = Int64(Date().timeIntervalSince1970 * 1000) + 3_600_000
            let approved = #"{"ok":true,"status":"approved","grant_id":"g-lp","token":"cicada_tk_lp","public_key_fingerprint":"\#(self.fpA)","expires_at":\#(exp)}"#
            return (Data(approved.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        let client = LocalHTTPPairingClient(
            http: http, clientId: "ios-lp-test", clientName: "iPhone",
            maxPollAttempts: 3, pollIntervalNanoseconds: 0
        )
        let grant = try await client.confirm(pass: pass).get()
        XCTAssertEqual(grant.grantId, "g-lp")

        let statusReqs = http.requests.filter { $0.url?.path.hasSuffix("/v1/local/pair/status") == true }
        XCTAssertEqual(statusReqs.count, 2)
        for req in statusReqs {
            let comps = try XCTUnwrap(req.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
            XCTAssertEqual(comps.queryItems?.first(where: { $0.name == "wait_ms" })?.value, "15000")
            XCTAssertGreaterThanOrEqual(req.timeoutInterval, 20.0)
        }

        // 2. longPollWaitMs: 0 omits wait_ms and keeps 5s timeout
        let httpNoLP = RecordingHTTPPerformer { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasSuffix("/v1/local/pair") {
                let body = #"{"ok":true,"status":"pending_confirmation","pairing_request_id":"pair_nolp","public_key_fingerprint":"\#(self.fpA)"}"#
                return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 202, httpVersion: nil, headerFields: nil)!)
            }
            let exp = Int64(Date().timeIntervalSince1970 * 1000) + 3_600_000
            let approved = #"{"ok":true,"status":"approved","grant_id":"g-nolp","token":"cicada_tk_nolp","public_key_fingerprint":"\#(self.fpA)","expires_at":\#(exp)}"#
            return (Data(approved.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let clientNoLP = LocalHTTPPairingClient(
            http: httpNoLP, clientId: "ios-nolp", clientName: "iPhone",
            maxPollAttempts: 2, pollIntervalNanoseconds: 0, longPollWaitMs: 0
        )
        _ = try await clientNoLP.confirm(pass: pass).get()
        let noLPStatus = try XCTUnwrap(httpNoLP.requests.first { $0.url?.path.hasSuffix("/v1/local/pair/status") == true })
        let noLPComps = try XCTUnwrap(noLPStatus.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        XCTAssertNil(noLPComps.queryItems?.first(where: { $0.name == "wait_ms" }))
        XCTAssertEqual(noLPStatus.timeoutInterval, 5.0)
    }
}
