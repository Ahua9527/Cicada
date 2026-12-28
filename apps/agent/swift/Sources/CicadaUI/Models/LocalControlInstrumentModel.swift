import CicadaCore
import CicadaIPC
import Darwin
import Foundation

/// 本机已授权远程控制端记录（映射真实 `ClientGrant` 与配对状态，用于配对页列表与单端撤销）。
public struct AuthorizedClientRecord: Identifiable, Codable, Equatable, Sendable {
    public enum ClientKind: String, Codable, Sendable {
        case ios
        case mcp
    }

    public let id: String
    public let name: String
    public let kind: ClientKind
    public let scopeSummary: String
    public let publicKeyFingerprint: String
    public let expiresAt: Date?

    public init(
        id: String,
        name: String,
        kind: ClientKind,
        scopeSummary: String,
        publicKeyFingerprint: String,
        expiresAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.scopeSummary = scopeSummary
        self.publicKeyFingerprint = publicKeyFingerprint
        self.expiresAt = expiresAt
    }

    public static func fromGrant(_ grant: ClientGrant) -> AuthorizedClientRecord {
        let lowerName = grant.name.lowercased()
        let kind: ClientKind = (lowerName.contains("mcp") || lowerName.contains("agent") || lowerName.contains("cli")) ? .mcp : .ios
        let expiresDate = Date(timeIntervalSince1970: Double(grant.expiresAt) / 1000.0)
        let createdDate = Date(timeIntervalSince1970: Double(grant.createdAt) / 1000.0)
        let daysLeft = max(0, Int(ceil(expiresDate.timeIntervalSinceNow / 86_400.0)))
        let hasShield = grant.allowedCommands.contains("privacy_shield_enable")
        let hasHighRisk = grant.allowedCommands.contains("lock") || grant.allowedCommands.contains("sentry_start")
        var tags: [String] = [Self.pairedTimeFormatter.string(from: createdDate) + " 配对"]
        if hasShield { tags.append("隐私幕帘") }
        if hasHighRisk { tags.append("锁屏守护") }
        if !hasShield && !hasHighRisk { tags.append("基础控制") }
        tags.append("剩余 \(daysLeft) 天")

        return AuthorizedClientRecord(
            id: grant.grantId,
            name: grant.name,
            kind: kind,
            scopeSummary: tags.joined(separator: " · "),
            publicKeyFingerprint: grant.tokenPreview,
            expiresAt: expiresDate
        )
    }

    private static let pairedTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM/dd HH:mm"
        return formatter
    }()
}

/// 本机离开保护三档模式。
public enum AwayProtectionMode: String, CaseIterable, Identifiable, Sendable {
    /// 常亮待命（不拉起遮挡）
    case awake
    /// 透光白纱 / Privacy Shield（保持 WindowServer 与 GUI 测试活跃）
    case privacyShield
    /// 系统锁屏警戒态（SkyLight 覆层）
    case systemLock

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .awake: return "常亮"
        case .privacyShield: return "幕帘"
        case .systemLock: return "锁屏"
        }
    }
}

private struct DaemonRuntimeFileSnapshot: Decodable {
    let connectionState: String?
    let updatedAt: Int64?
    let lastRttMs: Int?
    let lastHttpStatus: Int?
    let lastError: String?
    let publicKeyFingerprint: String?
}

/// 切换防合盖/防休眠开关的结构化结果，供 UI 准确区分真实生效与 SleepHold 守护未就绪。
public enum LidSleepToggleOutcome: Equatable, Sendable {
    case activated
    case deactivated
    case sleepHoldUnavailable(String)
    case daemonUnavailable(String)
    case failed(String)
}

