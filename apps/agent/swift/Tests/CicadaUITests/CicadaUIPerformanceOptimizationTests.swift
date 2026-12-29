import AppKit
import CicadaCore
import CicadaIPC
import CicadaSleepHoldCore
import CicadaSystem
@testable import CicadaUI
import Combine
import Darwin
import XCTest

final class CicadaUIPerformanceOptimizationTests: XCTestCase {
    // MARK: - 1. QRCodeImageCache

    func testQRCodeImageCacheHitsOnSamePayloadAndInvalidatesOnChange() throws {
        let cache = QRCodeImageCache(maxEntries: 2)
        let payloadA = "cicada://pair?device=MAC_11111111111111111111111111111111&code=123456"
        let payloadB = "cicada://pair?device=MAC_11111111111111111111111111111111&code=654321"
        let payloadC = "cicada://pair?device=MAC_11111111111111111111111111111111&code=999999"

        let firstA = try XCTUnwrap(cache.image(for: payloadA))
        let secondA = try XCTUnwrap(cache.image(for: payloadA))
        XCTAssertTrue(firstA === secondA, "identical payload should hit cached NSImage instance")
        XCTAssertEqual(cache.cacheMissCount, 1)
        XCTAssertEqual(cache.cacheHitCount, 1)

        let firstB = try XCTUnwrap(cache.image(for: payloadB))
        XCTAssertFalse(firstA === firstB, "payload change should generate a distinct QR image")
        XCTAssertEqual(cache.cacheMissCount, 2)
        XCTAssertEqual(cache.cachedEntryCount, 2)

        // Evicts oldest entry when maxEntries (2) is exceeded.
        _ = try XCTUnwrap(cache.image(for: payloadC))
        XCTAssertEqual(cache.cachedEntryCount, 2)
        XCTAssertEqual(cache.cacheMissCount, 3)

        cache.clear()
        XCTAssertEqual(cache.cachedEntryCount, 0)
        XCTAssertEqual(cache.cacheHitCount, 0)
        XCTAssertEqual(cache.cacheMissCount, 0)
    }

    // MARK: - 2. HardwareCutoutThumbnailCache

    func testHardwareCutoutThumbnailCacheDownsamplesAndMemoizes() throws {
        let cache = HardwareCutoutThumbnailCache()
        for assetName in ["MacBookProSilkVeil", "MacStudioCutout", "MacMiniCutout"] {
            let thumb1 = try XCTUnwrap(cache.thumbnail(for: assetName), "asset \(assetName) should produce thumbnail")
            let thumb2 = try XCTUnwrap(cache.thumbnail(for: assetName))
            XCTAssertTrue(thumb1 === thumb2, "repeated thumbnail lookup should hit static cache")

            let cg = try XCTUnwrap(thumb1.cgImage(forProposedRect: nil, context: nil, hints: nil))
            XCTAssertLessThanOrEqual(max(cg.width, cg.height), HardwareCutoutThumbnailCache.defaultMenuBarMaxPixelDimension)
            let decodedBytes = cg.width * cg.height * 4
            XCTAssertLessThan(decodedBytes, 64 * 1024, "MenuBar thumbnail RGBA footprint should be < 64KB")
        }
        XCTAssertEqual(cache.cachedEntryCount, 3)
    }

    // MARK: - 3. Stable Model IDs & Equality-Guarded Polling

