import XCTest
@testable import CicadaCore
@testable import CicadaRelayClient

final class RelayURLBuilderTests: XCTestCase {
    func testBuildAgentWebSocketURLFromHttps() {
        let config = CicadaConfig(
            relayURL: "https://relay.example.com",
            deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF",
            autoConnect: true,
            showNotifications: true,
            enableAutoReconnect: true,
            reconnectInterval: 5000,
            maxReconnectAttempts: 10,
            heartbeatInterval: 30000,
            connectionTimeout: 10000
        )

        let url = RelayURLBuilder.buildAgentWebSocketURL(config: config, liveSessionId: "live-session-1")
        XCTAssertEqual(
            url?.absoluteString,
            "wss://relay.example.com/relay/live-session-1"
        )
    }

    func testBuildAgentWebSocketRequestDoesNotSetRelayRole() throws {
        let config = CicadaConfig(
            relayURL: "https://relay.example.com",
            deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF",
            autoConnect: true,
            showNotifications: true,
            enableAutoReconnect: true,
            reconnectInterval: 5000,
            maxReconnectAttempts: 10,
            heartbeatInterval: 30000,
            connectionTimeout: 10000
        )
        let identity = RelayIdentity.generate(identityId: config.deviceId)

        let request = try XCTUnwrap(
            RelayURLBuilder.buildAgentWebSocketRequest(
                config: config,
                liveSessionId: "live-session-1",
                identity: identity
            )
        )

        XCTAssertNil(request.value(forHTTPHeaderField: "x-role"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-device-id"), config.deviceId)
        XCTAssertEqual(
            request.value(forHTTPHeaderField: "x-agent-identity-public-key"),
            identity.signingPublicKeyBase64
        )
        XCTAssertNotNil(request.value(forHTTPHeaderField: "x-agent-registration-timestamp"))
        XCTAssertNotNil(request.value(forHTTPHeaderField: "x-agent-registration-nonce"))
        XCTAssertNotNil(request.value(forHTTPHeaderField: "x-agent-registration-signature"))
        XCTAssertNil(request.url?.query)
    }

    func testBuildAgentWebSocketRequestFailsClosedWhenSigningFails() {
        enum StubError: Error { case signFailed }
        let config = CicadaConfig(
            relayURL: "https://relay.example.com",
            deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF",
            autoConnect: true,
            showNotifications: true,
            enableAutoReconnect: true,
            reconnectInterval: 5000,
            maxReconnectAttempts: 10,
            heartbeatInterval: 30000,
            connectionTimeout: 10000
        )
        let identity = RelayIdentity.generate(identityId: config.deviceId)

        let failedRequest = RelayURLBuilder.buildAgentWebSocketRequest(
            config: config,
            liveSessionId: "live-session-1",
            identity: identity,
            signer: { _ in throw StubError.signFailed }
        )
        XCTAssertNil(failedRequest)

        let emptySigRequest = RelayURLBuilder.buildAgentWebSocketRequest(
            config: config,
            liveSessionId: "live-session-1",
            identity: identity,
            signer: { _ in "" }
        )
        XCTAssertNil(emptySigRequest)
    }

    func testBuildAgentWebSocketRequestRejectsHeaderControlBytes() {
        let identity = RelayIdentity.generate(identityId: "MAC_0123456789ABCDEF0123456789ABCDEF")
        for badDeviceId in [
            "MAC_0123456789ABCDEF0123456789AB\r\nX-Injected: 1",
            "MAC_0123456789ABCDEF0123456789AB\n",
            "MAC_0123456789ABCDEF0123456789AB\0",
        ] {
            let config = CicadaConfig(
                relayURL: "https://relay.example.com",
                deviceId: badDeviceId,
                autoConnect: true,
                showNotifications: true,
                enableAutoReconnect: true,
                reconnectInterval: 5000,
                maxReconnectAttempts: 10,
                heartbeatInterval: 30000,
                connectionTimeout: 10000
            )
            XCTAssertNil(
                RelayURLBuilder.buildAgentWebSocketRequest(
                    config: config,
                    liveSessionId: "live-session-1",
                    identity: identity
                )
            )
        }
    }

    func testBuildAgentWebSocketRequestTrimsEnrollmentCodeAndSignsV2() throws {
        let config = CicadaConfig(
            relayURL: "https://relay.example.com",
            deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF",
            autoConnect: true,
            showNotifications: true,
            enableAutoReconnect: true,
            reconnectInterval: 5000,
            maxReconnectAttempts: 10,
            heartbeatInterval: 30000,
            connectionTimeout: 10000
        )
        let identity = RelayIdentity.generate(identityId: config.deviceId)

        let request = try XCTUnwrap(
            RelayURLBuilder.buildAgentWebSocketRequest(
                config: config,
                liveSessionId: "live-session-v2",
                identity: identity,
                enrollmentCode: "  cicada_enroll_testcode123 \n"
            )
        )

        XCTAssertEqual(
            request.value(forHTTPHeaderField: "x-agent-enrollment-code"),
            "cicada_enroll_testcode123"
        )
        let timestamp = try XCTUnwrap(request.value(forHTTPHeaderField: "x-agent-registration-timestamp").flatMap(Int64.init))
        let nonce = try XCTUnwrap(request.value(forHTTPHeaderField: "x-agent-registration-nonce"))
        let signature = try XCTUnwrap(request.value(forHTTPHeaderField: "x-agent-registration-signature"))
        let expectedTranscript = RelayTranscript.agentRegistration(
            deviceId: config.deviceId,
            sessionId: "live-session-v2",
            agentIdentityPublicKey: identity.signingPublicKeyBase64,
            timestamp: timestamp,
            nonce: nonce,
            enrollmentCode: "cicada_enroll_testcode123"
        )
        XCTAssertTrue(
            RelayIdentity.verifySignature(
                publicKeyBase64: identity.signingPublicKeyBase64,
                message: expectedTranscript,
                signatureBase64: signature
            )
        )

        // Blank enrollment code falls back to v1 without setting header.
        let blankRequest = try XCTUnwrap(
            RelayURLBuilder.buildAgentWebSocketRequest(
                config: config,
                liveSessionId: "live-session-v1",
                identity: identity,
                enrollmentCode: "   \n  "
            )
        )
        XCTAssertNil(blankRequest.value(forHTTPHeaderField: "x-agent-enrollment-code"))

        // Embedded control bytes in enrollment code are rejected.
        XCTAssertNil(
            RelayURLBuilder.buildAgentWebSocketRequest(
                config: config,
                liveSessionId: "live-session-bad",
                identity: identity,
                enrollmentCode: "cicada_enroll_abc\r\nX-Evil: 1"
            )
        )
    }
}
