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

    private static let txtKeys = ["device_id", "name", "fp", "v", "auth", "port", "host"]

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.cicada.ios.bonjour.browser")
    private let pairingManager: PairingManager
    private var browser: NWBrowser?
    private var state: BrowseState = .idle
    private var lastEmittedDevices: [BonjourDiscoveredDevice]?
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
            lastEmittedDevices = nil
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
        var discoveredBatch: [BonjourDiscoveredDevice] = []
        discoveredBatch.reserveCapacity(results.count)
        for result in results {
            guard case let .bonjour(txtRecord) = result.metadata else { continue }
            var dict: [String: String] = Dictionary(minimumCapacity: Self.txtKeys.count)
            for key in Self.txtKeys {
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
            discoveredBatch.append(discovered)
        }
        applyDiscoveredDevices(discoveredBatch)
    }

    /// 原子同步批量发现结果，仅当排序后快照与上次通知不同时才触发 `onDevicesChanged`。
    @discardableResult
    func applyDiscoveredDevices(_ devices: [BonjourDiscoveredDevice]) -> Bool {
        let (_, snapshot) = pairingManager.replaceDiscoveredDevices(devices)
        let shouldEmit: Bool = lock.withLock {
            if let last = lastEmittedDevices, last == snapshot {
                return false
            }
            lastEmittedDevices = snapshot
            return true
        }
        if shouldEmit {
            onDevicesChanged?(snapshot)
        }
        return shouldEmit
    }

    /// 零分配 ASCII 校验：`^MAC_[A-Fa-f0-9]{32}$`。
    @inline(__always)
    static func isValidMacDeviceId(_ deviceId: String) -> Bool {
        let utf8 = deviceId.utf8
        guard utf8.count == 36 else { return false }
        var iterator = utf8.makeIterator()
        guard iterator.next() == 0x4D, // 'M'
              iterator.next() == 0x41, // 'A'
              iterator.next() == 0x43, // 'C'
              iterator.next() == 0x5F  // '_'
        else {
            return false
        }
        while let byte = iterator.next() {
            let isHex = (byte >= 0x30 && byte <= 0x39)
                || (byte >= 0x41 && byte <= 0x46)
                || (byte >= 0x61 && byte <= 0x66)
            if !isHex {
                return false
            }
        }
        return true
    }

    /// 纯解析函数：验证发现 TXT 记录必须包含合法 `device_id`、`fp` 及 `auth=required`。
    public static func parseTXTRecord(
        _ txt: [String: String],
        endpoint: URL
    ) -> BonjourDiscoveredDevice? {
        guard txt["auth"] == "required",
              let deviceId = txt["device_id"],
              Self.isValidMacDeviceId(deviceId),
              let fp = txt["fp"], fp.utf8.count >= 8, fp.count >= 8
        else {
            return nil
        }
        let name: String
        if let rawName = txt["name"], !rawName.isEmpty {
            let utf8 = rawName.utf8
            if let first = utf8.first, let last = utf8.last,
               first > 0x20 && first < 0x7F && last > 0x20 && last < 0x7F
            {
                name = rawName
            } else {
                let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                name = trimmed.isEmpty ? "Mac" : trimmed
            }
        } else {
            name = "Mac"
        }
        let version = txt["v"].flatMap(Int.init) ?? 2
        return BonjourDiscoveredDevice(
            deviceId: deviceId,
            displayName: name,
            publicKeyFingerprint: fp,
            lanEndpoint: endpoint,
            protocolVersion: version
        )
    }

    static func sanitizeMDNSLabel(_ raw: String) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(raw.utf8.count)
        var previousDash = false
        for scalar in raw.unicodeScalars where scalar.isASCII {
            let v = UInt8(scalar.value)
            let isAlnum = (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
            if isAlnum || v == 0x2D { // '-'
                bytes.append(v)
                previousDash = (v == 0x2D)
            } else if v == 0x20 || v == 0x5F { // ' ' or '_'
                if !bytes.isEmpty && !previousDash {
                    bytes.append(0x2D)
                    previousDash = true
                }
            }
        }
        var start = 0
        while start < bytes.count && bytes[start] == 0x2D { start += 1 }
        var end = bytes.count
        while end > start && bytes[end - 1] == 0x2D { end -= 1 }
        guard start < end else { return "cicada-mac" }
        return String(decoding: bytes[start..<end], as: UTF8.self)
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