/// macOS 本机画廊控制仪聚合状态（仅管理本机，严禁列举或控制其他 Mac）。
@MainActor
public final class LocalInstrumentModel: ObservableObject {
    /// 防休眠租约滑块比例（0.0...1.0，对应 30 分钟 ~ 4 小时）。
    @Published public var leaseFraction: Double = 0.57
    /// 局域网 Bonjour (`_cicada._tcp`) 广播开关（仅公开指纹，绝不自动授权）。
    @Published public var bonjourEnabled: Bool = true
    /// 租约到期后自动触发系统锁屏（保护离席桌面）。
    @Published public var autoLockOnLeaseExpiry: Bool = false
    /// 一次性 6 位配对短码。
    @Published public private(set) var pairingCode: String
    /// 本机 Ed25519 公钥指纹短预览（供界面展示）。
    @Published public private(set) var publicKeyFingerprint: String = "未初始化"
    /// 本机 Ed25519 公钥完整 SHA-256 hex 指纹（供二维码钉扎校验）。
    @Published public private(set) var fullPublicKeyFingerprint: String = ""
    /// 已授权访问本机的远程客户端（实时同步自 `ClientGrantStore` / daemon）。
    @Published public private(set) var authorizedClients: [AuthorizedClientRecord]
    /// 等待本机用户显式点击确认的配对请求。
    @Published public private(set) var pendingPairingRequests: [PendingPairingRequest] = []
    /// 来自 daemon-runtime 的真实 Relay 连接状态与实测 RTT。
    @Published public private(set) var daemonConnectionState: String = "idle"
    @Published public private(set) var relayRttMs: Int?
    /// 最近一次 Relay 握手或连接错误（如 HTTP 401/403/409 注册码失效提示）。
    @Published public private(set) var relayLastError: String?
    /// 最近 12 次真实测得的 Relay RTT 历史（毫秒），供转发页曲线展示。
    @Published public private(set) var rttHistory: [Int] = []
    /// LAN 直连监听端口（若 Bonjour 服务正在运行）。
    @Published public private(set) var localControlPort: UInt16?
    /// 本机后台守护进程（cicada-agent）通过 UDS 控制通道是否可达。
    @Published public private(set) var isDaemonReachable: Bool = false
    /// daemon 中是否已激活当前配对码（避免仅前端生成未注册导致扫码 403）。
    @Published public private(set) var hasActiveDaemonChallenge: Bool = false
    /// 当前真实运行中的工作会话剩余秒数（0 表示当前未处于定时租约中）。
    @Published public private(set) var activeLeaseRemainingSeconds: Int = 0
    /// 一次性操作反馈微提示。
    @Published public var toastMessage: String?
    /// 防合盖/防休眠开关 IPC 正在执行中（防止主线程重入或连点并发）。
    @Published public private(set) var isTogglingLidSleepPrevention: Bool = false
    /// 本机原生防空闲休眠断言是否活跃（台式机防休眠无需合盖守护即可独立生效）。
    @Published public private(set) var nativePowerAssertionActive: Bool = false

    private let policyStore: LocalPolicyStore?
    private let grantStore: ClientGrantStore?
    private let identityStore: RelayIdentityStore?
    private let daemonClient: UdsDaemonControlClient?
    private let daemonStatePath: String?
    private let lanAddressProvider: () -> String?
    private let cachedHostName: String = Host.current().localizedName ?? "Mac"
    private var isRefreshingHost = false
    private var isPreparingPairingCode = false
    private var lastSyncedPolicyLeaseMinutes: Int?
    private var policyMutationGeneration: UInt64 = 0
    @Published private var pairingMutationGeneration: UInt64 = 0
    private var lastObservedDaemonStateUpdatedAt: Int64?

    public init(
        pairingCode: String? = nil,
        authorizedClients: [AuthorizedClientRecord]? = nil,
        policyStore: LocalPolicyStore? = nil,
        grantStore: ClientGrantStore? = nil,
        identityStore: RelayIdentityStore? = nil,
        daemonClient: UdsDaemonControlClient? = nil,
        daemonStatePath: String? = nil,
        lanAddressProvider: @escaping () -> String? = LocalInstrumentModel.resolveLocalLANIPv4
    ) {
        self.policyStore = policyStore
        self.grantStore = grantStore
        self.identityStore = identityStore
        self.daemonClient = daemonClient
        self.daemonStatePath = daemonStatePath
        self.lanAddressProvider = lanAddressProvider
        self.pairingCode = pairingCode ?? ""
        self.authorizedClients = authorizedClients ?? []

        if let policyStore {
            applyPolicy(policyStore.load())
        }
        if let identityStore, let identity = try? identityStore.load() {
            self.fullPublicKeyFingerprint = identity.publicKeyFingerprint
            self.publicKeyFingerprint = identity.shortPublicKeyFingerprint
        }
        if authorizedClients == nil, let grantStore, let active = try? grantStore.activeGrants() {
            self.authorizedClients = active.map(AuthorizedClientRecord.fromGrant)
        }
    }

