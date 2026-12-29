import Darwin
import Foundation
import XCTest
@testable import CicadaCore
@testable import CicadaIPC

final class SentinelIPCPerformanceTests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDown() {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        super.tearDown()
    }

    private func makeTempDir() throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cipc-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    func testSentinelControlClientReadsResponseLargerThan8KB() throws {
        let dir = try makeTempDir()
        let path = dir.appendingPathComponent("sentinel-large.sock").path
        let largeMessage = String(repeating: "X", count: 24_576)
        let payload = try JSONEncoder().encode(
            SentinelControlResponse(
                ok: true,
                message: largeMessage,
                status: SentinelStatusSnapshot(
                    state: "Running",
                    activityHint: String(repeating: "H", count: 4_096),
                    recordingEnabled: true,
                    sleepHoldActive: true,
                    sleepHoldSessionId: "session-large"
                )
            )
        ) + Data([0x0A])

        let server = try MockUnixServer(path: path) { cfd in
            var buf = [UInt8](repeating: 0, count: 1024)
            if recv(cfd, &buf, buf.count, 0) > 0 {
                sendAllBytes(cfd, payload)
            }
        }
        defer { server.stop() }

        let client = UdsSentinelControlClient(socketPath: path, timeoutMs: 1000, autoStart: false)
        let response = try client.status()
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.message.count, 24_576)
        XCTAssertEqual(response.status?.activityHint.count, 4_096)
    }

    func testSentinelControlClientReadsSplitWriteResponse() throws {
        let dir = try makeTempDir()
        let path = dir.appendingPathComponent("sentinel-split.sock").path
        let payload = try JSONEncoder().encode(
            SentinelControlResponse(
                ok: true,
                message: "split-ok",
                status: SentinelStatusSnapshot(
                    state: "Running",
                    activityHint: "ok",
                    recordingEnabled: false,
                    sleepHoldActive: false,
                    sleepHoldSessionId: ""
                )
            )
        ) + Data([0x0A])

        let server = try MockUnixServer(path: path) { cfd in
            var buf = [UInt8](repeating: 0, count: 1024)
            if recv(cfd, &buf, buf.count, 0) > 0 {
                let p1 = payload.count / 3
                let p2 = (payload.count * 2) / 3
                sendAllBytes(cfd, payload[0 ..< p1])
                usleep(5_000)
                sendAllBytes(cfd, payload[p1 ..< p2])
                usleep(5_000)
                sendAllBytes(cfd, payload[p2 ..< payload.count])
            }
        }
        defer { server.stop() }

        let client = UdsSentinelControlClient(socketPath: path, timeoutMs: 1000, autoStart: false)
        let response = try client.status()
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.message, "split-ok")
        XCTAssertEqual(response.status?.state, "Running")
    }

    func testUdsNotifierReadsLargeAndSplitWriteResponse() throws {
        let dir = try makeTempDir()
        let path = dir.appendingPathComponent("notifier-large.sock").path
        let largeError = String(repeating: "E", count: 12_288)
        let payload = try JSONEncoder().encode(
            NotifyResponse(ok: false, code: "LARGE_SPLIT", error: largeError)
        ) + Data([0x0A])

        let server = try MockUnixServer(path: path) { cfd in
            var buf = [UInt8](repeating: 0, count: 2048)
            if recv(cfd, &buf, buf.count, 0) > 0 {
                let mid = payload.count / 2
                sendAllBytes(cfd, payload[0 ..< mid])
                usleep(5_000)
                sendAllBytes(cfd, payload[mid ..< payload.count])
            }
        }
        defer { server.stop() }

        let notifier = UdsNotifier(socketPath: path, timeoutMs: 1000, autoStart: false)
        let resp = notifier.notifyQuick(source: "test", level: .warning, title: "Large")
        XCTAssertFalse(resp.ok)
        XCTAssertEqual(resp.code, "LARGE_SPLIT")
        XCTAssertEqual(resp.error?.count, 12_288)
    }

    func testUdsNotifierNotifyQuickAsyncIsNonBlockingTripsCircuitBreakerAndRecovers() throws {
        let dir = try makeTempDir()
        let path = dir.appendingPathComponent("notifier-hung.sock").path
        let modeLock = NSLock()
        var hangServer = true
        var receivedRequests = 0

        let server = try MockUnixServer(path: path) { cfd in
            var buf = [UInt8](repeating: 0, count: 2048)
            if recv(cfd, &buf, buf.count, 0) > 0 {
                let shouldHang = modeLock.withLock {
                    receivedRequests += 1
                    return hangServer
                }
                if shouldHang {
                    usleep(600_000)
                } else {
                    sendAllBytes(cfd, Data("{\"ok\":true}\n".utf8))
                }
            }
        }
        defer { server.stop() }

        let clockLock = NSLock()
        var now: TimeInterval = 50.0
        let notifier = UdsNotifier(
            socketPath: path,
            timeoutMs: 100,
            autoStart: false,
            circuitBreakerCooldown: 5.0,
            maxPendingAsync: 2,
            monotonicClock: { clockLock.withLock { now } }
        )

        let firstDone = expectation(description: "first async notify timed out")
        let queueFullDone = expectation(description: "overflow dropped cleanly")
        var firstResponse: NotifyResponse?
        var overflowResponse: NotifyResponse?

        let t0 = DispatchTime.now().uptimeNanoseconds
        notifier.notifyQuickAsync(source: "test", level: .info, title: "One") { resp in
            firstResponse = resp
            firstDone.fulfill()
        }
        notifier.notifyQuickAsync(source: "test", level: .info, title: "Two")
        notifier.notifyQuickAsync(source: "test", level: .info, title: "Three") { resp in
            overflowResponse = resp
            queueFullDone.fulfill()
        }
        let callerElapsedMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
        XCTAssertLessThan(callerElapsedMs, 30.0, "notifyQuickAsync 不应阻塞调用线程")

        wait(for: [firstDone, queueFullDone], timeout: 2.0)
        notifier.flushAsyncQueueForTesting()
        XCTAssertEqual(firstResponse?.ok, false)
        XCTAssertEqual(overflowResponse?.code, "QUEUE_FULL")

        // 熔断开启后，新请求直接短路，不再连接卡死 socket
        let countBeforeCooldown = modeLock.withLock { receivedRequests }
        let circuitOpenDone = expectation(description: "circuit open fast fail")
        var circuitOpenResp: NotifyResponse?
        notifier.notifyQuickAsync(source: "test", level: .info, title: "DuringCooldown") { resp in
            circuitOpenResp = resp
            circuitOpenDone.fulfill()
        }
        wait(for: [circuitOpenDone], timeout: 1.0)
        XCTAssertEqual(circuitOpenResp?.error, "notifier circuit open")
        XCTAssertEqual(modeLock.withLock { receivedRequests }, countBeforeCooldown)

        // 冷却结束且服务端恢复后自动恢复投递
        modeLock.withLock { hangServer = false }
        clockLock.withLock { now = 56.0 }
        let recoveredDone = expectation(description: "recovered after cooldown")
        var recoveredResp: NotifyResponse?
        notifier.notifyQuickAsync(source: "test", level: .success, title: "Recovered") { resp in
            recoveredResp = resp
            recoveredDone.fulfill()
        }
        wait(for: [recoveredDone], timeout: 1.5)
        XCTAssertEqual(recoveredResp?.ok, true)
    }

    func testSentinelAppManagerWaitForSocketReadyCheckFirstKqueueWakeupAndTimeout() throws {
        let dir = try makeTempDir()
        let manager = SentinelAppManager()

        // 1. Check-first：socket 已就绪时零休眠立即返回
        let readyPath = dir.appendingPathComponent("already-ready.sock").path
        let readyServer = try MockUnixServer(path: readyPath) { _ in }
        defer { readyServer.stop() }

        let c0 = DispatchTime.now().uptimeNanoseconds
        XCTAssertTrue(manager.waitForSocketReady(path: readyPath, timeoutMs: 1000))
        let checkFirstMs = Double(DispatchTime.now().uptimeNanoseconds - c0) / 1_000_000.0
        XCTAssertLessThan(checkFirstMs, 25.0)

        // 2. kqueue(EVFILT_VNODE) 快速唤醒：15ms 后创建监听 socket，远快于旧 100ms 休眠地板
        let delayedPath = dir.appendingPathComponent("delayed-ready.sock").path
        var delayedServer: MockUnixServer?
        defer { delayedServer?.stop() }
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(15)) {
            delayedServer = try? MockUnixServer(path: delayedPath) { _ in }
        }

        let k0 = DispatchTime.now().uptimeNanoseconds
        XCTAssertTrue(manager.waitForSocketReady(path: delayedPath, timeoutMs: 1000))
        let kqueueMs = Double(DispatchTime.now().uptimeNanoseconds - k0) / 1_000_000.0
        XCTAssertLessThan(kqueueMs, 80.0, "kqueue 唤醒应明显快于旧 100ms 盲等，实测 \(kqueueMs)ms")

        // 3. 超时边界：永不出现时严格受 timeoutMs 约束
        let missingPath = dir.appendingPathComponent("never-appears.sock").path
        let m0 = DispatchTime.now().uptimeNanoseconds
        XCTAssertFalse(manager.waitForSocketReady(path: missingPath, timeoutMs: 80))
        let timeoutMs = Double(DispatchTime.now().uptimeNanoseconds - m0) / 1_000_000.0
        XCTAssertGreaterThanOrEqual(timeoutMs, 65.0)
        XCTAssertLessThan(timeoutMs, 300.0)

        // 4. isSocketReady 非阻塞保护：满 backlog 未 accept 的卡死监听不应阻塞或误判
        let hungPath = dir.appendingPathComponent("full-backlog.sock").path
        let unaccepted = try MockUnixServer(path: hungPath, backlog: 1, acceptLoop: false) { _ in }
        defer { unaccepted.stop() }
        var fillers: [Int32] = []
        defer { fillers.forEach { close($0) } }
        for _ in 0 ..< 4 {
            let f = socket(AF_UNIX, SOCK_STREAM, 0)
            if f >= 0 {
                let fl = fcntl(f, F_GETFL, 0)
                _ = fcntl(f, F_SETFL, fl | O_NONBLOCK)
                var addr = sockaddr_un()
                addr.sun_family = sa_family_t(AF_UNIX)
                withUnsafeMutableBytes(of: &addr.sun_path) { buf in
                    buf.initializeMemory(as: CChar.self, repeating: 0)
                    _ = hungPath.withCString { strncpy(buf.baseAddress!.assumingMemoryBound(to: CChar.self), $0, buf.count - 1) }
                }
                let rc = withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        connect(f, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                    }
                }
                if rc == 0 {
                    fillers.append(f)
                } else {
                    close(f)
                    break
                }
            }
        }
        let p0 = DispatchTime.now().uptimeNanoseconds
        let readyOnHung = manager.isSocketReady(hungPath, timeoutMs: 50)
        let probeMs = Double(DispatchTime.now().uptimeNanoseconds - p0) / 1_000_000.0
        XCTAssertFalse(readyOnHung)
        XCTAssertLessThan(probeMs, 120.0)
    }

    func testUdsLineFramingRejectsOversizedPayload() throws {
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer {
            close(fds[0])
            close(fds[1])
        }
        let oversized = Data(repeating: 0x41, count: 2048) + Data([0x0A])
        DispatchQueue.global().async {
            sendAllBytes(fds[1], oversized)
        }
        XCTAssertThrowsError(try UdsLineFraming.readLine(fd: fds[0], timeoutMs: 500, maxBytes: 512)) { error in
            guard case UdsLineFraming.ReadError.payloadTooLarge = error else {
                XCTFail("expected payloadTooLarge, got \(error)")
                return
            }
        }
    }
}

