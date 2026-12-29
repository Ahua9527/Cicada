import CicadaCore
import CryptoKit
import Darwin
import Foundation
import Network
import XCTest
@testable import CicadaSystem

final class LocalControlServerTransportTests: XCTestCase {
    // MARK: - Incremental Framing Buffer Tests

    func testHTTPConnectionBufferHandlesByteSplitSeparatorAndFragmented60KiBBody() throws {
        let body = Data(String(repeating: "x", count: 60_000).utf8)
        let headerText = "POST /v1/local/command?foo=bar HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: \(body.count)\r\nConnection: keep-alive\r\n\r\n"
        var wire = Data(headerText.utf8)
        wire.append(body)

        let buffer = LocalControlServer.HTTPConnectionBuffer()
        var extracted: (LocalControlHTTPRequest, Bool)?
        var offset = 0
        // Feed in 7-byte chunks so "\r\n\r\n" and body boundaries split awkwardly across chunks.
        while offset < wire.count {
            let end = min(wire.count, offset + 7)
            let chunk = wire.subdata(in: offset ..< end)
            offset = end
            switch buffer.append(chunk) {
            case .needMoreData:
                XCTAssertNil(extracted)
            case let .complete(req, keepAlive):
                extracted = (req, keepAlive)
            case .payloadTooLarge, .malformed:
                XCTFail("Unexpected framing error at offset \(offset)")
            }
        }

        let (req, keepAlive) = try XCTUnwrap(extracted)
        XCTAssertEqual(req.method, "POST")
        XCTAssertEqual(req.path, "/v1/local/command")
        XCTAssertEqual(req.query["foo"], "bar")
        XCTAssertEqual(req.body, body)
        XCTAssertTrue(keepAlive)
        XCTAssertTrue(buffer.isEmpty)
    }

    func testHTTPConnectionBufferRejectsOversizedContentLengthImmediatelyOnHeaders() {
        let headers = Data("POST /v1/local/command HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 131072\r\n\r\n".utf8)
        let buffer = LocalControlServer.HTTPConnectionBuffer()
        if case .payloadTooLarge = buffer.append(headers) {
            // Expected immediate rejection before reading any body bytes.
        } else {
            XCTFail("Expected immediate .payloadTooLarge on oversized Content-Length header")
        }
    }

    func testHTTPConnectionBufferExtractsPipelinedRequestsAndHonorsConnectionClose() throws {
        let req1 = "GET /v1/local/health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
        let req2 = "GET /v1/local/health HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n"
        let combined = Data((req1 + req2).utf8)

        let buffer = LocalControlServer.HTTPConnectionBuffer()
        guard case let .complete(first, keepAlive1) = buffer.append(combined) else {
            return XCTFail("Expected first pipelined request")
        }
        XCTAssertEqual(first.path, "/v1/local/health")
        XCTAssertTrue(keepAlive1)
        XCTAssertTrue(buffer.hasBufferedBytes)

        guard case let .complete(second, keepAlive2) = buffer.tryExtractRequest() else {
            return XCTFail("Expected second pipelined request")
        }
        XCTAssertEqual(second.path, "/v1/local/health")
        XCTAssertFalse(keepAlive2)
        XCTAssertTrue(buffer.isEmpty)
    }

    func testSHA256HexLUTMatchesCryptoKitHexEncoding() {
        let payloads = [
            Data(),
            Data("hello cicada".utf8),
            Data((0 ..< 256).map { UInt8($0) }),
        ]
        for payload in payloads {
            let expected = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(LocalControlServer.sha256Hex(payload), expected)
        }
    }

