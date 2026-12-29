import XCTest
@testable import CicadaCore

final class LoggerRedactionTests: XCTestCase {
    func testSensitiveDataKeysAreRedacted() {
        let line = Logger.formatLine(
            level: "INFO",
            scope: "Relay",
            message: "registration attempt",
            data: [
                "authorization": "Bearer super-secret-admin-token",
                "api_key": "raw-api-key",
                "x-agent-enrollment-code": "cicada_enroll_secret123",
                "nonce": "nonce-abc-123",
                "signature": "sig-base64-xyz",
                "tokenHash": "hash-deadbeef",
                "payload": "{\"name\":\"Safari\"}",
                "tokenPreview": "cicada_tk_ab...1234",
                "status": "200",
            ]
        )

        XCTAssertTrue(line.contains("authorization=[REDACTED]"), line)
        XCTAssertTrue(line.contains("api_key=[REDACTED]"), line)
        XCTAssertTrue(line.contains("x-agent-enrollment-code=[REDACTED]"), line)
        XCTAssertTrue(line.contains("nonce=[REDACTED]"), line)
        XCTAssertTrue(line.contains("signature=[REDACTED]"), line)
        XCTAssertTrue(line.contains("tokenHash=[REDACTED]"), line)
        XCTAssertTrue(line.contains("payload=[REDACTED]"), line)
        XCTAssertTrue(line.contains("tokenPreview=cicada_tk_ab...1234"), line)
        XCTAssertTrue(line.contains("status=200"), line)
        XCTAssertFalse(line.contains("super-secret-admin-token"), line)
        XCTAssertFalse(line.contains("raw-api-key"), line)
        XCTAssertFalse(line.contains("cicada_enroll_secret123"), line)
        XCTAssertFalse(line.contains("nonce-abc-123"), line)
        XCTAssertFalse(line.contains("sig-base64-xyz"), line)
        XCTAssertFalse(line.contains("hash-deadbeef"), line)
    }

    func testSensitivePatternsInMessagesAndArbitraryValuesAreRedacted() {
        let line = Logger.formatLine(
            level: "WARN",
            scope: "Relay",
            message: "failed wss://relay.example.com/relay/live-secret-999 with Bearer topsecret and cicada_tk_fulltoken123 and cicada_enroll_onetime456",
            data: [
                "url": "https://relay.example.com/relay/live-secret-888?foo=1",
                "route": "/relay/:liveSession",
            ]
        )

        XCTAssertFalse(line.contains("live-secret-999"), line)
        XCTAssertFalse(line.contains("live-secret-888"), line)
        XCTAssertFalse(line.contains("topsecret"), line)
        XCTAssertFalse(line.contains("fulltoken123"), line)
        XCTAssertFalse(line.contains("onetime456"), line)
        XCTAssertTrue(line.contains("/relay/:liveSession"), line)
        XCTAssertTrue(line.contains("Bearer [REDACTED]"), line)
        XCTAssertTrue(line.contains("cicada_tk_[REDACTED]"), line)
        XCTAssertTrue(line.contains("cicada_enroll_[REDACTED]"), line)
    }

    func testFastISO8601TimestampMatchesFoundationFormatter() {
        let formatter = ISO8601DateFormatter()
        let epochs: [time_t] = [0, 946_684_800, 1_704_067_200, 1_798_553_117, 2_000_000_000]
        for epoch in epochs {
            let expected = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(epoch)))
            let actual = Logger.fastISO8601Timestamp(epochSeconds: epoch)
            XCTAssertEqual(actual, expected, "Mismatch for epoch \(epoch)")
        }
    }

    func testRedactValueHandlesLong4KBMessagesWithAndWithoutSecrets() {
        let prefix = String(repeating: "status=ok battery=92% uptime=3d4h ", count: 120)
        XCTAssertEqual(Logger.redactValue(prefix), prefix)

        let withSecret = prefix + "Authorization: Bearer super_secret_4kb_tok /relay/live-abc123"
        let redacted = Logger.redactValue(withSecret)
        XCTAssertFalse(redacted.contains("super_secret_4kb_tok"))
        XCTAssertFalse(redacted.contains("live-abc123"))
        XCTAssertTrue(redacted.contains("Bearer [REDACTED]"))
        XCTAssertTrue(redacted.contains("/relay/:liveSession"))
    }

    func testFileLoggingRotatesAtMaxBytesAndPreservesRedaction() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-log-rot-\(UUID().uuidString)")
        defer {
            Logger.disableFileLogging()
            try? FileManager.default.removeItem(at: tempDir)
        }
        let logPath = tempDir.appendingPathComponent("daemon.log").path
        let backupPath = logPath + ".1"
        // enableFileLogging clamps min maxBytes to 64 KiB
        Logger.enableFileLogging(at: logPath, maxBytes: 64 * 1024)

        let payload = String(repeating: "x", count: 160)
        for i in 0 ..< 600 {
            Logger.info("RotationTest", "entry \(i) \(payload) Bearer secret_\(i)", data: ["token": "raw_\(i)", "idx": "\(i)"])
        }
        Logger.disableFileLogging()

        XCTAssertTrue(FileManager.default.fileExists(atPath: logPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupPath))

        let activeContent = try String(contentsOfFile: logPath, encoding: .utf8)
        let backupContent = try String(contentsOfFile: backupPath, encoding: .utf8)
        XCTAssertFalse(activeContent.contains("secret_"))
        XCTAssertFalse(activeContent.contains("raw_"))
        XCTAssertFalse(backupContent.contains("secret_"))
        XCTAssertTrue(activeContent.contains("Bearer [REDACTED]"))
        XCTAssertTrue(activeContent.contains("token=[REDACTED]"))

        let activeSize = (try FileManager.default.attributesOfItem(atPath: logPath)[.size] as? NSNumber)?.intValue ?? 0
        XCTAssertLessThan(activeSize, 96 * 1024, "Active log should stay bounded after rotation")
    }

    func testFileLoggingRecoversAfterExternalUnlink() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-log-unlink-\(UUID().uuidString)")
        defer {
            Logger.disableFileLogging()
            try? FileManager.default.removeItem(at: tempDir)
        }
        let logPath = tempDir.appendingPathComponent("daemon.log").path
        Logger.enableFileLogging(at: logPath, maxBytes: 2 * 1024 * 1024)

        Logger.info("UnlinkTest", "before unlink")
        XCTAssertTrue(FileManager.default.fileExists(atPath: logPath))

        try FileManager.default.removeItem(atPath: logPath)
        for i in 0 ..< 80 {
            Logger.info("UnlinkTest", "after unlink \(i)")
        }
        Logger.disableFileLogging()

        XCTAssertTrue(FileManager.default.fileExists(atPath: logPath))
        let content = try String(contentsOfFile: logPath, encoding: .utf8)
        XCTAssertTrue(content.contains("after unlink 79"))
    }
}
