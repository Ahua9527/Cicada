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

enum RelayMessageCodec {
    static func isPong(_ raw: String) -> Bool {
        guard let object = jsonObject(raw), let type = object["type"] as? String else {
            return raw.contains("\"type\":\"pong\"") || raw.contains("\"type\": \"pong\"")
        }
        return type == "pong"
    }

    static func grantUpdateAcknowledgement(
        _ raw: String
    ) -> GrantUpdateAcknowledgement? {
        guard let object = jsonObject(raw), let type = object["type"] as? String else {
            let recognized = raw.contains("\"type\":\"grant_update_ack\"")
                || raw.contains("\"type\": \"grant_update_ack\"")
            return recognized
                ? GrantUpdateAcknowledgement(accepted: true, code: "unknown")
                : nil
        }
        guard type == "grant_update_ack" else { return nil }
        return GrantUpdateAcknowledgement(
            accepted: object["ok"] as? Bool != false,
            code: object["code"] as? String ?? "unknown"
        )
    }

    static func controlCommand(_ raw: String) -> ControlRelayCommand? {
        guard let object = jsonObject(raw),
              object["type"] as? String == "control_command",
              let data = object["data"] as? [String: Any] else {
            return nil
        }
        return ControlRelayCommand(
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
        )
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
        guard let data = raw.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func serialize(_ object: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