    public static func live() -> LocalInstrumentModel {
        let model = LocalInstrumentModel(
            policyStore: LocalPolicyStore(),
            grantStore: ClientGrantStore(),
            identityStore: RelayIdentityStore(),
            daemonClient: UdsDaemonControlClient(),
            daemonStatePath: RuntimePaths.daemonStatePath
        )
        return model
    }

    private struct HostRefreshSnapshot: Sendable {
        let fullFingerprint: String?
        let shortFingerprint: String?
        let connectionState: String?
        let daemonStateUpdatedAt: Int64?
        let lastRttMs: Int?
        let lastError: String?
        let policy: LocalPolicy?
        let localControlPort: UInt16?
        let grants: [AuthorizedClientRecord]?
        let pendingRequests: [PendingPairingRequest]?
        let activePairingCode: String?
        let hasActiveChallenge: Bool
        let activeLeaseRemainingSeconds: Int?
        let noSleepActive: Bool?
        let daemonReachable: Bool
    }

    /// 异步刷新真实本机状态（所有 UDS POSIX socket 与文件 I/O 均在后台线程执行，零主线程阻塞）。
    public func refreshFromHost(deviceId: String? = nil) {
        Task { [weak self] in
            await self?.refreshFromHostAsync(deviceId: deviceId)
        }
    }

