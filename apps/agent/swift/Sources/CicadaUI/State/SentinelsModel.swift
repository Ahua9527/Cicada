import CicadaIPC
import Foundation

/// 连接 sentinel IPC，轮询状态，映射到展示模型。
@MainActor
final class SentinelsModel: ObservableObject {
    @Published private(set) var state: SentinelState = .idle
    @Published private(set) var readiness: [ReadinessItem] = []
    @Published private(set) var diagnostic: Diagnostic?
    @Published private(set) var activeTriggerCount: Int = 0
    @Published private(set) var lastSnapshot: SentinelStatusSnapshot?

    private let client: UdsSentinelControlClient
    private let statusProvider: () async throws -> SentinelControlResponse
    private let inProcessStatusProvider: (@MainActor () -> SentinelStatusSnapshot?)?
    private var lastAppliedTriggersOn: Bool?
    private var lastAppliedNotifOn: Bool?
    private var lastAppliedTriggerCount: Int?
    fileprivate weak var configProvider: ConfigModel?

    init(
        client: UdsSentinelControlClient = .init(),
        statusProvider: (() async throws -> SentinelControlResponse)? = nil,
        inProcessStatusProvider: (@MainActor () -> SentinelStatusSnapshot?)? = nil
    ) {
        self.client = client
        self.statusProvider = statusProvider ?? { try await client.statusAsync() }
        self.inProcessStatusProvider = inProcessStatusProvider
    }

    /// 轮询刷新状态。优先读取同进程直连快照（零 socket / 零 JSON / 零线程切换），
    /// 返回 `nil` 时无缝回退到 `sentinel.sock` UDS 轮询。
    /// - Returns: 是否成功拿到 sentinel 响应（用于轮询退避）。
    @discardableResult
    func refresh() async -> Bool {
        if let snap = inProcessStatusProvider?() {
            applySnapshot(snap)
            return true
        }
        do {
            let resp = try await statusProvider()
            if let snap = resp.status {
                applySnapshot(snap)
            } else {
                // snap 为 nil：清空陈旧状态，避免 UI 展示与真实状态不一致。
                clearSnapshot(diagnostic: nil)
            }
            return true
        } catch {
            // 与 snap 为 nil 的分支一致清空陈旧状态：连接失败后继续展示上一次
            // 成功的快照/就绪项/触发数会让 Overview 与菜单栏把过期状态当实时。
            clearSnapshot(diagnostic: Diagnostic(level: .warn, message: "守护服务暂未响应: " + error.localizedDescription))
            return false
        }
    }

    private func applySnapshot(_ snap: SentinelStatusSnapshot) {
        let triggersOn = configProvider?.sentry.hasTriggerEnabled ?? false
        let notifOn = configProvider?.sentry.hasNotificationEnabled ?? false
        let triggerCount = configProvider?.sentry.enabledTriggerCount ?? 0
        if lastSnapshot == snap,
           lastAppliedTriggersOn == triggersOn,
           lastAppliedNotifOn == notifOn,
           lastAppliedTriggerCount == triggerCount
        {
            return
        }
        lastSnapshot = snap
        lastAppliedTriggersOn = triggersOn
        lastAppliedNotifOn = notifOn
        lastAppliedTriggerCount = triggerCount
        let nextState = SnapshotMapper.toState(snap)
        if state != nextState { state = nextState }
        let nextReadiness = SnapshotMapper.toReadiness(snap, triggersOn: triggersOn, notifOn: notifOn)
        if readiness != nextReadiness { readiness = nextReadiness }
        let nextDiag = SnapshotMapper.toDiagnostic(snap)
        if diagnostic != nextDiag {
            diagnostic = nextDiag
        }
        if activeTriggerCount != triggerCount { activeTriggerCount = triggerCount }
    }

    private func clearSnapshot(diagnostic nextDiag: Diagnostic?) {
        lastAppliedTriggersOn = nil
        lastAppliedNotifOn = nil
        lastAppliedTriggerCount = nil
        if lastSnapshot != nil { lastSnapshot = nil }
        if !readiness.isEmpty { readiness = [] }
        if activeTriggerCount != 0 { activeTriggerCount = 0 }
        if state != .idle { state = .idle }
        if diagnostic != nextDiag {
            diagnostic = nextDiag
        }
    }

    /// 启动 sentinel。
    func start() async { _ = try? await client.startAsync() }
    /// 停止 sentinel。
    func stop() async { _ = try? await client.stopAsync() }
    /// 解锁 sentinel 警戒。
    func unlock() async { _ = try? await client.unlockAsync() }
}

/// 允许 AppModel 在 init 后注入 ConfigModel 弱引用。
extension SentinelsModel {
    func setConfigProvider(_ provider: ConfigModel) {
        configProvider = provider
    }
}