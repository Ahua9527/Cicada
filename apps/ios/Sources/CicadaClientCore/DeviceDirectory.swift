import Foundation

public enum MacFormFactor: String, Codable, CaseIterable, Sendable {
    case macBookPro = "macbook_pro"
    case macStudio = "mac_studio"
    case macMini = "mac_mini"

    public var displayLabel: String {
        switch self {
        case .macBookPro: return "MacBook Pro"
        case .macStudio: return "Mac Studio"
        case .macMini: return "Mac mini"
        }
    }

    public var symbolName: String {
        switch self {
        case .macBookPro: return "laptopcomputer"
        case .macStudio: return "macstudio"
        case .macMini: return "macmini"
        }
    }

    public var cutoutResourceName: String {
        switch self {
        case .macBookPro: return "mbp_14_silk_cutout"
        case .macStudio: return "mac_studio_cutout"
        case .macMini: return "mac_mini_cutout"
        }
    }
}

public enum RouteChannel: String, Codable, CaseIterable, Sendable, Comparable {
    case lan
    case vpn
    case relay

    public var priority: Int {
        switch self {
        case .lan: return 0
        case .vpn: return 1
        case .relay: return 2
        }
    }

    public var label: String {
        switch self {
        case .lan: return "同网直连"
        case .vpn: return "专网直连"
        case .relay: return "远程连接"
        }
    }

    public static func < (lhs: RouteChannel, rhs: RouteChannel) -> Bool {
        lhs.priority < rhs.priority
    }
}

public enum ProtectionVisualMode: String, Codable, CaseIterable, Sendable {
    case awake = "awake"
    case privacyShield = "privacy_shield"
    case systemLock = "system_lock"

    public var label: String {
        switch self {
        case .awake: return "常亮"
        case .privacyShield: return "幕帘"
        case .systemLock: return "锁屏"
        }
    }
}

public enum ShieldMaterialTheme: String, Codable, CaseIterable, Sendable {
    case sheerSilk = "sheer_silk"
    case flutedGlass = "fluted_glass"
    case rainFog = "rain_fog"

    public var displayName: String {
        switch self {
        case .sheerSilk: return "日照白纱"
        case .flutedGlass: return "长虹玻璃"
        case .rainFog: return "擦雾雨窗"
        }
    }
}