    public func refreshFromHostAsync(deviceId: String? = nil) async {
        guard !isRefreshingHost else { return }
        isRefreshingHost = true
        defer { isRefreshingHost = false }

        let identityStore = self.identityStore
        let daemonStatePath = self.daemonStatePath
        let daemonClient = self.daemonClient
        let policyStore = self.policyStore
        let grantStore = self.grantStore

        let startPolicyGeneration = policyMutationGeneration
        let startPairingGeneration = pairingMutationGeneration

        let snapshot = await Task.detached(priority: .utility) { () -> HostRefreshSnapshot in
            var fullFp: String?
            var shortFp: String?
            if let identityStore {
                if let identity = (try? identityStore.load()) ?? (deviceId.flatMap { try? identityStore.loadOrCreate(identityId: $0) }) {
                    fullFp = identity.publicKeyFingerprint
                    shortFp = identity.shortPublicKeyFingerprint
                }
            }

            var connState: String?
            var stateUpdatedAt: Int64?
            var rttMs: Int?
            var lastErr: String?
            if let daemonStatePath,
               let data = try? Data(contentsOf: URL(fileURLWithPath: daemonStatePath)),
               let runtime = try? JSONDecoder().decode(DaemonRuntimeFileSnapshot.self, from: data)
            {
                connState = runtime.connectionState ?? "idle"
                stateUpdatedAt = runtime.updatedAt
                rttMs = runtime.lastRttMs
                lastErr = runtime.lastError
                if fullFp == nil, let fp = runtime.publicKeyFingerprint, fp.count >= 8 {
                    fullFp = fp
                    shortFp = "\(fp.prefix(4))…\(fp.suffix(4))"
                }
            }

            var policy: LocalPolicy?
            var port: UInt16?
            var grants: [AuthorizedClientRecord]?
            var pendingRequests: [PendingPairingRequest]?
            var activeCode: String?
            var hasChallenge = false
            var remainingSec: Int?
            var noSleepActive: Bool?
            var responded = false

            if let daemonClient {
                if let policyResp = try? daemonClient.localPolicyGet(), policyResp.ok {
                    responded = true
                    policy = policyResp.localPolicy
                    port = policyResp.localControlPort
                } else if let policyStore {
                    policy = policyStore.load()
                }

                if let grantsResp = try? daemonClient.grantList(),
                   grantsResp.ok,
                   let list = grantsResp.clientGrants
                {
                    responded = true
                    grants = list.filter(\.active).map(AuthorizedClientRecord.fromGrant)
                } else if let grantStore, let active = try? grantStore.activeGrants() {
                    grants = active.map(AuthorizedClientRecord.fromGrant)
                }

                if let pendingResp = try? daemonClient.pairingPendingList(),
                   pendingResp.ok
                {
                    responded = true
                    pendingRequests = pendingResp.pendingPairingRequests
                    if let code = pendingResp.pairingCode, !code.isEmpty {
                        activeCode = code
                        hasChallenge = true
                    }
                    if let p = pendingResp.localControlPort {
                        port = p
                    }
                }

                if let wsResp = try? daemonClient.workSessionStatus(), wsResp.ok {
                    responded = true
                    remainingSec = max(0, wsResp.workSessionRemainingSeconds ?? 0)
                    if let rawNoSleep = wsResp.commandResult?.data?["no_sleep_active"] {
                        noSleepActive = (rawNoSleep == "true")
                    }
                }
            } else {
                if let policyStore {
                    policy = policyStore.load()
                }
                if let grantStore, let active = try? grantStore.activeGrants() {
                    grants = active.map(AuthorizedClientRecord.fromGrant)
                }
            }

            return HostRefreshSnapshot(
                fullFingerprint: fullFp,
                shortFingerprint: shortFp,
                connectionState: connState,
                daemonStateUpdatedAt: stateUpdatedAt,
                lastRttMs: rttMs,
                lastError: lastErr,
                policy: policy,
                localControlPort: responded ? port : nil,
                grants: grants,
                pendingRequests: pendingRequests,
                activePairingCode: activeCode,
                hasActiveChallenge: responded && hasChallenge,
                activeLeaseRemainingSeconds: remainingSec,
                noSleepActive: noSleepActive,
                daemonReachable: responded
            )
        }.value

        if let fullFp = snapshot.fullFingerprint, let shortFp = snapshot.shortFingerprint {
            fullPublicKeyFingerprint = fullFp
            publicKeyFingerprint = shortFp
        }
        if daemonClient != nil && !snapshot.daemonReachable {
            // 守护进程离线时绝不凭磁盘旧 daemon.state.json 伪报「远程已连接」。
            daemonConnectionState = "disconnected"
            relayRttMs = nil
            relayLastError = nil
        } else if let connState = snapshot.connectionState {
            daemonConnectionState = connState
            relayRttMs = snapshot.lastRttMs
            relayLastError = (connState == "connected") ? nil : snapshot.lastError
            if connState == "connected",
               let rtt = snapshot.lastRttMs,
               rtt > 0,
               snapshot.daemonStateUpdatedAt == nil || snapshot.daemonStateUpdatedAt != lastObservedDaemonStateUpdatedAt
            {
                lastObservedDaemonStateUpdatedAt = snapshot.daemonStateUpdatedAt
                rttHistory.append(rtt)
                if rttHistory.count > 12 {
                    rttHistory.removeFirst(rttHistory.count - 12)
                }
            }
        }
        if let policy = snapshot.policy, policyMutationGeneration == startPolicyGeneration {
            applyPolicy(policy)
        }
        // 审批前发出的轮询可能更晚返回，不能把已处理的卡片重新放回待批列表。
        if pairingMutationGeneration == startPairingGeneration {
            if let grants = snapshot.grants {
                authorizedClients = grants
            }
            if let pending = snapshot.pendingRequests {
                pendingPairingRequests = pending
            }
            if let activeCode = snapshot.activePairingCode {
                pairingCode = activeCode
            }
            hasActiveDaemonChallenge = snapshot.hasActiveChallenge
        }
        if daemonClient != nil {
            isDaemonReachable = snapshot.daemonReachable
            localControlPort = snapshot.localControlPort
            if let remaining = snapshot.activeLeaseRemainingSeconds {
                activeLeaseRemainingSeconds = remaining
            }
            if let liveNoSleep = snapshot.noSleepActive {
                nativePowerAssertionActive = liveNoSleep
            } else if let remaining = snapshot.activeLeaseRemainingSeconds {
                nativePowerAssertionActive = remaining > 0
            }
        }
    }

