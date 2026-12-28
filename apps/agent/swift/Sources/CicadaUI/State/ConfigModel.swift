import CicadaCore
import CicadaIPC
import Foundation

/// 聚合 `CicadaConfig`（连接层）+ `SentryConfiguration`（防护层）双轨配置。
@MainActor
public final class ConfigModel: ObservableObject {
    /// 连接层编辑态。
    @Published public var draft: CicadaConfig
    /// 防护层编辑态。
    @Published public var sentry: SentryConfiguration {
        didSet {
            guard !isLoading else { return }
            scheduleSentrySave()
        }
    }
    /// 连接层保存状态。
    @Published public private(set) var connectionSaveState: SaveState = .idle
    /// 防护层保存状态。
    @Published public private(set) var sentrySaveState: SaveState = .idle

    public enum SaveState: Equatable {
        case idle
        case saving
        case ok
        case err(String)
    }

    private let store: ConfigStore            // ~/.cicada/config.json
    private let sentryStore: SentryConfigStore // ~/.cicada/sentry-config.json
    private let daemonClient: UdsDaemonControlClient?
    private var isLoading = false

    /// 防抖用保存任务：连续 Toggle 时合并为一次落盘。
    private var saveSentryTask: Task<Void, Never>?
    /// 防抖间隔：避免高频 Toggle 期间反复写盘。
    private let saveSentryDebounce: UInt64 = 150_000_000 // 150ms

    public init(
        store: ConfigStore = .init(),
        sentryStore: SentryConfigStore = .init(),
        daemonClient: UdsDaemonControlClient? = nil
    ) {
        self.store = store
        self.sentryStore = sentryStore
        self.daemonClient = daemonClient
        self.draft = (try? store.load()) ?? .defaultConfig()
        self.sentry = sentryStore.load()
    }

    /// 加载双轨配置（若用户刚修改离席守护开关且防抖写盘尚未完成，保留内存最新状态避免被 2s 轮询覆盖）。
    public func load() {
        isLoading = true
        defer { isLoading = false }
        draft = (try? store.load()) ?? .defaultConfig()
        if saveSentryTask == nil && sentrySaveState != .saving {
            sentry = sentryStore.load()
        }
    }

    /// 保存连接层配置。
    ///
    /// 写盘前重载盘上最新配置，合并用户编辑的 `relayURL` 与 `autoConnect`（填入真实地址自动开启，
    /// 留空或占位地址自动关闭），落盘后通知 daemon 热重载并按需携带一次性注册码立即连接。
    public func saveConnection(enrollmentCode: String? = nil) async {
        connectionSaveState = .saving
        do {
            var latest = (try? store.load()) ?? draft
            let (trimmedURL, invitationCode) = CicadaConfig.parseRelayAddress(draft.relayURL)
            if trimmedURL.isEmpty {
                latest.relayURL = "https://example.com"
                latest.autoConnect = false
            } else {
                latest.relayURL = trimmedURL
                latest.autoConnect = !latest.isPlaceholderRelayURL
            }
            try store.save(latest)
            draft = latest

            if let daemonClient {
                let code = invitationCode ?? enrollmentCode?.trimmingCharacters(in: .whitespacesAndNewlines)
                let reloadResult: Result<DaemonControlResponse, Error> = await Task.detached(priority: .userInitiated) {
                    do {
                        return .success(try daemonClient.relayConfigReload(enrollmentCode: code))
                    } catch {
                        return .failure(error)
                    }
                }.value
                switch reloadResult {
                case let .success(resp) where resp.ok:
                    connectionSaveState = .ok
                case let .success(resp):
                    connectionSaveState = .err(resp.error ?? "远程地址已保存，但后台服务重载失败")
                case .failure:
                    connectionSaveState = .err("远程地址已保存，但无法连接后台服务（请先开启后台服务后再试）")
                }
            } else {
                connectionSaveState = .ok
            }
        } catch {
            connectionSaveState = .err(error.localizedDescription)
        }
    }

    /// 防抖调度落盘：取消上一个未执行的写盘任务再起新的。
    /// didSet 频繁触发时（连续 Toggle），仅最后一次真正写盘。
    private func scheduleSentrySave() {
        saveSentryTask?.cancel()
        saveSentryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: self?.saveSentryDebounce ?? 0)
            guard !Task.isCancelled, let self else { return }
            await self.persistSentry()
            if !Task.isCancelled {
                self.saveSentryTask = nil
            }
        }
    }

    /// 实际落盘：把同步 I/O 移到 `Task.detached`，主线程不阻塞。
    private func persistSentry() async {
        sentrySaveState = .saving
        let snapshot = sentry
        let store = sentryStore
        do {
            try await Task.detached(priority: .utility) {
                try store.save(snapshot)
            }.value
            sentrySaveState = .ok
        } catch {
            sentrySaveState = .err(error.localizedDescription)
        }
    }

    /// 用户从设置页重试最近一次失败的防护配置写入。
    func retrySentrySave() async {
        saveSentryTask?.cancel()
        saveSentryTask = nil
        await persistSentry()
    }

    /// 退出前同步刷盘：取消防抖任务并立即同步落盘，避免在 150ms 防抖窗口内退出丢失改动。
    /// `applicationWillTerminate` 调用——此时进程即将退出，不再走 `Task.detached` 异步写盘。
    public func flushPendingSentrySave() {
        saveSentryTask?.cancel()
        saveSentryTask = nil
        try? sentryStore.save(sentry)
    }
}
