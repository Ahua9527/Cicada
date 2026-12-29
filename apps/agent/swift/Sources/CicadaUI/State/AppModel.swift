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
    /// 缓存的系统锁屏态（由 `DistributedNotificationCenter` 即时驱动 + 后台轮询异步校验），
    /// 彻底消除 SwiftUI `body` 内高频调用 `CGSessionCopyCurrentDictionary()` 的 WindowServer Mach IPC。
    @Published public private(set) var isScreenLocked: Bool = false

    private var pollTask: Task<Void, Never>?
    private var isPollingActive: Bool = false
    private var visibleSurfaceCount: Int = 0
    private var screenLockObservers: [NSObjectProtocol] = []

    /// 有可见界面（控制中心 / 菜单栏）时的轮询基础周期（3s）。
    internal static let visiblePollInterval: UInt64 = 3_000_000_000
    /// 后台无可见界面（`.accessory` 常驻）时的低功耗轮询周期（30s）。
    internal static let hiddenPollInterval: UInt64 = 30_000_000_000
    /// 有可见界面时的失败退避上限（6s），确保开启后台服务后快速收敛且无需视图内冗余 2s 轮询。
    internal static let maxVisibleBackoffInterval: UInt64 = 6_000_000_000
    /// 退避上限，避免无限拉长。
    internal static let maxPollInterval: UInt64 = 30_000_000_000

    public var hasVisibleSurface: Bool {
        visibleSurfaceCount > 0
    }

    internal var activePollIntervalNs: UInt64 {
        hasVisibleSurface ? Self.visiblePollInterval : Self.hiddenPollInterval
    }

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

        installScreenLockObservers()
    }

    deinit {
        let center = DistributedNotificationCenter.default()
        for observer in screenLockObservers {
            center.removeObserver(observer)
        }
    }

    private func installScreenLockObservers() {
        let center = DistributedNotificationCenter.default()
        let lockedObserver = center.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !self.isScreenLocked {
                    self.isScreenLocked = true
                }
            }
        }
        let unlockedObserver = center.addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isScreenLocked {
                    self.isScreenLocked = false
                }
            }
        }
        screenLockObservers = [lockedObserver, unlockedObserver]
    }

    /// 供 `ControlCenterRoot` / `MenuBarDropdown` 在 `.onAppear` 注册可见界面：
    /// 从隐藏切到可见时立即刷新状态并切回 3s 活跃周期。
    public func registerVisibleSurface() {
        let wasHidden = (visibleSurfaceCount == 0)
        visibleSurfaceCount += 1
        guard wasHidden else { return }
        if isPollingActive {
            restartPollLoop()
        } else {
            Task { [weak self] in
                await self?.refreshScreenLockedAsync()
            }
        }
    }

    /// 供 `ControlCenterRoot` / `MenuBarDropdown` 在 `.onDisappear` 注销可见界面：
    /// 全部界面关闭后自动降频到 30s 后台低功耗周期。
    public func unregisterVisibleSurface() {
        visibleSurfaceCount = max(0, visibleSurfaceCount - 1)
    }

    internal func refreshScreenLockedAsync() async {
        let locked = await Task.detached(priority: .utility) {
            MacSession.isScreenLocked == true
        }.value
        if isScreenLocked != locked {
            isScreenLocked = locked
        }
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

    /// 启动轮询。周期按可见性自适应（可见 UI 时 3s，后台 `.accessory` 隐藏时 30s），
    /// 连续失败时指数退避拉长间隔，恢复成功后立即回到基础周期。在 `applicationDidFinishLaunching` 或 `.onAppear` 调。
    ///
    /// 退避只跟 Sentinel 结果：SleepHold 是可选服务，其不可用不应拖慢
    /// 主状态（Sentinel/告警）刷新——否则无 SleepHold 的机器状态 UI 长期停留在 30s 周期。
    public func startPolling() {
        isPollingActive = true
        // 仅在尚未落盘或磁盘文件发生变化时加载配置，避免紧跟 `ConfigModel.init()` 后的重复主线程磁盘读取。
        if !config.hasLoadedConfigFromDisk {
            config.load()
        }
        restartPollLoop()
    }

    private func restartPollLoop() {
        pollTask?.cancel()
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
                let isVisible = self?.hasVisibleSurface ?? false
                let baseInterval = isVisible ? Self.visiblePollInterval : Self.hiddenPollInterval
                let maxInterval = isVisible ? Self.maxVisibleBackoffInterval : Self.maxPollInterval
                // 退避：连续失败时每次翻倍，上限 maxInterval；成功立即回 baseInterval。
                var interval = baseInterval
                if consecutiveFailures > 0 {
                    let backoffShift = min(consecutiveFailures - 1, 10)
                    interval = baseInterval &<< backoffShift
                    if interval > maxInterval || interval < baseInterval {
                        interval = maxInterval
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
        isPollingActive = false
        pollTask?.cancel()
        pollTask = nil
    }

    /// 手动触发一次全量刷新。返回值只代表 Sentinel 是否成功（轮询退避依据）；
    /// SleepHold 失败不影响返回值（可选服务，见 startPolling 注释）。
    @discardableResult
    func refreshAll() async -> Bool {
        if !localInstrument.isLocalDaemonReady {
            await config.loadIfChangedAsync()
        }
        async let s = sentinels.refresh()
        async let h = sleepHold.refresh()
        async let l: Void = localInstrument.refreshFromHostAsync(deviceId: config.draft.deviceId)
        async let locked = Task.detached(priority: .utility) {
            MacSession.isScreenLocked == true
        }.value
        let (sentinelOk, _, _, nextLocked) = await (s, h, l, locked)
        if isScreenLocked != nextLocked {
            isScreenLocked = nextLocked
        }
        return sentinelOk
    }

    /// 宿主写入启动检查诊断：非空 message 生成 danger 级诊断，空则清空。
    /// 由 `MaintenanceHostInjections` 在 `runStartupChecks` 后调用。
    public func setStartupDiagnostic(message: String?) {
        let next: Diagnostic? = if let message, !message.isEmpty {
            Diagnostic(level: .danger, message: message)
        } else {
            nil
        }
        if startupDiagnostic != next {
            startupDiagnostic = next
        }
    }
}