    public var isRelayConnected: Bool {
        daemonConnectionState == "connected"
    }

    public var isLocalDaemonReady: Bool {
        isDaemonReachable || localControlPort != nil
    }

    public var isLocalNetworkReady: Bool {
        localControlPort != nil
    }

    /// 将当前界面开关与租约时长持久化到 `LocalPolicyStore` 并异步同步通知 daemon（启停 Bonjour 与租约策略）。
    public func persistLocalPolicy() {
        policyMutationGeneration &+= 1
        let policy = LocalPolicy(
            bonjourEnabled: bonjourEnabled,
            defaultLeaseMinutes: leaseMinutes,
            autoLockOnLeaseExpiry: autoLockOnLeaseExpiry
        )
        lastSyncedPolicyLeaseMinutes = policy.defaultLeaseMinutes
        try? policyStore?.save(policy)
        guard let daemonClient else { return }
        Task { [weak self] in
            let resp = await Task.detached(priority: .userInitiated) {
                try? daemonClient.localPolicySet(policy)
            }.value
            guard let self, let resp, resp.ok else { return }
            self.isDaemonReachable = true
            self.localControlPort = resp.localControlPort
        }
    }

    /// 根据租约滑块换算总分钟数（30 ~ 240 分钟）。
    public var leaseMinutes: Int {
        let clamped = max(0, min(1, leaseFraction))
        return Int((30.0 + clamped * 210.0).rounded())
    }

    /// 格式化为等宽时间读数 `HH:mm`（拖动滑块时实时反映目标时长）。
    public var formattedLeaseDuration: String {
        let totalMinutes = leaseMinutes
        return String(format: "%02d:%02d", totalMinutes / 60, totalMinutes % 60)
    }

    /// 首页主时钟读数：工作会话运行中优先显示真实剩余倒计时，否则显示滑块目标时长。
    public var formattedDisplayLeaseDuration: String {
        if activeLeaseRemainingSeconds > 0 {
            let totalMinutes = max(1, Int(ceil(Double(activeLeaseRemainingSeconds) / 60.0)))
            return String(format: "%02d:%02d", totalMinutes / 60, totalMinutes % 60)
        }
        return formattedLeaseDuration
    }

    /// 持久化默认租约并异步驱动 daemon 启动/刷新带到期释放计时器的工作会话。
    public func commitWorkSessionLease() {
        persistLocalPolicy()
        let minutes = leaseMinutes
        let formatted = formattedLeaseDuration
        guard let daemonClient else {
            toastMessage = "已保存默认唤醒时长 \(formatted)"
            return
        }
        Task { [weak self] in
            let resp = await Task.detached(priority: .userInitiated) {
                try? daemonClient.workSessionStart(leaseMinutes: minutes)
            }.value
            guard let self else { return }
            if let resp, resp.ok {
                self.isDaemonReachable = true
                self.activeLeaseRemainingSeconds = max(0, resp.workSessionRemainingSeconds ?? minutes * 60)
                self.nativePowerAssertionActive = true
                self.toastMessage = "将保持唤醒 \(formatted)，到时自动恢复休眠"
            } else {
                self.toastMessage = "后台服务未响应，未能开启定时唤醒（请先开启服务）"
            }
        }
    }

    /// 授权会消耗当前验证码，仍在显示的配对卡片应立即取得下一份。
    public var pairingSessionID: UInt64? {
        isLocalNetworkReady ? pairingMutationGeneration : nil
    }

    /// 只在配对卡片显示期间续期。扫码与手输共用同一份后台验证码。
    public func showPairingCode() async {
        while isLocalNetworkReady && !Task.isCancelled {
            guard let expiry = await preparePairingCode(replace: false) else { return }
            let wait = Date(timeIntervalSince1970: Double(expiry) / 1000).timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        }
    }

    public func rotatePairingCode() {
        Task {
            if await preparePairingCode(replace: true) != nil { pairingMutationGeneration &+= 1 }
        }
    }

