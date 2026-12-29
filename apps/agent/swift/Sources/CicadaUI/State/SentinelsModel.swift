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
    fileprivate weak var configProvider: ConfigModel?

    init(client: UdsSentinelControlClient = .init(), statusProvider: (() async throws -> SentinelControlResponse)? = nil) {
        self.client = client
        self.statusProvider = statusProvider ?? { try await client.statusAsync() }
    }

    /// 轮询刷新状态。连接失败时设为 idle 并生成诊断警告。
    /// - Returns: 是否成功拿到 sentinel 响应（用于轮询退避）。
    @discardableResult
    func refresh() async -> Bool {
        do {
            let resp = try await statusProvider()
            if let snap = resp.status {
                let nextState = SnapshotMapper.toState(snap)
                let triggersOn = configProvider?.sentry.hasTriggerEnabled ?? false
                let notifOn = configProvider?.sentry.hasNotificationEnabled ?? false
                let nextReadiness = SnapshotMapper.toReadiness(snap, triggersOn: triggersOn, notifOn: notifOn)
                let nextDiagnostic = SnapshotMapper.toDiagnostic(snap)
                let nextTriggerCount = configProvider?.sentry.enabledTriggerCount ?? 0

                if lastSnapshot != snap { lastSnapshot = snap }
                if state != nextState { state = nextState }
                if readiness != nextReadiness { readiness = nextReadiness }
                if diagnostic != nextDiagnostic { diagnostic = nextDiagnostic }
                if activeTriggerCount != nextTriggerCount { activeTriggerCount = nextTriggerCount }
            } else {
                // snap 为 nil：清空陈旧状态，避免 UI 展示与真实状态不一致。
                if lastSnapshot != nil { lastSnapshot = nil }
                if !readiness.isEmpty { readiness = [] }
                if diagnostic != nil { diagnostic = nil }
                if activeTriggerCount != 0 { activeTriggerCount = 0 }
                if state != .idle { state = .idle }
            }
            return true
        } catch {
            // 与 snap 为 nil 的分支一致清空陈旧状态：连接失败后继续展示上一次
            // 成功的快照/就绪项/触发数会让 Overview 与菜单栏把过期状态当实时。
            let nextDiagnostic = Diagnostic(level: .warn, message: "守护服务暂未响应: " + error.localizedDescription)
            if lastSnapshot != nil { lastSnapshot = nil }
            if !readiness.isEmpty { readiness = [] }
            if activeTriggerCount != 0 { activeTriggerCount = 0 }
            if state != .idle { state = .idle }
            if diagnostic != nextDiagnostic { diagnostic = nextDiagnostic }
            return false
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