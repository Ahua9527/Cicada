import Foundation
import Network

/// 基于 Apple Network.framework (`NWBrowser`) 的局域网 `_cicada._tcp` 发现器。
///
/// 安全红线（见 `docs/architecture-mcp-relay.md`）：
/// - 仅解析并记录局域网发现元数据（`device_id`、`name`、`fp`、`v`、`auth=required`）。
/// - 发现结果绝不自动创建授权、绝不直接加入可控制设备列表。
public final class BonjourDeviceBrowser: @unchecked Sendable {
    public static let serviceType = "_cicada._tcp"

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.cicada.ios.bonjour.browser")
    private let pairingManager: PairingManager
    private var browser: NWBrowser?
    private var onDevicesChanged: (@Sendable ([BonjourDiscoveredDevice]) -> Void)?

    public init(
        pairingManager: PairingManager,
        onDevicesChanged: (@Sendable ([BonjourDiscoveredDevice]) -> Void)? = nil
    ) {
        self.pairingManager = pairingManager
        self.onDevicesChanged = onDevicesChanged
    }

    deinit {
        stop()
    }

    public var isScanning: Bool {
        lock.withLock { browser != nil }
    }

    public func start() {
        stop()
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(type: Self.serviceType, domain: "local.")
        let params = NWParameters.tcp
        params.includePeerToPeer = false
        let newBrowser = NWBrowser(for: descriptor, using: params)
        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            self?.handleBrowseResults(results)
        }
        newBrowser.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                self?.stop()
            }
        }
        lock.withLock {
            browser = newBrowser
        }
        newBrowser.start(queue: queue)
    }

    public func stop() {
        let active: NWBrowser? = lock.withLock {
            let current = browser
            browser = nil
            return current
        }
        active?.cancel()
    }

    private func handleBrowseResults(_ results: Set<NWBrowser.Result>) {
        var activeDeviceIds = Set<String>()
        for result in results {
            guard case let .bonjour(txtRecord) = result.metadata else { continue }
            var dict: [String: String] = [:]
            for key in ["device_id", "name", "fp", "v", "auth", "port", "host"] {
                if let entry = txtRecord.getEntry(for: key), case let .string(val) = entry {
                    dict[key] = val
                }
            }
            let host: String
            if let advertisedHost = dict["host"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !advertisedHost.isEmpty
            {
                host = advertisedHost
            } else {
                switch result.endpoint {
                case let .service(name, _, domain, _):
                    let sanitized = name.replacingOccurrences(of: " ", with: "-")
                    host = "\(sanitized).\(domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")))"
                default:
                    host = "cicada-mac.local"
                }
            }
            let port = Int(dict["port"] ?? "") ?? 8787
            guard let endpoint = URL(string: "http://\(host):\(port)"),
                  let discovered = Self.parseTXTRecord(dict, endpoint: endpoint)
            else {
                continue
            }
            activeDeviceIds.insert(discovered.deviceId)
            pairingManager.recordDiscoveredDevice(discovered)
        }
        // 移除已下线或停止广播的幽灵设备，保持附近电脑列表与真实局域网一致。
        for existing in pairingManager.discoveredDevices where !activeDeviceIds.contains(existing.deviceId) {
            pairingManager.removeDiscoveredDevice(deviceId: existing.deviceId)
        }
        onDevicesChanged?(pairingManager.discoveredDevices)
    }

    /// 纯解析函数：验证发现 TXT 记录必须包含合法 `device_id`、`fp` 及 `auth=required`。
    public static func parseTXTRecord(
        _ txt: [String: String],
        endpoint: URL
    ) -> BonjourDiscoveredDevice? {
        guard txt["auth"] == "required",
              let deviceId = txt["device_id"],
              deviceId.range(of: #"^MAC_[A-Fa-f0-9]{32}$"#, options: .regularExpression) != nil,
              let fp = txt["fp"], fp.count >= 8
        else {
            return nil
        }
        let name = (txt["name"]?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "Mac"
        let version = Int(txt["v"] ?? "2") ?? 2
        return BonjourDiscoveredDevice(
            deviceId: deviceId,
            displayName: name,
            publicKeyFingerprint: fp,
            lanEndpoint: endpoint,
            protocolVersion: version
        )
    }
}