    private func preparePairingCode(replace: Bool) async -> Int64? {
        guard let daemonClient, !isPreparingPairingCode else { return nil }
        isPreparingPairingCode = true
        defer { isPreparingPairingCode = false }
        let response = await Task.detached(priority: .userInitiated) { () -> DaemonControlResponse? in
            if !replace, let current = try? daemonClient.pairingPendingList(), current.pairingCode != nil {
                return current
            }
            return try? daemonClient.pairingChallengeCreate()
        }.value
        guard let response, response.ok, let code = response.pairingCode else {
            hasActiveDaemonChallenge = false
            toastMessage = "暂时无法获取配对码，请重试"
            return nil
        }
        pairingCode = code
        hasActiveDaemonChallenge = true
        localControlPort = response.localControlPort ?? localControlPort
        return response.pairingExpiresAtMs
    }

    /// 切换真实防合盖/防休眠电源断言（通过 daemon IPC 驱动原生断言与 SleepHold 租约）。
    @discardableResult
    public func setLidSleepPrevention(enabled: Bool) -> Bool {
        guard let daemonClient else {
            toastMessage = "后台服务未开启，请先开启服务"
            return false
        }
        do {
            let resp = enabled ? try daemonClient.powerAssertionStart() : try daemonClient.powerAssertionStop()
            return applyLidSleepPreventionResponse(resp, enabled: enabled)
        } catch {
            toastMessage = "无法连接后台服务，请稍后重试"
            return false
        }
    }

    /// 异步切换防合盖/防休眠电源断言：将 UDS socket I/O 移出主线程，避免与 daemon 回调互锁或阻塞 UI 布局周期。
    @discardableResult
    public func setLidSleepPreventionAsync(enabled: Bool) async -> Bool {
        let outcome = await toggleLidSleepPreventionAsync(enabled: enabled, requireSleepHold: false)
        switch outcome {
        case .activated, .deactivated:
            return true
        case .sleepHoldUnavailable, .daemonUnavailable, .failed:
            return false
        }
    }

    /// 异步切换防合盖/防休眠，并在笔记本场景下严格核验 `sleep_hold_state`，绝不在 SleepHold 不可用时谎报开启成功。
    @discardableResult
    public func toggleLidSleepPreventionAsync(enabled: Bool, requireSleepHold: Bool) async -> LidSleepToggleOutcome {
        guard !isTogglingLidSleepPrevention else { return .failed("正在切换中") }
        guard let daemonClient else {
            let msg = "后台服务未开启，请先开启服务"
            toastMessage = msg
            return .daemonUnavailable(msg)
        }
        isTogglingLidSleepPrevention = true
        defer { isTogglingLidSleepPrevention = false }

        let hadActiveLease = activeLeaseRemainingSeconds > 0
        do {
            let resp = try await Task.detached(priority: .userInitiated) {
                if enabled {
                    return try daemonClient.powerAssertionStart()
                }
                if hadActiveLease {
                    _ = try? daemonClient.workSessionStop()
                }
                return try daemonClient.powerAssertionStop()
            }.value
            if enabled && resp.ok && requireSleepHold && resp.commandResult?.data?["sleep_hold_state"] == "unavailable" {
                // 笔记本要求合盖防休眠但 SleepHold 未就绪时回滚已激活的原生断言，避免主界面显示关闭而菜单栏显示常亮的矛盾。
                _ = await Task.detached(priority: .userInitiated) {
                    try? daemonClient.powerAssertionStop()
                }.value
                nativePowerAssertionActive = false
                let detail = resp.commandResult?.data?["sleep_hold_error"] ?? "唤醒服务未运行"
                toastMessage = "请先允许后台服务后再开启防合盖"
                return .sleepHoldUnavailable(detail)
            }
            if !enabled && resp.ok {
                activeLeaseRemainingSeconds = 0
            }
            return interpretLidSleepPreventionResponse(resp, enabled: enabled, requireSleepHold: requireSleepHold)
        } catch {
            let msg = "无法连接后台服务，请稍后重试"
            toastMessage = msg
            return .daemonUnavailable(msg)
        }
    }

    private func applyLidSleepPreventionResponse(_ resp: DaemonControlResponse, enabled: Bool) -> Bool {
        switch interpretLidSleepPreventionResponse(resp, enabled: enabled, requireSleepHold: false) {
        case .activated, .deactivated:
            return true
        case .sleepHoldUnavailable, .daemonUnavailable, .failed:
            return false
        }
    }

