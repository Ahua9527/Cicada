import Foundation
import CicadaCore

public enum RelayURLBuilder {
    public static func buildAgentWebSocketURL(config: CicadaConfig, liveSessionId: String) -> URL? {
        buildRelayURL(relayURL: config.relayURL, target: liveSessionId)
    }

    public static func buildAgentWebSocketRequest(
        config: CicadaConfig,
        liveSessionId: String,
        identity: RelayIdentity,
        enrollmentCode: String? = nil,
        pairedClient: ClientGrant? = nil,
        displayName: String? = nil
    ) -> URLRequest? {
        buildAgentWebSocketRequest(
            config: config,
            liveSessionId: liveSessionId,
            identity: identity,
            enrollmentCode: enrollmentCode,
            pairedClient: pairedClient,
            displayName: displayName,
            signer: { try identity.signBase64($0) }
        )
    }

    static func buildAgentWebSocketRequest(
        config: CicadaConfig,
        liveSessionId: String,
        identity: RelayIdentity,
        enrollmentCode: String? = nil,
        pairedClient: ClientGrant? = nil,
        displayName: String? = nil,
        signer: (Data) throws -> String
    ) -> URLRequest? {
        let trimmedEnrollmentCode = enrollmentCode?.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeEnrollmentCode = (trimmedEnrollmentCode?.isEmpty == false) ? trimmedEnrollmentCode : nil

        guard !containsForbiddenHeaderControlBytes(config.deviceId),
              !containsForbiddenHeaderControlBytes(identity.signingPublicKeyBase64),
              activeEnrollmentCode.map({ !containsForbiddenHeaderControlBytes($0) }) ?? true,
              let url = buildAgentWebSocketURL(config: config, liveSessionId: liveSessionId) else {
            return nil
        }
        let timestamp = Int64(Date().timeIntervalSince1970 * 1000)
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let transcript = RelayTranscript.agentRegistration(
            deviceId: config.deviceId,
            sessionId: liveSessionId,
            agentIdentityPublicKey: identity.signingPublicKeyBase64,
            timestamp: timestamp,
            nonce: nonce,
            enrollmentCode: activeEnrollmentCode
        )
        guard let signature = try? signer(transcript),
              !signature.isEmpty,
              !containsForbiddenHeaderControlBytes(signature) else {
            return nil
        }
        var request = URLRequest(url: url)
        request.setValue(config.deviceId, forHTTPHeaderField: "x-device-id")
        if let rawName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawName.isEmpty,
           let encodedName = rawName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           !containsForbiddenHeaderControlBytes(encodedName)
        {
            request.setValue(encodedName, forHTTPHeaderField: "x-device-name")
        }
        request.setValue(identity.signingPublicKeyBase64, forHTTPHeaderField: "x-agent-identity-public-key")
        if let activeEnrollmentCode {
            request.setValue(activeEnrollmentCode, forHTTPHeaderField: "x-agent-enrollment-code")
        } else if let grant = pairedClient, grant.deviceId == config.deviceId, grant.active,
                  grant.clientId != nil, !containsForbiddenHeaderControlBytes(grant.grantId) {
            let approval = RelayTranscript.pairingApproval(
                registrationSignature: signature, grantId: grant.grantId, expiresAt: grant.expiresAt
            )
            guard let proof = try? signer(approval), !proof.isEmpty,
                  !containsForbiddenHeaderControlBytes(proof) else { return nil }
            request.setValue("\(grant.grantId).\(grant.expiresAt).\(proof)", forHTTPHeaderField: "x-agent-pairing")
        }
        request.setValue(String(timestamp), forHTTPHeaderField: "x-agent-registration-timestamp")
        request.setValue(nonce, forHTTPHeaderField: "x-agent-registration-nonce")
        request.setValue(signature, forHTTPHeaderField: "x-agent-registration-signature")
        return request
    }

    private static func containsForbiddenHeaderControlBytes(_ value: String) -> Bool {
        value.utf8.contains { $0 < 0x20 || $0 == 0x7F }
    }

    private static func buildRelayURL(relayURL: String, target: String) -> URL? {
        guard var components = URLComponents(string: relayURL) else {
            return nil
        }

        switch components.scheme {
        case "https":
            components.scheme = "wss"
        case "http":
            components.scheme = "ws"
        case "wss", "ws":
            break
        default:
            return nil
        }

        let basePath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let encodedTarget = target.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? target
        components.path = basePath.isEmpty ? "/relay/\(encodedTarget)" : "/\(basePath)/relay/\(encodedTarget)"
        components.queryItems = nil

        return components.url
    }
}