    func testDisplayModelsHaveStableIDsAndEquatableSemantics() {
        let r1 = ReadinessItem(key: "triggers", label: "报警条件", status: .ok, valueText: "已开启")
        let r2 = ReadinessItem(key: "triggers", label: "报警条件", status: .ok, valueText: "已开启")
        XCTAssertEqual(r1.id, "triggers")
        XCTAssertEqual(r1, r2)

        let c1 = SleepHoldCellData(label: "服务状态", value: "运行中", isMono: false, ok: true)
        let c2 = SleepHoldCellData(label: "服务状态", value: "运行中", isMono: false, ok: true)
        XCTAssertEqual(c1.id, "服务状态")
        XCTAssertEqual(c1, c2)

        let d1 = Diagnostic(level: .warn, message: "唤醒服务尚未开启")
        let d2 = Diagnostic(level: .warn, message: "唤醒服务尚未开启")
        XCTAssertEqual(d1.id, d1.motionKey)
        XCTAssertEqual(d1, d2)

        let f1 = FolderAction(systemImage: "folder", label: "配置目录", isDanger: false, action: {})
        let f2 = FolderAction(systemImage: "folder", label: "配置目录", isDanger: false, action: {})
        XCTAssertEqual(f1.id, "配置目录")
        XCTAssertEqual(f1, f2)
    }

    @MainActor
    func testSentinelsModelEmitsZeroObjectWillChangeOnUnchangedSnapshots() async {
        let snap = SentinelStatusSnapshot(
            state: "running",
            activityHint: "",
            recordingEnabled: true,
            sleepHoldActive: true,
            sleepHoldSessionId: "sess-1"
        )
        var shouldFail = false
        let model = SentinelsModel(statusProvider: {
            if shouldFail {
                throw NSError(domain: "TestSentinel", code: 1, userInfo: [NSLocalizedDescriptionKey: "offline"])
            }
            return SentinelControlResponse(ok: true, message: "ok", status: snap)
        })

        // Warmup first refresh.
        _ = await model.refresh()

        var emitCount = 0
        let cancellable = model.objectWillChange.sink { _ in emitCount += 1 }
        defer { cancellable.cancel() }

        for _ in 0..<10 {
            _ = await model.refresh()
        }
        XCTAssertEqual(emitCount, 0, "unchanged healthy snapshots must emit 0 objectWillChange")

        // Transition to failure emits, then repeated identical failures emit 0.
        shouldFail = true
        _ = await model.refresh()
        XCTAssertGreaterThan(emitCount, 0)

        emitCount = 0
        for _ in 0..<10 {
            _ = await model.refresh()
        }
        XCTAssertEqual(emitCount, 0, "repeated identical failures must emit 0 objectWillChange")
    }

    @MainActor
    func testSleepHoldModelChecksInstalledOffMainThreadAndEmitsZeroOnUnchangedState() async {
        let threadLock = NSLock()
        var ranOnMainThread = true

        let model = SleepHoldModel(
            statusProvider: {
                SleepHoldControlResponse(ok: true, status: .hold, activeSessions: 1)
            },
            isInstalled: {
                threadLock.withLock {
                    ranOnMainThread = Thread.isMainThread
                }
                return true
            }
        )

        _ = await model.refresh()
        XCTAssertFalse(threadLock.withLock { ranOnMainThread }, "isInstalled check must run off @MainActor")
        XCTAssertEqual(model.cells.count, 3)

        var emitCount = 0
        let cancellable = model.objectWillChange.sink { _ in emitCount += 1 }
        defer { cancellable.cancel() }

        for _ in 0..<10 {
            _ = await model.refresh()
        }
        XCTAssertEqual(emitCount, 0, "unchanged SleepHold responses must emit 0 objectWillChange")
    }

    @MainActor
    func testConfigModelStatCacheSkipsRedundantEmitsAndDetectsDiskChange() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let configPath = dir.appendingPathComponent("config.json").path
        let sentryPath = dir.appendingPathComponent("sentry-config.json").path
        let configStore = ConfigStore(path: configPath)
        let sentryStore = SentryConfigStore(path: sentryPath)
        _ = try configStore.initializeLocalDefaultIfNeeded()
        try sentryStore.save(SentryConfiguration())

        let model = ConfigModel(store: configStore, sentryStore: sentryStore)
        XCTAssertTrue(model.hasLoadedConfigFromDisk)

        var emitCount = 0
        let cancellable = model.objectWillChange.sink { _ in emitCount += 1 }
        defer { cancellable.cancel() }