    func testPeerClassificationAndPerIPAdmissionCap() {
        let v4Loop = LocalControlServer.classifyPeer(endpoint: .hostPort(host: .ipv4(.loopback), port: 50000))
        XCTAssertTrue(v4Loop.isLoopback)

        let v6Loop = LocalControlServer.classifyPeer(endpoint: .hostPort(host: .ipv6(.loopback), port: 50000))
        XCTAssertTrue(v6Loop.isLoopback)

        let lanAddr = IPv4Address("192.168.1.42")!
        let lanPeer = LocalControlServer.classifyPeer(endpoint: .hostPort(host: .ipv4(lanAddr), port: 50000))
        XCTAssertFalse(lanPeer.isLoopback)

        // Single non-loopback peer is capped at 24 while total capacity (128) leaves headroom for other peers.
        XCTAssertTrue(LocalControlServer.shouldAdmitConnection(totalActive: 23, peerActive: 23, isLoopback: false))
        XCTAssertFalse(LocalControlServer.shouldAdmitConnection(totalActive: 24, peerActive: 24, isLoopback: false))
        XCTAssertTrue(LocalControlServer.shouldAdmitConnection(totalActive: 24, peerActive: 0, isLoopback: false))
        XCTAssertFalse(LocalControlServer.shouldAdmitConnection(totalActive: 128, peerActive: 0, isLoopback: false))

        // Loopback allows local bursts (e.g. 64 concurrent health checks) up to 96.
        XCTAssertTrue(LocalControlServer.shouldAdmitConnection(totalActive: 64, peerActive: 64, isLoopback: true))
    }

    // MARK: - Live Loopback TCP Integration Tests

    func testKeepAliveServesMultipleRequestsOnSingleSocketAndConnectionCloseCloses() throws {
        let (server, port, cleanup) = try startTestServer()
        defer { cleanup() }
        server.keepAliveIdleTimeout = 2.0

        let fd = try XCTUnwrap(connectTCP(port: port))
        defer { close(fd) }

        let keepAliveReq = Data("GET /v1/local/health HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: keep-alive\r\n\r\n".utf8)
        var leftover = Data()
        for _ in 0 ..< 15 {
            XCTAssertTrue(sendAll(fd: fd, data: keepAliveReq))
            let resp = try XCTUnwrap(readHTTPResponse(fd: fd, leftover: &leftover))
            XCTAssertEqual(resp.status, 200)
            XCTAssertEqual(resp.headers["connection"], "keep-alive")
        }

        // Send a final request with Connection: close and confirm server closes socket.
        let closeReq = Data("GET /v1/local/health HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n".utf8)
        XCTAssertTrue(sendAll(fd: fd, data: closeReq))
        let lastResp = try XCTUnwrap(readHTTPResponse(fd: fd, leftover: &leftover))
        XCTAssertEqual(lastResp.status, 200)
        XCTAssertEqual(lastResp.headers["connection"], "close")

        var probe: UInt8 = 0
        let eof = Darwin.recv(fd, &probe, 1, 0)
        XCTAssertEqual(eof, 0, "Server must close socket after Connection: close response")
    }

    func testSlowlorisSocketsAreReclaimedByHeaderTimeoutAndNeverBlockLegitimateClients() throws {
        let (server, port, cleanup) = try startTestServer()
        defer { cleanup() }
        server.headerReadTimeout = 0.25

        // Open 32 Slowloris sockets that send 1 byte and stall.
        var slowFds: [Int32] = []
        let oneByte = Data("G".utf8)
        for _ in 0 ..< 32 {
            let fd = try XCTUnwrap(connectTCP(port: port))
            XCTAssertTrue(sendAll(fd: fd, data: oneByte))
            slowFds.append(fd)
        }
        defer { slowFds.forEach { close($0) } }

        usleep(50_000)

        // Client #33 must still succeed immediately with 200 OK.
        let client33 = try XCTUnwrap(connectTCP(port: port))
        defer { close(client33) }
        let req = Data("GET /v1/local/health HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n".utf8)
        XCTAssertTrue(sendAll(fd: client33, data: req))
        var leftover = Data()
        let resp33 = try XCTUnwrap(readHTTPResponse(fd: client33, leftover: &leftover))
        XCTAssertEqual(resp33.status, 200)

        // Wait past headerReadTimeout (0.25s) and verify Slowloris connections are forcefully evicted.
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline && server.activeConnectionCount > 0 {
            usleep(25_000)
        }
        XCTAssertEqual(server.activeConnectionCount, 0, "All Slowloris slots must be reclaimed after headerReadTimeout")
    }

    func testLongPollPairingWakesImmediatelyOnApproveAndRejectAndPreservesLegacyWaitZero() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-lp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let grantStore = ClientGrantStore(path: tempDir.appendingPathComponent("grants.json").path)
        let (server, port, cleanup) = try startTestServer(grantStore: grantStore)
        defer { cleanup() }

