import CicadaUI
import Foundation

struct SentryDeviceSnapshot: Equatable {
    let lidClosed: Bool?
    let networkConnected: Bool
    let powerConnected: Bool

    static func current() -> SentryDeviceSnapshot {
        .init(
            lidClosed: DeviceCheck.isMacLidClosed(),
            networkConnected: DeviceCheck.isConnectedToWirelessNetwork(),
            powerConnected: DeviceCheck.isConnectedToPower()
        )
    }

    /// 仅探测当前已开启且本机硬件支持的触发条件，跳过关闭项与台式机盒盖检查以降低轮询开销。
    static func current(
        for configuration: SentryConfiguration,
        isDesktop: Bool = MacHardwareProfile.current.isDesktop
    ) -> SentryDeviceSnapshot {
        .init(
            lidClosed: (configuration.sentryTriggersLidEnabled && !isDesktop)
                ? DeviceCheck.isMacLidClosed()
                : nil,
            networkConnected: configuration.sentryTriggersInternetEnabled
                ? DeviceCheck.isConnectedToWirelessNetwork()
                : true,
            powerConnected: configuration.sentryTriggersPowerEnabled
                ? DeviceCheck.isConnectedToPower()
                : true
        )
    }
}

actor SentryMonitorRuntime {
    enum State: Equatable {
        case idle
        case running
        case alarming
        case stopping
    }

    private let configuration: SentryConfiguration
    private let deviceSnapshotProvider: () -> SentryDeviceSnapshot
    private let onHeartbeatWithNextDelay: () async -> TimeInterval
    private let onAlarm: (String) async -> Void
    private let sleep: () async -> Void

    private var state: State = .idle
    private var task: Task<Void, Never>?
    private var lastSnapshot: SentryDeviceSnapshot?
    private var nextHeartbeatAt: ContinuousClock.Instant?

    init(
        configuration: SentryConfiguration,
        deviceSnapshotProvider: (() -> SentryDeviceSnapshot)? = nil,
        onHeartbeat: @escaping () async -> Void,
        onAlarm: @escaping (String) async -> Void,
        sleep: @escaping () async -> Void = {
            do {
                try await Task.sleep(for: .seconds(1), tolerance: .milliseconds(250))
            } catch {}
        }
    ) {
        self.configuration = configuration
        self.deviceSnapshotProvider = deviceSnapshotProvider ?? {
            SentryDeviceSnapshot.current(for: configuration)
        }
        self.onHeartbeatWithNextDelay = {
            await onHeartbeat()
            return 0
        }
        self.onAlarm = onAlarm
        self.sleep = sleep
    }

    init(
        configuration: SentryConfiguration,
        deviceSnapshotProvider: (() -> SentryDeviceSnapshot)? = nil,
        onHeartbeatWithNextDelay: @escaping () async -> TimeInterval,
        onAlarm: @escaping (String) async -> Void,
        sleep: @escaping () async -> Void = {
            do {
                try await Task.sleep(for: .seconds(1), tolerance: .milliseconds(250))
            } catch {}
        }
    ) {
        self.configuration = configuration
        self.deviceSnapshotProvider = deviceSnapshotProvider ?? {
            SentryDeviceSnapshot.current(for: configuration)
        }
        self.onHeartbeatWithNextDelay = onHeartbeatWithNextDelay
        self.onAlarm = onAlarm
        self.sleep = sleep
    }

    func start(loop: Bool = true) {
        guard state == .idle else { return }
        state = .running
        lastSnapshot = nil
        nextHeartbeatAt = nil

        guard loop else { return }
        startLoop()
    }

    func stop() async {
        guard state != .idle else { return }
        state = .stopping

        await cancelLoop()
        resetForIdle()
    }

    func unlockAlarm() {
        guard state == .alarming else { return }
        state = .running
    }

    func currentState() -> State {
        state
    }

    func tick() async {
        guard state == .running else { return }

        let now = ContinuousClock.now
        if nextHeartbeatAt == nil || now >= nextHeartbeatAt! {
            let nextDelay = await onHeartbeatWithNextDelay()
            if nextDelay > 0 {
                nextHeartbeatAt = ContinuousClock.now + .milliseconds(Int64((nextDelay * 1000).rounded()))
            } else {
                nextHeartbeatAt = nil
            }
        }
        guard state == .running else { return }

        guard let reason = nextAlarmReason() else { return }
        state = .alarming
        await onAlarm(reason)
    }

    private func runLoop() async {
        while !Task.isCancelled {
            await tick()
            await sleep()
        }
    }

    private func startLoop() {
        task = Task {
            await self.runLoop()
        }
    }

    private func cancelLoop() async {
        let task = self.task
        self.task = nil
        task?.cancel()
        _ = await task?.value
    }

    private func resetForIdle() {
        lastSnapshot = nil
        nextHeartbeatAt = nil
        state = .idle
    }

    private func nextAlarmReason() -> String? {
        let snapshot = deviceSnapshotProvider()
        defer { lastSnapshot = snapshot }

        guard let lastSnapshot else { return nil }

        if configuration.sentryTriggersLidEnabled,
           lastSnapshot.lidClosed == false,
           snapshot.lidClosed == true
        {
            return String(localized: "Mac Lid Closed")
        }

        if configuration.sentryTriggersInternetEnabled,
           lastSnapshot.networkConnected,
           !snapshot.networkConnected
        {
            return String(localized: "Network Disconnected")
        }

        if configuration.sentryTriggersPowerEnabled,
           lastSnapshot.powerConnected,
           !snapshot.powerConnected
        {
            return String(localized: "Power Disconnected")
        }

        return nil
    }
}
