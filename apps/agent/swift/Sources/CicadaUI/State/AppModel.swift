import CicadaCore
import CicadaIPC
import CicadaSystem
import Foundation

/// 全局单源状态聚合 + 3 秒轮询 Task。
///
/// `@StateObject` 在 App 入口创建，`@EnvironmentObject` 注入。
/// 子模型由 AppModel 持有（聚合），各自 `@MainActor`。
@MainActor
public final class AppModel: ObservableObject {
    @Published var sentinels: SentinelsModel
    @Published public private(set) var config: ConfigModel
    @Published var sleepHold: SleepHoldModel
    @Published public private(set) var alarm: AlarmModel
    @Published public private(set) var privacyShield: PrivacyShieldModel
    @Published public private(set) var localInstrument: LocalInstrumentModel
    /// 启动检查诊断：宿主 `runStartupChecks` 后将失败项映射写入，供维护页诊断卡展示。
    @Published private(set) var startupDiagnostic: Diagnostic?

    private var pollTask: Task<Void, Never>?

    /// 轮询基础周期（纳秒）。连续失败时会按指数退避拉长，恢复后回到此值。
    private static let basePollInterval: UInt64 = 3_000_000_000
    /// 退避上限，避免无限拉长。
    private static let maxPollInterval: UInt64 = 30_000_000_000

    public convenience init() {
        self.init(
            sentinelClient: .init(),
            sleepHoldClient: .init(),
            configStore: .init(),
            sentryConfigStore: .init(),
            daemonClient: .init()
        )
    }

    public init(
        sentinelClient: UdsSentinelControlClient,
        sleepHoldClient: SleepHoldControlClient,
        configStore: ConfigStore,
        sentryConfigStore: SentryConfigStore,
        daemonClient: UdsDaemonControlClient? = nil,
        inProcessDaemonSnapshotProvider: (@Sendable () -> DaemonUISnapshotPayload?)? = nil,
        inProcessSentinelStatusProvider: (@MainActor () -> SentinelStatusSnapshot?)? = nil
    ) {
        let sentinelsModel = SentinelsModel(
            client: sentinelClient,
            inProcessStatusProvider: inProcessSentinelStatusProvider
        )
        let configModel = ConfigModel(
            store: configStore,
            sentryStore: sentryConfigStore,
            daemonClient: daemonClient
        )
        // 注入 ConfigModel 弱引用，供 readiness 映射拿 triggersOn/notifOn
        sentinelsModel.setConfigProvider(configModel)

        self.sentinels = sentinelsModel
        self.config = configModel
        self.sleepHold = SleepHoldModel(client: sleepHoldClient)
        self.alarm = AlarmModel()
        self.privacyShield = PrivacyShieldModel()
        self.localInstrument = LocalInstrumentModel.live(
            daemonClient: daemonClient ?? UdsDaemonControlClient(),
            inProcessSnapshotProvider: inProcessDaemonSnapshotProvider
        )
    }

    /// SleepHold 合盖防休眠守护是否已安装并正常响应（供宿主权限引导中心读取）。
    public var isSleepHoldReady: Bool {
        sleepHold.serviceInstalled && sleepHold.serviceResponding
    }

    /// SleepHold 合盖防休眠租约当前是否激活（供宿主权限引导中心同步开关状态）。
    public var isSleepHoldActive: Bool {
        sleepHold.isActive
    }

    public var isSleepGuardEnabled: Bool {
        if localInstrument.continuousProtection == false && localInstrument.activeLeaseRemainingSeconds == 0 {
            return false
        }
        return isSleepHoldActive || (MacHardwareProfile.current.isDesktop && localInstrument.nativePowerAssertionActive)
    }

    /// 供宿主权限引导中心主动刷新 SleepHold 状态。
    @discardableResult
    public func refreshSleepHold() async -> Bool {
        await sleepHold.refresh()
    }

    /// 启动轮询。周期稳定（sleep 不计入 IPC 耗时），连续失败时指数退避拉长间隔，
    /// 恢复成功后立即回到 base 周期。在 `applicationDidFinishLaunching` 或 `.onAppear` 调。
    ///
    /// 退避只跟 Sentinel 结果：SleepHold 是可选服务，其不可用不应拖慢
    /// 主状态（Sentinel/告警）刷新——否则无 SleepHold 的机器状态 UI 长期停留在 30s 周期。
    public func startPolling() {
        pollTask?.cancel()
        // 后台可能在引导中才开启，先让首轮身份读取和配对二维码使用同一份本机配置。
        config.load()
        pollTask = Task { [weak self] in
            var consecutiveFailures = 0
            while !Task.isCancelled {
                let tickStart = ContinuousClock.now
                let sentinelOk = await self?.refreshAll() ?? false
                if sentinelOk {
                    consecutiveFailures = 0
                } else {
                    consecutiveFailures += 1
                }
                // 退避：连续失败时每次翻倍，上限 maxPollInterval；成功立即回 base。
                var interval = Self.basePollInterval
                if consecutiveFailures > 0 {
                    let backoffShift = min(consecutiveFailures - 1, 10) // 最多 2^10 ≈ 17min
                    interval = Self.basePollInterval &<< backoffShift
                    if interval > Self.maxPollInterval || interval < Self.basePollInterval {
                        interval = Self.maxPollInterval
                    }
                }
                // 减去本 tick 已耗时的 IPC 时间，保证周期稳定（不短于 0）。
                let elapsed = ContinuousClock.now - tickStart
                let elapsedNs = UInt64(elapsed.components.seconds) * 1_000_000_000
                    + UInt64(elapsed.components.attoseconds / 1_000_000_000)
                if elapsedNs < interval {
                    let remaining = interval - elapsedNs
                    try? await Task.sleep(nanoseconds: remaining)
                }
            }
        }
    }

    /// 停止轮询。
    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// 手动触发一次全量刷新。返回值只代表 Sentinel 是否成功（轮询退避依据）；
    /// SleepHold 失败不影响返回值（可选服务，见 startPolling 注释）。
    @discardableResult
    func refreshAll() async -> Bool {
        async let s = sentinels.refresh()
        async let h = sleepHold.refresh()
        async let l: Void = localInstrument.refreshFromHostAsync(deviceId: config.draft.deviceId)
        let (sentinelOk, _, _) = await (s, h, l)
        return sentinelOk
    }

    /// 宿主写入启动检查诊断：非空 message 生成 danger 级诊断，空则清空。
    /// 由 `MaintenanceHostInjections` 在 `runStartupChecks` 后调用。
    public func setStartupDiagnostic(message: String?) {
        if let message, !message.isEmpty {
            startupDiagnostic = Diagnostic(level: .danger, message: message)
        } else {
            startupDiagnostic = nil
        }
    }
}
