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
            guard !isLoading, oldValue != sentry else { return }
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
    private var lastConfigFileSignature: FileStatSignature?
    private var lastSentryFileSignature: FileStatSignature?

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

        if let loadedDraft = try? store.load() {
            self.draft = loadedDraft
            self.lastConfigFileSignature = FileStatSignature.read(atPath: store.configPath())
        } else {
            self.draft = .defaultConfig()
            self.lastConfigFileSignature = nil
        }

        self.sentry = sentryStore.load()
        self.lastSentryFileSignature = FileStatSignature.read(atPath: sentryStore.filePath)
    }

    /// 配置文件是否已从磁盘加载且当前文件签名未变（供 `AppModel.startPolling()` 跳过刚 `init()` 完的重复加载）。
    internal var hasLoadedConfigFromDisk: Bool {
        guard let lastSig = lastConfigFileSignature else { return false }
        return FileStatSignature.read(atPath: store.configPath()) == lastSig
    }

    /// 加载双轨配置（按 `stat(2)` 签名跳过未变化文件的磁盘读取，并对 `@Published` 做等值保护，
    /// 避免重复加载触发冗余 `objectWillChange`；若防抖写盘尚未完成则保留内存最新状态）。
    public func load() {
        isLoading = true
        defer { isLoading = false }

        let configPath = store.configPath()
        let currentConfigSig = FileStatSignature.read(atPath: configPath)
        if currentConfigSig == nil || currentConfigSig != lastConfigFileSignature {
            do {
                let loadedDraft = try store.initializeLocalDefaultIfNeeded()
                lastConfigFileSignature = FileStatSignature.read(atPath: configPath)
                if !Self.areEqual(draft, loadedDraft) {
                    draft = loadedDraft
                }
            } catch {
                let nextErr: SaveState = .err("无法读取本机连接配置")
                if connectionSaveState != nextErr {
                    connectionSaveState = nextErr
                }
            }
        }

        if saveSentryTask == nil && sentrySaveState != .saving {
            let sentryPath = sentryStore.filePath
            let currentSentrySig = FileStatSignature.read(atPath: sentryPath)
            if currentSentrySig == nil || currentSentrySig != lastSentryFileSignature {
                let loadedSentry = sentryStore.load()
                lastSentryFileSignature = FileStatSignature.read(atPath: sentryPath)
                if sentry != loadedSentry {
                    sentry = loadedSentry
                }
            }
        }
    }

    /// 后台按文件 `stat(2)` 签名增量刷新配置（零主线程磁盘 I/O，未变更时零 `@Published` 发射）。
    internal func loadIfChangedAsync() async {
        let shouldCheckSentry = (saveSentryTask == nil && sentrySaveState != .saving)
        let configPath = store.configPath()
        let sentryPath = sentryStore.filePath
        let prevConfigSig = lastConfigFileSignature
        let prevSentrySig = lastSentryFileSignature
        let storeBox = UncheckedSendableBox(value: store)
        let sentryStore = self.sentryStore

        struct AsyncLoadResult: @unchecked Sendable {
            let draftResult: Result<CicadaConfig, Error>?
            let configSig: FileStatSignature?
            let sentryValue: SentryConfiguration?
            let sentrySig: FileStatSignature?
        }

        let result = await Task.detached(priority: .utility) { () -> AsyncLoadResult in
            var draftResult: Result<CicadaConfig, Error>?
            var nextConfigSig = prevConfigSig
            let currentConfigSig = FileStatSignature.read(atPath: configPath)
            if currentConfigSig == nil || currentConfigSig != prevConfigSig {
                do {
                    let loaded = try storeBox.value.initializeLocalDefaultIfNeeded()
                    draftResult = .success(loaded)
                    nextConfigSig = FileStatSignature.read(atPath: configPath)
                } catch {
                    draftResult = .failure(error)
                }
            }

            var nextSentry: SentryConfiguration?
            var nextSentrySig = prevSentrySig
            if shouldCheckSentry {
                let currentSentrySig = FileStatSignature.read(atPath: sentryPath)
                if currentSentrySig == nil || currentSentrySig != prevSentrySig {
                    nextSentry = sentryStore.load()
                    nextSentrySig = FileStatSignature.read(atPath: sentryPath)
                }
            }

            return AsyncLoadResult(
                draftResult: draftResult,
                configSig: nextConfigSig,
                sentryValue: nextSentry,
                sentrySig: nextSentrySig
            )
        }.value

        isLoading = true
        defer { isLoading = false }

        if let draftResult = result.draftResult {
            switch draftResult {
            case let .success(loadedDraft):
                lastConfigFileSignature = result.configSig
                if !Self.areEqual(draft, loadedDraft) {
                    draft = loadedDraft
                }
            case .failure:
                let nextErr: SaveState = .err("无法读取本机连接配置")
                if connectionSaveState != nextErr {
                    connectionSaveState = nextErr
                }
            }
        }

        if let loadedSentry = result.sentryValue,
           saveSentryTask == nil,
           sentrySaveState != .saving
        {
            lastSentryFileSignature = result.sentrySig
            if sentry != loadedSentry {
                sentry = loadedSentry
            }
        }
    }

    /// 只更新远程地址与开关，保留后台生成的设备身份。
    public func saveConnection(relayURL: String? = nil) async {
        if connectionSaveState != .saving {
            connectionSaveState = .saving
        }
        do {
            var latest = store.exists() ? try store.load() : draft
            let trimmedURL = (relayURL ?? draft.relayURL).trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedURL.isEmpty {
                latest.relayURL = "https://example.com"
                latest.autoConnect = false
            } else {
                latest.relayURL = trimmedURL
                latest.autoConnect = !latest.isPlaceholderRelayURL
            }
            try store.save(latest)
            lastConfigFileSignature = FileStatSignature.read(atPath: store.configPath())
            if !Self.areEqual(draft, latest) {
                draft = latest
            }

            if let daemonClient {
                let reloadResult: Result<DaemonControlResponse, Error> = await Task.detached(priority: .userInitiated) {
                    do {
                        return .success(try daemonClient.relayConfigReload())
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
        } catch let error as CicadaError {
            connectionSaveState = .err(error.description)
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
        if sentrySaveState != .saving {
            sentrySaveState = .saving
        }
        let snapshot = sentry
        let store = sentryStore
        do {
            let nextSig = try await Task.detached(priority: .utility) { () -> FileStatSignature? in
                try store.save(snapshot)
                return FileStatSignature.read(atPath: store.filePath)
            }.value
            lastSentryFileSignature = nextSig
            if sentrySaveState != .ok {
                sentrySaveState = .ok
            }
        } catch {
            let nextErr: SaveState = .err(error.localizedDescription)
            if sentrySaveState != nextErr {
                sentrySaveState = nextErr
            }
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
        lastSentryFileSignature = FileStatSignature.read(atPath: sentryStore.filePath)
    }

    private static func areEqual(_ lhs: CicadaConfig, _ rhs: CicadaConfig) -> Bool {
        lhs.relayURL == rhs.relayURL
            && lhs.deviceId == rhs.deviceId
            && lhs.autoConnect == rhs.autoConnect
            && lhs.showNotifications == rhs.showNotifications
            && lhs.enableAutoReconnect == rhs.enableAutoReconnect
            && lhs.reconnectInterval == rhs.reconnectInterval
            && lhs.heartbeatInterval == rhs.heartbeatInterval
            && lhs.connectionTimeout == rhs.connectionTimeout
    }
}