        let challenge = server.pairingCoordinator.createChallenge(ttlSeconds: 180)
        let pairBody = try JSONSerialization.data(withJSONObject: [
            "client_id": "ios-lp-1",
            "client_name": "iPhone LongPoll",
            "pairing_code": challenge.displayCode,
        ])
        let submit = server.handleHTTPRequest(LocalControlHTTPRequest(method: "POST", path: "/v1/local/pair", body: pairBody))
        XCTAssertEqual(submit.status, 202)
        let reqId = try XCTUnwrap((JSONSerialization.jsonObject(with: submit.body) as? [String: Any])?["pairing_request_id"] as? String)

        // 1. Legacy wait_ms=0 (omitted) returns immediate 202 pending_confirmation.
        do {
            let fd = try XCTUnwrap(connectTCP(port: port))
            defer { close(fd) }
            let raw = Data("GET /v1/local/pair/status?request_id=\(reqId) HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\nX-Pairing-Code: \(challenge.displayCode)\r\n\r\n".utf8)
            XCTAssertTrue(sendAll(fd: fd, data: raw))
            var leftover = Data()
            let resp = try XCTUnwrap(readHTTPResponse(fd: fd, leftover: &leftover))
            XCTAssertEqual(resp.status, 202)
        }

        // 2. Short wait_ms=120 times out cleanly with 202 pending_confirmation.
        do {
            let fd = try XCTUnwrap(connectTCP(port: port))
            defer { close(fd) }
            let raw = Data("GET /v1/local/pair/status?request_id=\(reqId)&wait_ms=120 HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\nX-Pairing-Code: \(challenge.displayCode)\r\n\r\n".utf8)
            let start = Date()
            XCTAssertTrue(sendAll(fd: fd, data: raw))
            var leftover = Data()
            let resp = try XCTUnwrap(readHTTPResponse(fd: fd, leftover: &leftover))
            let elapsed = Date().timeIntervalSince(start)
            XCTAssertEqual(resp.status, 202)
            XCTAssertGreaterThanOrEqual(elapsed, 0.08)
            XCTAssertLessThan(elapsed, 1.0)
        }

        // 3. Long-poll wait_ms=5000 wakes immediately (~1ms) upon approve().
        do {
            let fd = try XCTUnwrap(connectTCP(port: port, timeoutMs: 4000))
            defer { close(fd) }
            let raw = Data("GET /v1/local/pair/status?request_id=\(reqId)&wait_ms=5000 HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\nX-Pairing-Code: \(challenge.displayCode)\r\n\r\n".utf8)
            let approveTimeLock = NSLock()
            var approvedAt = Date.distantFuture

            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(80)) {
                approveTimeLock.withLock { approvedAt = Date() }
                _ = server.pairingCoordinator.approve(requestId: reqId) { pending in
                    try grantStore.create(
                        deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF",
                        name: pending.clientName,
                        commands: ["ping", "status"],
                        ttlMs: 60_000
                    )
                }
            }

