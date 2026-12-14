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
}
