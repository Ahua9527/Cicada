import Foundation
import Network

/// 局域网 Bonjour (`_cicada._tcp`) 发现元数据。
///
/// 安全红线（见 `docs/architecture-mcp-relay.md`）：
/// - 仅广播最小发现标识（设备 ID、展示名、公钥指纹前缀、协议版本、强制鉴权标记）。
/// - 局域网发现永远不等于自动授权；任何控制请求仍需先完成短码/二维码配对与本机确认。
public struct BonjourAdvertisementMetadata: Equatable, Sendable {
    public static let serviceType = "_cicada._tcp"

    public let deviceId: String
    public let displayName: String
    public let publicKeyFingerprint: String
    public let protocolVersion: Int

    public init(
        deviceId: String,
        displayName: String,
        publicKeyFingerprint: String,
        protocolVersion: Int = 2
    ) {
        self.deviceId = deviceId
        self.displayName = displayName
        self.publicKeyFingerprint = publicKeyFingerprint
        self.protocolVersion = protocolVersion
    }

    public func makeTXTDictionary() -> [String: String] {
        let shortFingerprint = String(publicKeyFingerprint.prefix(16))
        return [
            "device_id": deviceId,
            "name": displayName,
            "fp": shortFingerprint,
            "v": String(protocolVersion),
            "auth": "required",
        ]
    }
}

public final class BonjourAdvertiser: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.cicada.bonjour.advertiser")
    private var listener: NWListener?
    private var currentMetadata: BonjourAdvertisementMetadata?

    public init() {}

    public var isAdvertising: Bool {
        lock.lock()
        defer { lock.unlock() }
        return listener != nil
    }

    public func start(metadata: BonjourAdvertisementMetadata, port: UInt16? = nil) throws {
        stop()

        let params = NWParameters.tcp
        params.includePeerToPeer = false
        let newListener: NWListener
        if let port, let nwPort = NWEndpoint.Port(rawValue: port) {
            newListener = try NWListener(using: params, on: nwPort)
        } else {
            newListener = try NWListener(using: params)
        }

        let txt = NWTXTRecord(metadata.makeTXTDictionary())
        newListener.service = NWListener.Service(
            name: metadata.displayName,
            type: BonjourAdvertisementMetadata.serviceType,
            txtRecord: txt
        )
        newListener.newConnectionHandler = { connection in
            // 局域网仅作传输发现与已授权客户端建连；未握手连接由上层协议层鉴权，此处不自动信任。
            connection.cancel()
        }

        lock.lock()
        listener = newListener
        currentMetadata = metadata
        lock.unlock()

        newListener.start(queue: queue)
    }

    public func stop() {
        lock.lock()
        let active = listener
        listener = nil
        currentMetadata = nil
        lock.unlock()
        active?.cancel()
    }

    public var activeMetadata: BonjourAdvertisementMetadata? {
        lock.lock()
        defer { lock.unlock() }
        return currentMetadata
    }
}