        for _ in 0..<10 {
            model.load()
            await model.loadIfChangedAsync()
        }
        XCTAssertEqual(emitCount, 0, "unchanged files must emit 0 objectWillChange")

        // External atomic write should invalidate stat(2) signature and update draft.
        var updated = try configStore.load()
        updated.relayURL = "https://relay.updated.example.org"
        try configStore.save(updated)

        await model.loadIfChangedAsync()
        XCTAssertEqual(model.draft.relayURL, "https://relay.updated.example.org")
        XCTAssertGreaterThan(emitCount, 0)
    }

    // MARK: - 4. LocalInstrumentModel: Fail-Fast, Equality Guard, Cached LAN IP & Async Policy Save

    @MainActor
    func testLocalInstrumentModelFailsFastOnHungDaemon() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sockPath = "/tmp/cpr6-h-\(UUID().uuidString.prefix(8)).sock"
        let server = HungSingleAcceptUdsServer(socketPath: sockPath, delayMs: 450)
        try server.start()
        defer { server.stop() }
        try await Task.sleep(nanoseconds: 30_000_000)

        let model = LocalInstrumentModel(
            policyStore: LocalPolicyStore(path: dir.appendingPathComponent("policy.json").path),
            grantStore: ClientGrantStore(path: dir.appendingPathComponent("grants.json").path),
            identityStore: RelayIdentityStore(path: dir.appendingPathComponent("identity.json").path),
            daemonClient: UdsDaemonControlClient(socketPath: sockPath, timeoutMs: 150)
        )

        let start = DispatchTime.now().uptimeNanoseconds
        await model.refreshFromHostAsync(deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF")
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0

        XCTAssertEqual(server.acceptedConnections, 1, "must fail fast after 1st UDS timeout instead of attempting all 4 RPCs")
        XCTAssertLessThan(elapsedMs, 420, "fail-fast should stay near 1x timeout (~150ms), not 4x (~600ms); got \(elapsedMs)ms")
        XCTAssertFalse(model.isDaemonReachable)
    }

    @MainActor
    func testLocalInstrumentModelCachesLANIPAndEmitsZeroOnUnchangedPolls() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sockPath = "/tmp/cpr6-d-\(UUID().uuidString.prefix(8)).sock"
        let policyPath = dir.appendingPathComponent("policy.json").path
        let idPath = dir.appendingPathComponent("identity.json").path
        let grantPath = dir.appendingPathComponent("grants.json").path
        let statePath = dir.appendingPathComponent("daemon.state.json").path

        let policyStore = LocalPolicyStore(path: policyPath)
        try policyStore.save(LocalPolicy(bonjourEnabled: true, defaultLeaseMinutes: 150, autoLockOnLeaseExpiry: false))
        let idStore = RelayIdentityStore(path: idPath)
        _ = try idStore.loadOrCreate(identityId: "MAC_0123456789ABCDEF0123456789ABCDEF")
        try #"{"connectionState":"connected","updatedAt":1735480000000,"lastRttMs":18}"#.write(
            toFile: statePath,
            atomically: true,
            encoding: .utf8
        )

        let server = UdsDaemonControlServer(socketPath: sockPath)
        try server.start { req in
            switch req.action {
            case .localPolicyGet:
                return DaemonControlResponse(ok: true, localPolicy: policyStore.load(), localControlPort: 18787)
            case .grantList:
                return DaemonControlResponse(ok: true, clientGrants: [])
            case .pairingPendingList:
                return DaemonControlResponse(ok: true, pairingCode: "123 456", pendingPairingRequests: [], localControlPort: 18787)
            case .workSessionStatus:
                return DaemonControlResponse(
                    ok: true,
                    commandResult: CommandExecutionResult(success: true, message: "ok", data: ["no_sleep_active": "true", "continuous": "true"]),
                    workSessionRemainingSeconds: 0
                )
            default:
                return DaemonControlResponse(ok: true)
            }
        }
        defer { server.stop() }
        try await Task.sleep(nanoseconds: 30_000_000)

        let lanLock = NSLock()
        var lanCalls = 0
        var lanIP = "192.168.1.42"
        let model = LocalInstrumentModel(
            policyStore: policyStore,
            grantStore: ClientGrantStore(path: grantPath),
            identityStore: idStore,
            daemonClient: UdsDaemonControlClient(socketPath: sockPath, timeoutMs: 1000),
            daemonStatePath: statePath,
            lanAddressProvider: {
                lanLock.withLock {
                    lanCalls += 1
                    return lanIP
                }
            }
        )

        await model.refreshFromHostAsync(deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF")
        let callsAfterFirstRefresh = lanLock.withLock { lanCalls }
        XCTAssertEqual(callsAfterFirstRefresh, 1)

        // Repeated pairingQRPayload calls must hit cached LAN IP without invoking provider again.
        for _ in 0..<25 {
            let qr = model.pairingQRPayload(deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF", relayURL: "https://relay.example.org")
            XCTAssertTrue(qr.contains("192.168.1.42"))
        }
        XCTAssertEqual(lanLock.withLock { lanCalls }, callsAfterFirstRefresh)

        // Unchanged polls must emit 0 objectWillChange.
        var emitCount = 0
        let cancellable = model.objectWillChange.sink { _ in emitCount += 1 }
        defer { cancellable.cancel() }

        for _ in 0..<10 {
            await model.refreshFromHostAsync(deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF")
        }
        XCTAssertEqual(emitCount, 0, "unchanged LocalInstrumentModel polls must emit 0 objectWillChange")

        // When LAN IP actually changes on background refresh, cache updates and emits change.
        lanLock.withLock { lanIP = "10.0.0.99" }
        await model.refreshFromHostAsync(deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF")
        XCTAssertGreaterThan(emitCount, 0)
        XCTAssertTrue(model.pairingQRPayload(deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF", relayURL: "").contains("10.0.0.99"))
    }

    @MainActor
    func testPersistLocalPolicyInBackgroundWritesOffMainThread() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let policyStore = LocalPolicyStore(path: dir.appendingPathComponent("bg-policy.json").path)
        let model = LocalInstrumentModel(policyStore: policyStore)
        model.bonjourEnabled = false
        model.autoLockOnLeaseExpiry = true
        model.leaseFraction = 1.0
        model.persistLocalPolicyInBackground()

        var persisted = false
        for _ in 0..<60 {
            let loaded = policyStore.load()
            if loaded.bonjourEnabled == false && loaded.autoLockOnLeaseExpiry == true && loaded.defaultLeaseMinutes == 240 {
                persisted = true
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(persisted, "background policy save should persist updated LocalPolicy")
    }

    // MARK: - 5. BarkClient Timeout Propagation

    func testBarkClientPropagatesDefaultAndCustomTimeoutInterval() async throws {
        final class TimeoutProbeProtocol: URLProtocol {
            static var lastTimeout: TimeInterval?
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                Self.lastTimeout = request.timeoutInterval
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data())
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [TimeoutProbeProtocol.self]
        let session = URLSession(configuration: cfg)

        let defaultClient = BarkClient(endpoint: URL(string: "https://api.day.app/key1")!, session: session)
        try await defaultClient.push(title: "t", body: "b")
        XCTAssertEqual(TimeoutProbeProtocol.lastTimeout, BarkClient.defaultTimeoutInterval)
        XCTAssertEqual(TimeoutProbeProtocol.lastTimeout, 8)

        let customClient = BarkClient(endpoint: URL(string: "https://api.day.app/key2")!, session: session, timeoutInterval: 2.5)
        try await customClient.push(title: "t", body: "b")
        XCTAssertEqual(TimeoutProbeProtocol.lastTimeout, 2.5)
    }

    // MARK: - 6. AppModel Visibility-Aware Polling & Diagnostic Equality Guard

    @MainActor
    func testAppModelVisibilityAwarePollingCadenceAndStartupDiagnosticGuard() {
        let appModel = AppModel()
        XCTAssertFalse(appModel.hasVisibleSurface)
        XCTAssertEqual(appModel.activePollIntervalNs, AppModel.hiddenPollInterval)

        appModel.registerVisibleSurface()
        XCTAssertTrue(appModel.hasVisibleSurface)
        XCTAssertEqual(appModel.activePollIntervalNs, AppModel.visiblePollInterval)

        // Nested surface (e.g. ControlCenter + MenuBar both visible)
        appModel.registerVisibleSurface()
        appModel.unregisterVisibleSurface()
        XCTAssertTrue(appModel.hasVisibleSurface)
        XCTAssertEqual(appModel.activePollIntervalNs, AppModel.visiblePollInterval)

        // Last surface closes -> hidden 30s cadence
        appModel.unregisterVisibleSurface()
        XCTAssertFalse(appModel.hasVisibleSurface)
        XCTAssertEqual(appModel.activePollIntervalNs, AppModel.hiddenPollInterval)

        // Extra unregister clamps safely at 0
        appModel.unregisterVisibleSurface()
        XCTAssertFalse(appModel.hasVisibleSurface)

        // Startup diagnostic equality guard
        appModel.setStartupDiagnostic(message: "check failed")
        var emitCount = 0
        let cancellable = appModel.objectWillChange.sink { _ in emitCount += 1 }
        defer { cancellable.cancel() }

        appModel.setStartupDiagnostic(message: "check failed")
        XCTAssertEqual(emitCount, 0)

        appModel.setStartupDiagnostic(message: nil)
        XCTAssertEqual(emitCount, 1)

        appModel.setStartupDiagnostic(message: nil)
        XCTAssertEqual(emitCount, 1)
    }

    // MARK: - Helpers

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cicada-pr6-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

private final class HungSingleAcceptUdsServer {
    private let socketPath: String
    private let delayMs: UInt32
    private let queue = DispatchQueue(label: "test.hung.uds")
    private let clientQueue = DispatchQueue(label: "test.hung.uds.client", attributes: .concurrent)
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var running = false
    private var acceptedCount = 0

    var acceptedConnections: Int {
        lock.withLock { acceptedCount }
    }

    init(socketPath: String, delayMs: UInt32) {
        self.socketPath = socketPath
        self.delayMs = delayMs
    }

    func start() throws {
        _ = unlink(socketPath)
        let sock = socket(AF_UNIX, SOCK_STREAM, 0)
        guard sock >= 0 else { throw NSError(domain: "uds", code: Int(errno)) }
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
                bind(sock, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else { close(sock); throw NSError(domain: "uds.bind", code: Int(errno)) }
        guard listen(sock, 8) == 0 else { close(sock); throw NSError(domain: "uds.listen", code: Int(errno)) }

        lock.withLock {
            fd = sock
            running = true
        }
        queue.async { [weak self] in
            while let self {
                let (isRun, lfd) = self.lock.withLock { (self.running, self.fd) }
                guard isRun, lfd >= 0 else { break }
                let cfd = accept(lfd, nil, nil)
                if cfd < 0 { continue }
                self.lock.withLock { self.acceptedCount += 1 }
                self.clientQueue.async {
                    defer { close(cfd) }
                    var buf = [UInt8](repeating: 0, count: 1024)
                    _ = recv(cfd, &buf, buf.count, 0)
                    usleep(self.delayMs * 1000)
                }
            }
        }
    }

    func stop() {
        let cur = lock.withLock { () -> Int32 in
            running = false
            let c = fd
            fd = -1
            return c
        }
        if cur >= 0 {
            _ = shutdown(cur, SHUT_RDWR)
            close(cur)
        }
        _ = unlink(socketPath)
    }
}