public struct MacDeviceRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String { deviceId }

    public let deviceId: String
    public var displayName: String
    public var formFactor: MacFormFactor
    public var publicKeyFingerprint: String
    public var lanEndpoint: URL?
    public var vpnEndpoint: URL?
    public var relayEndpoint: URL?
    public internal(set) var relayManagedByMac: Bool
    public var isOnline: Bool
    public var authorizationExpired: Bool
    public var activeRoute: RouteChannel
    public var latencyMs: Int?
    public var protectionMode: ProtectionVisualMode
    public var shieldTheme: ShieldMaterialTheme
    public var leaseMinutes: Int
    public var continuousProtection: Bool
    public var lidCloseGuardEnabled: Bool
    public var sentryArmed: Bool
    public var sentryAlarming: Bool
    public var lastSeenAt: Date

    public init(
        deviceId: String,
        displayName: String,
        formFactor: MacFormFactor,
        publicKeyFingerprint: String,
        lanEndpoint: URL? = nil,
        vpnEndpoint: URL? = nil,
        relayEndpoint: URL? = nil,
        relayManagedByMac: Bool = false,
        isOnline: Bool = false,
        authorizationExpired: Bool = false,
        activeRoute: RouteChannel = .relay,
        latencyMs: Int? = nil,
        protectionMode: ProtectionVisualMode = .awake,
        shieldTheme: ShieldMaterialTheme = .sheerSilk,
        leaseMinutes: Int = 0,
        continuousProtection: Bool = false,
        lidCloseGuardEnabled: Bool = false,
        sentryArmed: Bool = false,
        sentryAlarming: Bool = false,
        lastSeenAt: Date = Date()
    ) {
        self.deviceId = deviceId
        self.displayName = displayName
        self.formFactor = formFactor
        self.publicKeyFingerprint = publicKeyFingerprint
        self.lanEndpoint = lanEndpoint
        self.vpnEndpoint = vpnEndpoint
        self.relayEndpoint = relayEndpoint
        self.relayManagedByMac = relayManagedByMac
        self.isOnline = isOnline
        self.authorizationExpired = authorizationExpired
        self.activeRoute = activeRoute
        self.latencyMs = latencyMs
        self.protectionMode = protectionMode
        self.shieldTheme = shieldTheme
        self.leaseMinutes = leaseMinutes
        self.continuousProtection = continuousProtection
        self.lidCloseGuardEnabled = lidCloseGuardEnabled
        self.sentryArmed = sentryArmed
        self.sentryAlarming = sentryAlarming
        self.lastSeenAt = lastSeenAt
    }

    private enum CodingKeys: String, CodingKey {
        case deviceId, displayName, formFactor, publicKeyFingerprint
        case lanEndpoint, vpnEndpoint, relayEndpoint, relayManagedByMac
        case isOnline, authorizationExpired, activeRoute, latencyMs
        case protectionMode, shieldTheme, leaseMinutes, continuousProtection
        case lidCloseGuardEnabled, sentryArmed, sentryAlarming
        case lastSeenAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.deviceId = try c.decode(String.self, forKey: .deviceId)
        self.displayName = try c.decode(String.self, forKey: .displayName)
        self.formFactor = try c.decode(MacFormFactor.self, forKey: .formFactor)
        self.publicKeyFingerprint = try c.decode(String.self, forKey: .publicKeyFingerprint)
        self.lanEndpoint = try c.decodeIfPresent(URL.self, forKey: .lanEndpoint)
        self.vpnEndpoint = try c.decodeIfPresent(URL.self, forKey: .vpnEndpoint)
        self.relayEndpoint = try c.decodeIfPresent(URL.self, forKey: .relayEndpoint)
        self.relayManagedByMac = try c.decodeIfPresent(Bool.self, forKey: .relayManagedByMac) ?? false
        self.isOnline = try c.decodeIfPresent(Bool.self, forKey: .isOnline) ?? false
        self.authorizationExpired = try c.decodeIfPresent(Bool.self, forKey: .authorizationExpired) ?? false
        self.activeRoute = try c.decodeIfPresent(RouteChannel.self, forKey: .activeRoute) ?? .relay
        self.latencyMs = try c.decodeIfPresent(Int.self, forKey: .latencyMs)
        self.protectionMode = try c.decodeIfPresent(ProtectionVisualMode.self, forKey: .protectionMode) ?? .awake
        self.shieldTheme = try c.decodeIfPresent(ShieldMaterialTheme.self, forKey: .shieldTheme) ?? .sheerSilk
        self.leaseMinutes = try c.decodeIfPresent(Int.self, forKey: .leaseMinutes) ?? 0
        self.continuousProtection = try c.decodeIfPresent(Bool.self, forKey: .continuousProtection) ?? false
        self.lidCloseGuardEnabled = try c.decodeIfPresent(Bool.self, forKey: .lidCloseGuardEnabled) ?? false
        self.sentryArmed = try c.decodeIfPresent(Bool.self, forKey: .sentryArmed) ?? false
        self.sentryAlarming = try c.decodeIfPresent(Bool.self, forKey: .sentryAlarming) ?? false
        self.lastSeenAt = try c.decodeIfPresent(Date.self, forKey: .lastSeenAt) ?? Date()
    }
}

/// 多 Mac 设备目录（iOS 主控端唯一设备状态源，支持 JSON 磁盘持久化）。
public final class DeviceDirectory: @unchecked Sendable {
    private struct PersistedState: Codable {
        let orderedIds: [String]
        let selectedDeviceId: String?
        let records: [MacDeviceRecord]
    }

    public struct BatchContext {
        fileprivate var records: [String: MacDeviceRecord]
        fileprivate var didChange = false

        public mutating func update(deviceId: String, _ mutate: (inout MacDeviceRecord) -> Void) {
            guard var current = records[deviceId] else { return }
            let previous = current
            mutate(&current)
            if current != previous {
                records[deviceId] = current
                didChange = true
            }
        }
    }