private func sendAllBytes(_ fd: Int32, _ data: Data) {
    data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var sent = 0
        while sent < data.count {
            let n = Darwin.send(fd, base.advanced(by: sent), data.count - sent, 0)
            if n > 0 {
                sent += n
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }
    }
}

private final class MockUnixServer {
    private let fd: Int32
    private let path: String
    private let lock = NSLock()
    private var running = true
    private let clientQueue = DispatchQueue(label: "com.cicada.test.mock-unix-server", attributes: .concurrent)

    init(path: String, backlog: Int32 = 16, acceptLoop: Bool = true, handler: @escaping (Int32) -> Void) throws {
        self.path = path
        _ = unlink(path)
        let sfd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard sfd >= 0 else { throw POSIXError(.EIO) }
        fd = sfd

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard path.utf8.count < maxLen else {
            close(sfd)
            throw DaemonControlError.socketPathTooLong
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.initializeMemory(as: CChar.self, repeating: 0)
            _ = path.withCString { strncpy(buf.baseAddress!.assumingMemoryBound(to: CChar.self), $0, maxLen - 1) }
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(sfd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, Darwin.listen(sfd, backlog) == 0 else {
            close(sfd)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        if acceptLoop {
            DispatchQueue.global().async { [weak self] in
                while let self {
                    let keepRunning = self.lock.withLock { self.running }
                    if !keepRunning { break }
                    let cfd = Darwin.accept(self.fd, nil, nil)
                    if cfd < 0 { break }
                    var noSigPipe: Int32 = 1
                    _ = setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
                    self.clientQueue.async {
                        defer { close(cfd) }
                        handler(cfd)
                    }
                }
            }
        }
    }

    func stop() {
        lock.withLock { running = false }
        _ = shutdown(fd, SHUT_RDWR)
        close(fd)
        _ = unlink(path)
    }
}
