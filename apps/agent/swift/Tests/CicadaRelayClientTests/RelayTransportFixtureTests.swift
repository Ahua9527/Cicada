import Foundation
import XCTest
import CicadaCore
@testable import CicadaRelayClient

final class RelayTransportFixtureTests: XCTestCase {
    func testParsesSharedControlCommand() throws {
        let raw = try loadFixture("control_command")
        let fixture = try jsonObject(raw)
        XCTAssertEqual(Set(fixture.keys), ["type", "id", "sent_at", "data"])
        XCTAssertEqual(fixture["type"] as? String, "control_command")
        XCTAssertEqual(fixture["id"] as? String, "fixture-request-1")
        XCTAssertNotNil(fixture["sent_at"] as? Int64)
        let data = try XCTUnwrap(fixture["data"] as? [String: Any])
        XCTAssertEqual(Set(data.keys), ["requestId", "grantId", "command", "params"])
        XCTAssertEqual(data["requestId"] as? String, fixture["id"] as? String)
        XCTAssertEqual(
            RelayMessageCodec.controlCommand(raw),
            ControlRelayCommand(
                requestId: "fixture-request-1",
                grantId: "fixture-grant-1",
                command: "ping",
                params: ["value": "fixture-input"]
            )
        )
    }

    func testParsesSharedGrantUpdateAcknowledgement() throws {
        let raw = try loadFixture("grant_update_ack")
        let fixture = try jsonObject(raw)
        XCTAssertEqual(Set(fixture.keys), ["type", "ok", "grantId", "state", "sent_at"])
        XCTAssertEqual(fixture["type"] as? String, "grant_update_ack")
        XCTAssertEqual(fixture["ok"] as? Bool, true)
        XCTAssertEqual(fixture["grantId"] as? String, "fixture-grant-1")
        XCTAssertEqual(fixture["state"] as? String, "active")
        XCTAssertNotNil(fixture["sent_at"] as? Int64)
        XCTAssertEqual(
            RelayMessageCodec.grantUpdateAcknowledgement(raw),
            GrantUpdateAcknowledgement(accepted: true, code: "unknown")
        )
    }

    func testEmitsSharedControlResultSuccess() throws {
        let raw = try XCTUnwrap(RelayMessageCodec.controlResult(
            requestId: "fixture-request-1",
            command: "ping",
            ok: true,
            success: true,
            message: "pong",
            data: ["value": "ready"],
            sentAt: 1_704_067_200_000
        ))
        try assertMessage(raw, matchesFixture: "control_result_success")
    }

    func testEmitsSharedControlResultFailure() throws {
        let raw = try XCTUnwrap(RelayMessageCodec.controlResult(
            requestId: "fixture-request-1",
            command: "ping",
            ok: false,
            success: false,
            message: "Command denied",
            data: ["reason": "not_allowed"],
            code: "command_not_allowed",
            error: "Client grant does not allow this command.",
            sentAt: 1_704_067_200_000
        ))
        try assertMessage(raw, matchesFixture: "control_result_failure")
    }

    func testEmitsSharedGrantUpdate() throws {
        let grant = ClientGrant(
            grantId: "fixture-grant-1",
            deviceId: "MAC_1234567890ABCDEF1234567890ABCDEF",
            name: "Fixture Client",
            tokenHash: "FAKE_TOKEN_HASH_FOR_TESTS_ONLY",
            tokenPreview: "FAKE_TOKEN_PREVIEW",
            allowedCommands: ["ping", "status"],
            expiresAt: 1_706_659_200_000,
            createdAt: 1_704_067_200_000,
            updatedAt: 1_704_067_200_000
        )
        let raw = try XCTUnwrap(RelayMessageCodec.grantUpdate(
            state: "active", grant: grant, sentAt: 1_704_067_200_000
        ))
        try assertMessage(raw, matchesFixture: "grant_update")
    }

    func testMatchesSharedAgentEnrollmentV2FixtureAndSignature() throws {
        let raw = try loadFixture("agent_enrollment")
        let fixture = try jsonObject(raw)
        let headers = try XCTUnwrap(fixture["headers"] as? [String: String])
        let transcriptBlock = try XCTUnwrap(fixture["transcript"] as? [String: Any])
        let expectedBase64 = try XCTUnwrap(transcriptBlock["base64"] as? String)
        let path = try XCTUnwrap(fixture["path"] as? String)
        let sessionId = try XCTUnwrap(path.split(separator: "/").last.map(String.init))

        let deviceId = try XCTUnwrap(headers["x-device-id"])
        let publicKey = try XCTUnwrap(headers["x-agent-identity-public-key"])
        let enrollmentCode = try XCTUnwrap(headers["x-agent-enrollment-code"])
        let timestamp = try XCTUnwrap(headers["x-agent-registration-timestamp"].flatMap(Int64.init))
        let nonce = try XCTUnwrap(headers["x-agent-registration-nonce"])
        let signature = try XCTUnwrap(headers["x-agent-registration-signature"])

        // Verify both exact code and whitespace-padded code produce the exact v2 fixture transcript.
        let transcript = RelayTranscript.agentRegistration(
            deviceId: deviceId,
            sessionId: sessionId,
            agentIdentityPublicKey: publicKey,
            timestamp: timestamp,
            nonce: nonce,
            enrollmentCode: "  \(enrollmentCode)\n"
        )
        XCTAssertEqual(transcript.base64EncodedString(), expectedBase64)
        XCTAssertTrue(
            RelayIdentity.verifySignature(
                publicKeyBase64: publicKey,
                message: transcript,
                signatureBase64: signature
            )
        )
    }

    private func assertMessage(
        _ raw: String,
        matchesFixture name: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let actual = try jsonObject(raw)
        let expected = try jsonObject(loadFixture(name))
        // Full JSON equality also rejects renamed or extra keys, including nested objects.
        XCTAssertEqual(actual as NSDictionary, expected as NSDictionary, file: file, line: line)
    }

    private func jsonObject(_ raw: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
    }

    private func loadFixture(_ name: String) throws -> String {
        var directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let relativePath = "packages/shared/protocol/fixtures/\(name).json"
        while directory.path != "/" {
            let candidate = directory.appendingPathComponent(relativePath)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return try String(contentsOf: candidate, encoding: .utf8)
            }
            directory.deleteLastPathComponent()
        }
        XCTFail("Missing shared transport fixture: \(name)")
        throw CocoaError(.fileNoSuchFile)
    }
}