    private let lock = NSLock()
    private let ioLock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.cicada.ios.device-directory.io", qos: .utility)
    private let storageURL: URL?
    private let flushDebounceInterval: TimeInterval
    private let encoder: JSONEncoder
    private var directoryEnsured = false
    private var records: [String: MacDeviceRecord] = [:]
    private var orderedIds: [String] = []
    private var selectedDeviceId: String?
    private var stateVersion: UInt64 = 0
    private var persistedVersion: UInt64 = 0
    private var pendingFlushWorkItem: DispatchWorkItem?
    private var pendingFlushToken: UInt64 = 0
    private var nextFlushToken: UInt64 = 0

    public init(
        initialDevices: [MacDeviceRecord] = [],
        storageURL: URL? = nil,
        flushDebounceInterval: TimeInterval = 0.25
    ) {
        self.storageURL = storageURL
        self.flushDebounceInterval = max(0, flushDebounceInterval)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        if let storageURL, let loaded = Self.loadState(from: storageURL) {
            records.reserveCapacity(loaded.records.count)
            for device in loaded.records {
                records[device.deviceId] = device
            }
            var seen = Set<String>(minimumCapacity: loaded.records.count)
            orderedIds.reserveCapacity(loaded.records.count)
            for id in loaded.orderedIds where records[id] != nil && seen.insert(id).inserted {
                orderedIds.append(id)
            }
            for device in loaded.records where seen.insert(device.deviceId).inserted {
                orderedIds.append(device.deviceId)
            }
            selectedDeviceId = loaded.selectedDeviceId.flatMap { records[$0] != nil ? $0 : nil } ?? orderedIds.first
        } else {
            records.reserveCapacity(initialDevices.count)
            orderedIds.reserveCapacity(initialDevices.count)
            var seen = Set<String>(minimumCapacity: initialDevices.count)
            for device in initialDevices {
                records[device.deviceId] = device
                if seen.insert(device.deviceId).inserted {
                    orderedIds.append(device.deviceId)
                }
            }
            selectedDeviceId = orderedIds.first
        }
    }

    deinit {
        flush()
    }

