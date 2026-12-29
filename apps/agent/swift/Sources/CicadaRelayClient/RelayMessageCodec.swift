import Foundation
import CicadaCore

struct ControlRelayCommand: Equatable {
    let requestId: String
    let grantId: String
    let command: String
    let params: [String: String]
}

struct GrantUpdateAcknowledgement: Equatable {
    let accepted: Bool
    let code: String
}

enum RelayIncomingMessage: Equatable {
    case pong
    case grantUpdateAck(GrantUpdateAcknowledgement)
    case controlCommand(ControlRelayCommand)
    case ignored
}

enum RelayMessageCodec {
    /// Single-pass incoming WebSocket frame decoder: parses UTF-8 JSON at most once per frame,
    /// with a zero-allocation fast path for Cloudflare DO's static `{"type":"pong"}` auto-response.
    static func decodeIncoming(_ raw: String) -> RelayIncomingMessage {
        if raw == #"{"type":"pong"}"# {
            return .pong
        }
        guard let object = jsonObject(raw) else {
            if raw.contains("\"type\":\"pong\"") || raw.contains("\"type\": \"pong\"") {
                return .pong
            }
            if raw.contains("\"type\":\"grant_update_ack\"") || raw.contains("\"type\": \"grant_update_ack\"") {
                return .grantUpdateAck(GrantUpdateAcknowledgement(accepted: true, code: "unknown"))
            }
            return .ignored
        }
        guard let type = object["type"] as? String else {
            return .ignored
        }
        switch type {
        case "pong":
            return .pong
        case "grant_update_ack":
            return .grantUpdateAck(GrantUpdateAcknowledgement(
                accepted: object["ok"] as? Bool != false,
                code: object["code"] as? String ?? "unknown"
            ))
        case "control_command":
            guard let data = object["data"] as? [String: Any] else {
                return .ignored
            }
            return .controlCommand(ControlRelayCommand(
                requestId: data["requestId"] as? String ?? object["id"] as? String ?? "",
                grantId: data["grantId"] as? String ?? "",
                command: data["command"] as? String ?? "",
                params: (data["params"] as? [String: Any])?.compactMapValues { value in
                    switch value {
                    case let string as String:
                        return string
                    case let number as NSNumber:
                        return number.stringValue
                    case let bool as Bool:
                        return bool ? "true" : "false"
                    default:
                        return nil
                    }
                } ?? [:]
            ))
        default:
            return .ignored
        }
    }

    static func isPong(_ raw: String) -> Bool {
        if case .pong = decodeIncoming(raw) {
            return true
        }
        return false
    }

    static func grantUpdateAcknowledgement(
        _ raw: String
    ) -> GrantUpdateAcknowledgement? {
        if case let .grantUpdateAck(ack) = decodeIncoming(raw) {
            return ack
        }
        return nil
    }

    static func controlCommand(_ raw: String) -> ControlRelayCommand? {
        if case let .controlCommand(cmd) = decodeIncoming(raw) {
            return cmd
        }
        return nil
    }

    static func controlResult(
        requestId: String,
        command: String,
        ok: Bool,
        success: Bool,
        message: String,
        data: [String: String]? = nil,
        code: String? = nil,
        error: String? = nil,
        sentAt: Int64
    ) -> String? {
        var result: [String: Any] = [
            "requestId": requestId,
            "command": command,
            "ok": ok,
            "success": success,
            "message": message,
        ]
        if let data { result["data"] = data }
        if let code { result["code"] = code }
        if let error { result["error"] = error }

        return serialize([
            "type": "control_result",
            "id": requestId,
            "from": "agent",
            "sent_at": sentAt,
            "data": result,
        ])
    }

    static func grantUpdate(
        state: String,
        grant: ClientGrant,
        sentAt: Int64
    ) -> String? {
        var grantObject: [String: Any] = [
            "grantId": grant.grantId,
            "deviceId": grant.deviceId,
            "name": grant.name,
            "tokenHash": grant.tokenHash,
            "tokenPreview": grant.tokenPreview,
            "allowedCommands": grant.allowedCommands,
            "expiresAt": grant.expiresAt,
            "createdAt": grant.createdAt,
            "updatedAt": grant.updatedAt,
        ]
        if let revokedAt = grant.revokedAt { grantObject["revokedAt"] = revokedAt }

        return serialize([
            "type": "grant_update",
            "from": "agent",
            "sent_at": sentAt,
            "data": [
                "state": state,
                "grant": grantObject,
            ],
        ])
    }

    /// 静态心跳载荷，与 Cloudflare DO `setWebSocketAutoResponse` 精确匹配，实现零唤醒真休眠。
    static let staticHeartbeatPing = #"{"type":"ping"}"#

    static func ping(timestamp: Int64) -> String? {
        serialize([
            "type": "ping",
            "timestamp": String(timestamp),
        ])
    }

    private static func jsonObject(_ raw: String) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
    }

    private static func serialize(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