    private func interpretLidSleepPreventionResponse(
        _ resp: DaemonControlResponse,
        enabled: Bool,
        requireSleepHold: Bool
    ) -> LidSleepToggleOutcome {
        let isDesktop = MacHardwareProfile.current.isDesktop
        guard resp.ok else {
            let msg = resp.error ?? (isDesktop ? "切换防休眠失败" : "切换防合盖失败")
            toastMessage = msg
            return .failed(msg)
        }

        if enabled {
            let sleepHoldState = resp.commandResult?.data?["sleep_hold_state"]
            if requireSleepHold && sleepHoldState == "unavailable" {
                nativePowerAssertionActive = false
                let detail = resp.commandResult?.data?["sleep_hold_error"] ?? "唤醒服务未运行"
                toastMessage = "请先允许后台服务后再开启防合盖"
                return .sleepHoldUnavailable(detail)
            }
            nativePowerAssertionActive = true
            toastMessage = isDesktop ? "已开启保持常亮防休眠保护" : "已开启防合盖防休眠保护"
            return .activated
        }

        let stillActive = resp.commandResult?.data?["no_sleep_state"] == "active"
        nativePowerAssertionActive = stillActive
        if stillActive {
            toastMessage = "已释放手动防休眠，其他保护仍运行中"
        } else {
            toastMessage = isDesktop ? "已关闭防休眠保护，恢复系统休眠" : "已关闭防合盖保护，恢复系统休眠"
        }
        return .deactivated
    }

    /// 批准一条等待确认的远程配对请求（异步经 daemon 签发，不阻塞主线程）。
    public func approvePendingPairing(requestId: String, scopes: [ControlScope]? = nil) {
        Task { await resolvePendingPairing(requestId: requestId, allow: true, scopes: scopes) }
    }

    /// 拒绝一条等待确认的远程配对请求。
    public func rejectPendingPairing(requestId: String) {
        Task { await resolvePendingPairing(requestId: requestId, allow: false) }
    }

    /// 灵动岛、引导页和控制中心共用同一条审批路径，收到后台确认后再移除请求。
    @discardableResult
    public func resolvePendingPairing(requestId: String, allow: Bool, scopes: [ControlScope]? = nil) async -> Bool {
        guard let daemonClient else {
            toastMessage = "连接失败，请确认后台服务已开启"
            return false
        }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        guard pendingPairingRequests.contains(where: { $0.requestId == requestId && $0.expiresAtMs > now }) else { return false }
        let response = await Task.detached(priority: .userInitiated) {
            if allow {
                return try? daemonClient.pairingApprove(requestId: requestId, scopes: scopes)
            }
            return try? daemonClient.pairingReject(requestId: requestId)
        }.value
        guard let response, response.ok else {
            toastMessage = response?.error ?? "连接失败，请确认后台服务已开启"
            refreshFromHost()
            return false
        }
        pairingMutationGeneration &+= 1
        if let grant = response.clientGrant {
            hasActiveDaemonChallenge = false
            approveClient(AuthorizedClientRecord.fromGrant(grant))
        } else if !allow {
            toastMessage = "已拒绝连接请求"
        }
        pendingPairingRequests.removeAll { $0.requestId == requestId }
        refreshFromHost()
        return true
    }

