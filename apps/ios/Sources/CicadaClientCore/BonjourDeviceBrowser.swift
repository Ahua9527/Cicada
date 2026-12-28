import Foundation
import Network

/// 基于 Apple Network.framework (`NWBrowser`) 的局域网 `_cicada._tcp` 发现器。
///
/// 安全红线（见 `docs/architecture-mcp-relay.md`）：
/// - 仅解析并记录局域网发现元数据（`device_id`、`name`、`fp`、`v`、`auth=required`）。
/// - 发现结果绝不自动创建授权、绝不直接加入可控制设备列表。
public final class BonjourDeviceBrowser: @unchecked Sendable {
    public static let serviceType = "_cicada._tcp"

    public enum BrowseState: Equatable, Sendable {
        case idle
        case scanning
        case permissionDenied
        case failed(String)
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.cicada.ios.bonjour.browser")
    private let pairingManager: PairingManager
    private var browser: NWBrowser?
    private var state: BrowseState = .idle
    private var onDevicesChanged: (@Sendable ([BonjourDiscoveredDevice]) -> Void)?
    private var onStateChanged: (@Sendable (BrowseState) -> Void)?

    public init(
        pairingManager: PairingManager,
        onStateChanged: (@Sendable (BrowseState) -> Void)? = nil,
        onDevicesChanged: (@Sendable ([BonjourDiscoveredDevice]) -> Void)? = nil
    ) {
        self.pairingManager = pairingManager
        self.onStateChanged = onStateChanged
        self.onDevicesChanged = onDevicesChanged
    }

    deinit {
        stop()
    }

    public var isScanning: Bool {
        lock.withLock { browser != nil }
    }

    public var currentState: BrowseState {
        lock.withLock { state }
    }

    private func updateState(_ next: BrowseState) {
        let changed: Bool = lock.withLock {
            guard state != next else { return false }
            state = next
            return true
        }
        if changed {
            onStateChanged?(next)
        }
    }

    private static func isLocalNetworkPermissionDenied(_ error: NWError) -> Bool {
        // kDNSServiceErr_PolicyDenied (-65570) / kDNSServiceErr_NoAuth (-65555)
        if case let .dns(code) = error, code == -65570 || code == -65555 {
            return true
        }
        if case let .posix(code) = error, code == .EPERM {
            return true
        }
        return false
    }

    public func start() {
        stop()
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(type: Self.serviceType, domain: "local.")
        let params = NWParameters.tcp
        params.includePeerToPeer = false
        let newBrowser = NWBrowser(for: descriptor, using: params)
        newBrowser.browseResultsChangedHandler = { [weak self, weak newBrowser] results, _ in
            guard let self, let newBrowser else { return }
            guard self.lock.withLock({ self.browser === newBrowser }) else { return }
            self.handleBrowseResults(results)
        }
        newBrowser.stateUpdateHandler = { [weak self, weak newBrowser] browserState in
            guard let self, let newBrowser else { return }
            guard self.lock.withLock({ self.browser === newBrowser }) else { return }
            switch browserState {
            case .ready:
                self.updateState(.scanning)
            case let .waiting(error):
                if Self.isLocalNetworkPermissionDenied(error) {
                    self.updateState(.permissionDenied)
                }
            case let .failed(error):
                if Self.isLocalNetworkPermissionDenied(error) {
                    self.updateState(.permissionDenied)
                } else {
                    self.updateState(.failed(error.localizedDescription))
                }
                self.stop(resetState: false)
            default:
                break
            }
        }
        lock.withLock {
            browser = newBrowser
            state = .scanning
        }
        onStateChanged?(.scanning)
        newBrowser.start(queue: queue)
    }

    public func stop() {
        stop(resetState: true)
    }

    private func stop(resetState: Bool) {
        let active: NWBrowser? = lock.withLock {
            let current = browser
            browser = nil
            if resetState {
                state = .idle
            }
            return current
        }
        active?.browseResultsChangedHandler = nil
        active?.stateUpdateHandler = nil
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
                    let sanitized = Self.sanitizeMDNSLabel(name)
                    let trimmedDomain = domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                    host = "\(sanitized).\(trimmedDomain.isEmpty ? "local" : trimmedDomain)"
                default:
                    host = "cicada-mac.local"
                }
            }
            let port = Int(dict["port"] ?? "") ?? 18787
            guard let endpoint = Self.makeEndpointURL(host: host, port: port),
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

    static func sanitizeMDNSLabel(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-"))
        var result = ""
        var previousDash = false
        for scalar in raw.unicodeScalars {
            if allowed.contains(scalar), scalar.isASCII {
                result.unicodeScalars.append(scalar)
                previousDash = (scalar == "-")
            } else if scalar == " " || scalar == "_" {
                if !result.isEmpty && !previousDash {
                    result.append("-")
                    previousDash = true
                }
            }
        }
        let trimmed = result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "cicada-mac" : trimmed
    }

    static func makeEndpointURL(host rawHost: String, port: Int) -> URL? {
        let trimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !trimmed.isEmpty, (1 ... 65535).contains(port) else { return nil }
        var components = URLComponents()
        components.scheme = "http"
        components.host = trimmed
        components.port = port
        if let url = components.url {
            return url
        }
        // 回退处理含 zone ID 或特殊字符的地址
        let bracketed = trimmed.contains(":") ? "[\(trimmed)]" : trimmed
        return URL(string: "http://\(bracketed):\(port)")
    }
}