    public static func defaultStorageURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Cicada", isDirectory: true).appendingPathComponent("devices.json")
    }

    public static func persistent(storageURL: URL = defaultStorageURL()) -> DeviceDirectory {
        DeviceDirectory(initialDevices: [], storageURL: storageURL)
    }

    public var allDevices: [MacDeviceRecord] {
        lock.lock()
        defer { lock.unlock() }
        return orderedIds.compactMap { records[$0] }
    }

    public var activeDevice: MacDeviceRecord? {
        lock.lock()
        defer { lock.unlock() }
        if let selectedDeviceId, let match = records[selectedDeviceId] {
            return match
        }
        return orderedIds.first.flatMap { records[$0] }
    }

    public func device(for deviceId: String) -> MacDeviceRecord? {
        lock.lock()
        defer { lock.unlock() }
        return records[deviceId]
    }

    public func upsert(_ device: MacDeviceRecord) {
        let changed: Bool = lock.withLock {
            let previous = records[device.deviceId]
            let previousSelected = selectedDeviceId
            if previous == nil {
                orderedIds.append(device.deviceId)
            }
            records[device.deviceId] = device
            if selectedDeviceId == nil {
                selectedDeviceId = device.deviceId
            }
            let didChange = (previous != device) || (previousSelected != selectedDeviceId)
            if didChange {
                stateVersion &+= 1
            }
            return didChange
        }
        if changed, storageURL != nil {
            flushSync()
        }
    }

    /// 单次加锁与单次落盘完成设备写入并设为当前活跃设备（配对完成路径免双次写盘）。
    public func upsertAndSelect(_ device: MacDeviceRecord) {
        let changed: Bool = lock.withLock {
            let previous = records[device.deviceId]
            let previousSelected = selectedDeviceId
            if previous == nil {
                orderedIds.append(device.deviceId)
            }
            records[device.deviceId] = device
            selectedDeviceId = device.deviceId
            let didChange = (previous != device) || (previousSelected != selectedDeviceId)
            if didChange {
                stateVersion &+= 1
            }
            return didChange
        }
        if changed, storageURL != nil {
            flushSync()
        }
    }

    public func remove(deviceId: String) {
        let changed: Bool = lock.withLock {
            guard records.removeValue(forKey: deviceId) != nil else {
                return false
            }
            orderedIds.removeAll { $0 == deviceId }
            if selectedDeviceId == deviceId {
                selectedDeviceId = orderedIds.first
            }
            stateVersion &+= 1
            return true
        }
        if changed, storageURL != nil {
            flushSync()
        }
    }

    @discardableResult
    public func select(deviceId: String) -> Bool {
        let (exists, changed): (Bool, Bool) = lock.withLock {
            guard records[deviceId] != nil else {
                return (false, false)
            }
            if selectedDeviceId == deviceId {
                return (true, false)
            }
            selectedDeviceId = deviceId
            stateVersion &+= 1
            return (true, true)
        }
        if changed, storageURL != nil {
            flushSync()
        }
        return exists
    }

    public func update(deviceId: String, _ mutate: (inout MacDeviceRecord) -> Void) {
        var shouldFlushNow = false
        lock.lock()
        guard var current = records[deviceId] else {
            lock.unlock()
            return
        }
        let previous = current
        mutate(&current)
        if current == previous {
            lock.unlock()
            return
        }
        records[deviceId] = current
        stateVersion &+= 1
        if storageURL != nil {
            if flushDebounceInterval <= 0 {
                shouldFlushNow = true
            } else {
                scheduleDebouncedFlushLocked()
            }
        }
        lock.unlock()

        if shouldFlushNow {
            flushSync()
        }
    }

    /// 批量更新多台设备状态，仅加锁一次且合并为单次防抖异步落盘。
    public func batchUpdate(_ body: (inout BatchContext) -> Void) {
        var shouldFlushNow = false
        lock.lock()
        var context = BatchContext(records: records)
        body(&context)
        if context.didChange {
            records = context.records
            stateVersion &+= 1
            if storageURL != nil {
                if flushDebounceInterval <= 0 {
                    shouldFlushNow = true
                } else {
                    scheduleDebouncedFlushLocked()
                }
            }
        }
        lock.unlock()

        if shouldFlushNow {
            flushSync()
        }
    }

    /// 立即同步落盘所有尚未写入磁盘的更新。
    public func flush() {
        flushSync()
    }

    private func scheduleDebouncedFlushLocked() {
        guard storageURL != nil, pendingFlushWorkItem == nil else { return }
        nextFlushToken &+= 1
        let token = nextFlushToken
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                if self.pendingFlushToken == token {
                    self.pendingFlushWorkItem = nil
                    self.pendingFlushToken = 0
                }
            }
            self.flushSync()
        }
        pendingFlushWorkItem = workItem
        pendingFlushToken = token
        ioQueue.asyncAfter(deadline: .now() + flushDebounceInterval, execute: workItem)
    }

    private func makePersistedStateLocked() -> PersistedState {
        PersistedState(
            orderedIds: orderedIds,
            selectedDeviceId: selectedDeviceId,
            records: orderedIds.compactMap { records[$0] }
        )
    }

    private func flushSync() {
        guard let storageURL else { return }
        ioLock.lock()
        defer { ioLock.unlock() }

        let (version, snapshot): (UInt64, PersistedState?) = lock.withLock {
            pendingFlushWorkItem?.cancel()
            pendingFlushWorkItem = nil
            pendingFlushToken = 0
            guard stateVersion != persistedVersion else {
                return (stateVersion, nil)
            }
            return (stateVersion, makePersistedStateLocked())
        }
        guard let snapshot else { return }
        if writeStateLocked(snapshot, to: storageURL) {
            lock.withLock {
                if version > persistedVersion {
                    persistedVersion = version
                }
            }
        }
    }

    private func writeStateLocked(_ state: PersistedState, to storageURL: URL) -> Bool {
        do {
            if !directoryEnsured {
                let dir = storageURL.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                directoryEnsured = true
            }
            let data = try encoder.encode(state)
            #if os(iOS)
            let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            #else
            let options: Data.WritingOptions = [.atomic]
            #endif
            do {
                try data.write(to: storageURL, options: options)
            } catch {
                // 若外部清理了父目录，重建一次后重试落盘。
                let dir = storageURL.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                directoryEnsured = true
                try data.write(to: storageURL, options: options)
            }
            return true
        } catch {
            // 持久化失败不崩溃，保持内存目录可用。
            return false
        }
    }

    private static func loadState(from url: URL) -> PersistedState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(PersistedState.self, from: data)
    }
}