    /// 撤销指定远程客户端对本机的访问授权（同步通知 daemon 与 Relay 立即失效）。
    public func revokeClient(id: String) {
        let removedName = authorizedClients.first(where: { $0.id == id })?.name
        guard let daemonClient else {
            if let grantStore {
                _ = try? grantStore.revoke(grantId: id)
            }
            if let removedName {
                authorizedClients.removeAll { $0.id == id }
                toastMessage = "已移除 \(removedName)"
            }
            return
        }
        let grantStore = self.grantStore
        Task { [weak self] in
            let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
                if let resp = try? daemonClient.grantRevoke(grantId: id), resp.ok {
                    return true
                }
                if let grantStore {
                    _ = try? grantStore.revoke(grantId: id)
                    return true
                }
                return false
            }.value
            guard let self, ok else { return }
            self.authorizedClients.removeAll { $0.id == id }
            self.toastMessage = removedName.map { "已移除 \($0)" } ?? "已移除设备"
        }
    }

    /// 添加经过本机确认的远程客户端。
    public func approveClient(_ record: AuthorizedClientRecord) {
        authorizedClients.removeAll { $0.id == record.id }
        authorizedClients.insert(record, at: 0)
        toastMessage = "已连接 \(record.name)"
    }

    /// 供二维码载荷编码的只读配对发现 URI（包含本机标识、一次性码、真实局域网 IP 与公钥指纹，不含私钥）。
    public func pairingQRPayload(deviceId: String, relayURL: String) -> String {
        let cleanCode = pairingCode.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "·", with: "")
        let fp = fullPublicKeyFingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
        let hostName = cachedHostName
        let modelTag = MacHardwareProfile.current.pairingModelTag

        var components = URLComponents()
        components.scheme = "cicada"
        components.host = "pair"
        var items: [URLQueryItem] = [
            URLQueryItem(name: "device", value: deviceId),
            URLQueryItem(name: "name", value: hostName),
            URLQueryItem(name: "model", value: modelTag),
            URLQueryItem(name: "code", value: cleanCode),
        ]
        if !fp.isEmpty {
            items.append(URLQueryItem(name: "fp", value: fp))
        }
        let trimmedRelay = relayURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let relayConfig = CicadaConfig(
            relayURL: trimmedRelay,
            deviceId: deviceId,
            autoConnect: false,
            showNotifications: false,
            enableAutoReconnect: false,
            reconnectInterval: 5000,
            heartbeatInterval: 30000,
            connectionTimeout: 10000
        )
        if !relayConfig.isPlaceholderRelayURL {
            items.append(URLQueryItem(name: "relay", value: trimmedRelay))
        }
        if let port = localControlPort, port > 0, let lanHost = lanAddressProvider(), !lanHost.isEmpty {
            items.append(URLQueryItem(name: "lan", value: "http://\(lanHost):\(port)"))
        }
        components.queryItems = items
        return components.string ?? "cicada://pair?device=\(deviceId)&code=\(cleanCode)"
    }

    /// 枚举本机活动非回环 IPv4 局域网地址（优先 `en0`/`en1`，严禁返回 `127.0.0.1` 或链路本地 `169.254.*`）。
    nonisolated public static func resolveLocalLANIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var preferred: [(priority: Int, ip: String)] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_RUNNING) != 0,
                  (flags & IFF_LOOPBACK) == 0,
                  let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET)
            else { continue }

            var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostBuffer,
                socklen_t(hostBuffer.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard result == 0 else { continue }
            let ip = String(cString: hostBuffer)
            guard !ip.hasPrefix("127."),
                  !ip.hasPrefix("169.254."),
                  !ip.hasPrefix("198.18."),
                  !ip.hasPrefix("198.19.")
            else { continue }

            let name = String(cString: current.pointee.ifa_name)
            if name.hasPrefix("bridge")
                || name.hasPrefix("vmenet")
                || name.hasPrefix("anpi")
                || name.hasPrefix("awdl")
                || name.hasPrefix("llw")
                || name.hasPrefix("ap")
            {
                continue
            }
            let priority: Int
            if name == "en0" { priority = 0 }
            else if name == "en1" { priority = 1 }
            else if name.hasPrefix("en") { priority = 2 }
            else if name.hasPrefix("utun") { priority = 3 }
            else { priority = 4 }
            preferred.append((priority, ip))
        }
        return preferred.sorted { $0.priority < $1.priority }.first?.ip
    }

    private func applyPolicy(_ policy: LocalPolicy) {
        bonjourEnabled = policy.bonjourEnabled
        autoLockOnLeaseExpiry = policy.autoLockOnLeaseExpiry
        if lastSyncedPolicyLeaseMinutes != policy.defaultLeaseMinutes {
            lastSyncedPolicyLeaseMinutes = policy.defaultLeaseMinutes
            leaseFraction = Double(policy.defaultLeaseMinutes - 30) / 210.0
        }
    }
}