            XCTAssertTrue(sendAll(fd: fd, data: raw))
            var leftover = Data()
            let resp = try XCTUnwrap(readHTTPResponse(fd: fd, leftover: &leftover))
            let wakeDelay = Date().timeIntervalSince(approveTimeLock.withLock { approvedAt })
            XCTAssertEqual(resp.status, 200)
            XCTAssertLessThan(wakeDelay, 0.25, "Long-poll must wake immediately on approval instead of 1s polling")
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: resp.body) as? [String: Any])
            XCTAssertEqual(json["status"] as? String, "approved")
            XCTAssertNotNil(json["token"] as? String)
        }

        // 4. Long-poll also wakes immediately with 403 on reject(), and respects waiter cap + cancel.
        let challenge2 = server.pairingCoordinator.createChallenge(ttlSeconds: 180)
        let req2 = try server.pairingCoordinator.submitPairingRequest(
            clientId: "ios-lp-2",
            clientName: "iPhone Reject",
            pairingCode: challenge2.displayCode,
            clientFingerprint: "fp-2"
        ).get()

        let rejectExp = expectation(description: "long-poll wakes on reject")
        server.pairingCoordinator.pollOrWait(
            requestId: req2.requestId,
            pairingCode: challenge2.displayCode,
            waitMs: 5_000
        ) { decision in
            XCTAssertEqual(decision, .rejected)
            rejectExp.fulfill()
        }
        XCTAssertEqual(server.pairingCoordinator.activeLongPollWaiterCount, 1)
        XCTAssertTrue(server.pairingCoordinator.reject(requestId: req2.requestId))
        wait(for: [rejectExp], timeout: 1.0)
        XCTAssertEqual(server.pairingCoordinator.activeLongPollWaiterCount, 0)

        // 5. Waiter cap (16) and cancellation cleanly free waiter slots.
        let challenge3 = server.pairingCoordinator.createChallenge(ttlSeconds: 180)
        let req3 = try server.pairingCoordinator.submitPairingRequest(
            clientId: "ios-lp-3",
            clientName: "iPhone Cap",
            pairingCode: challenge3.displayCode,
            clientFingerprint: "fp-3"
        ).get()
        var cancels: [@Sendable () -> Void] = []
        for _ in 0 ..< LocalPairingCoordinator.maxConcurrentLongPollWaiters {
            let cancel = server.pairingCoordinator.pollOrWait(
                requestId: req3.requestId,
                pairingCode: challenge3.displayCode,
                waitMs: 10_000
            ) { _ in }
            cancels.append(cancel)
        }
        XCTAssertEqual(server.pairingCoordinator.activeLongPollWaiterCount, LocalPairingCoordinator.maxConcurrentLongPollWaiters)

        // 17th waiter returns immediate .pending without exceeding cap.
        let capExp = expectation(description: "17th waiter immediate pending")
        server.pairingCoordinator.pollOrWait(
            requestId: req3.requestId,
            pairingCode: challenge3.displayCode,
            waitMs: 10_000
        ) { decision in
            XCTAssertEqual(decision, .pending)
            capExp.fulfill()
        }
        wait(for: [capExp], timeout: 0.5)

        cancels.forEach { $0() }
        XCTAssertEqual(server.pairingCoordinator.activeLongPollWaiterCount, 0)
    }

    // MARK: - SleepHoldControlClient Fail-Fast vs ENOENT Fallback

    func testSleepHoldControlClientFailsFastOnHungPrimaryWithoutWaitingForSecondary() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-sh-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let hungPrimary = dir.appendingPathComponent("primary.sock").path
        let hungSecondary = dir.appendingPathComponent("secondary.sock").path
        let stop1 = try startHungUnixSocket(path: hungPrimary)
        let stop2 = try startHungUnixSocket(path: hungSecondary)
        defer { stop1(); stop2() }

        let client = SleepHoldControlClient(socketPaths: [hungPrimary, hungSecondary], timeoutMs: 250)
        let started = Date()
        XCTAssertThrowsError(try client.ping()) { error in
            XCTAssertEqual(String(describing: error), "sleephold timeout")
        }
        let elapsed = Date().timeIntervalSince(started)
        // Must fail after ~1x timeout (250ms), never ~2x timeout (500ms).
        XCTAssertGreaterThanOrEqual(elapsed, 0.20)
        XCTAssertLessThan(elapsed, 0.42, "Client must not fall through to secondary socket after ETIMEDOUT")
    }

    func testSleepHoldControlClientFallsBackToSecondaryOnENOENT() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-sh-fb-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let missingPrimary = dir.appendingPathComponent("missing.sock").path
        let liveSecondary = dir.appendingPathComponent("live.sock").path
        let stopLive = try startPongUnixSocket(path: liveSecondary)
        defer { stopLive() }

        let client = SleepHoldControlClient(socketPaths: [missingPrimary, liveSecondary], timeoutMs: 500)
        let resp = try client.ping()
        XCTAssertTrue(resp.ok)
        XCTAssertEqual(resp.message, "pong")
    }

    // MARK: - Helpers

    private func startTestServer(
        grantStore: ClientGrantStore? = nil
    ) throws -> (LocalControlServer, UInt16, () -> Void) {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-srv-\(UUID().uuidString)")
        let store = grantStore ?? ClientGrantStore(path: tempDir.appendingPathComponent("grants.json").path)
        let meta = BonjourAdvertisementMetadata(
            deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF",
            displayName: "Test Mac",
            publicKeyFingerprint: "abcdef0123456789fedcba9876543210"
        )
        let server = LocalControlServer(
            metadata: meta,
            grantStore: store,
            commandExecutor: { cmd, _ in CommandExecutionResult(success: true, message: "ok:\(cmd)") }
        )
        try server.start(advertiseBonjour: false, port: nil)
        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline && server.listeningPort == nil {
            usleep(5_000)
        }
        let port = try XCTUnwrap(server.listeningPort)
        return (server, port, {
            server.stop()
            try? FileManager.default.removeItem(at: tempDir)
        })
    }

    private func connectTCP(port: UInt16, timeoutMs: Int = 2000) -> Int32? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: timeoutMs / 1000, tv_usec: Int32((timeoutMs % 1000) * 1000))
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    private func sendAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var offset = 0
            while offset < data.count {
                let n = Darwin.send(fd, base.advanced(by: offset), data.count - offset, 0)
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
    }

    private struct RawHTTPResponse {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    private func readHTTPResponse(fd: Int32, leftover: inout Data) -> RawHTTPResponse? {
        let sep = Data("\r\n\r\n".utf8)
        var buf = [UInt8](repeating: 0, count: 8192)
        var sepRange: Range<Data.Index>?
        while true {
            if let r = leftover.range(of: sep) {
                sepRange = r
                break
            }
            let n = Darwin.recv(fd, &buf, buf.count, 0)
            if n <= 0 { return nil }
            leftover.append(contentsOf: buf.prefix(n))
        }
        guard let sepRange else { return nil }
        let head = String(decoding: leftover[..<sepRange.lowerBound], as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let parts = first.split(separator: " ")
        guard parts.count >= 2, let status = Int(parts[1]) else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }
        let contentLen = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = sepRange.upperBound
        while leftover.count - bodyStart < contentLen {
            let n = Darwin.recv(fd, &buf, buf.count, 0)
            if n <= 0 { return nil }
            leftover.append(contentsOf: buf.prefix(n))
        }
        let bodyEnd = bodyStart + contentLen
        let body = Data(leftover[bodyStart ..< bodyEnd])
        leftover = bodyEnd < leftover.count ? Data(leftover[bodyEnd...]) : Data()
        return RawHTTPResponse(status: status, headers: headers, body: body)
    }

    private func startHungUnixSocket(path: String) throws -> () -> Void {
        let listenFd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listenFd, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        _ = path.withCString { src in
            withUnsafeMutableBytes(of: &addr.sun_path) { buf in
                strncpy(buf.baseAddress!.assumingMemoryBound(to: CChar.self), src, buf.count - 1)
            }
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenFd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(listen(listenFd, 8), 0)

        let lock = NSLock()
        var running = true
        var accepted: [Int32] = []
        Thread.detachNewThread {
            while lock.withLock({ running }) {
                let c = accept(listenFd, nil, nil)
                if c >= 0 {
                    lock.withLock { accepted.append(c) }
                }
            }
        }
        return {
            lock.withLock { running = false }
            close(listenFd)
            for c in lock.withLock({ accepted }) { close(c) }
            unlink(path)
        }
    }

    private func startPongUnixSocket(path: String) throws -> () -> Void {
        let listenFd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listenFd, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        _ = path.withCString { src in
            withUnsafeMutableBytes(of: &addr.sun_path) { buf in
                strncpy(buf.baseAddress!.assumingMemoryBound(to: CChar.self), src, buf.count - 1)
            }
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenFd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(listen(listenFd, 8), 0)

        let lock = NSLock()
        var running = true
        Thread.detachNewThread {
            while lock.withLock({ running }) {
                let c = accept(listenFd, nil, nil)
                guard c >= 0 else { continue }
                var reqBuf = [UInt8](repeating: 0, count: 1024)
                _ = recv(c, &reqBuf, reqBuf.count, 0)
                let reply = Data(#"{"ok":true,"message":"pong"}"#.utf8) + Data([0x0A])
                reply.withUnsafeBytes { _ = Darwin.send(c, $0.baseAddress, reply.count, 0) }
                close(c)
            }
        }
        return {
            lock.withLock { running = false }
            close(listenFd)
            unlink(path)
        }
    }
}
