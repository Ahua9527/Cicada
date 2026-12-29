import Foundation
import Network
import CicadaCore
import CicadaIPC
import CicadaSystem

public protocol CommandExecuting {
    func execute(command rawCommand: String) -> CommandExecutionResult
    func execute(command rawCommand: String, params: [String: String]) -> CommandExecutionResult
}

public protocol NotifierSending {
    func notifyQuick(
        source: String,
        level: NotificationLevel,
        title: String,
        message: String?,
        durationMs: Int?
    ) -> NotifyResponse
}

extension MacOSCommandGateway: CommandExecuting {
    public func execute(command rawCommand: String, params: [String: String]) -> CommandExecutionResult {
        execute(command: rawCommand, params: params as [String: Any])
    }
}
extension UdsNotifier: NotifierSending {}

public enum RelayConnectionState: String, Codable {
    case idle
    case waitingForPairing = "waiting_for_pairing"
    case connecting
    case connected
    case reconnectWait = "reconnect_wait"
    case stopped
}

private struct DaemonRuntimeEffectiveConfig: Codable {
    let autoConnect: Bool
    let showNotifications: Bool
    let enableAutoReconnect: Bool
    let reconnectInterval: Int
    let heartbeatInterval: Int
    let connectionTimeout: Int
}

private struct DaemonRuntimeSnapshot: Codable {
    let mode: String
    let connectionState: String
    let updatedAt: Int64
    let lastRttMs: Int?
    let lastHttpStatus: Int?
    let lastError: String?
    let publicKeyFingerprint: String?
    let effectiveConfig: DaemonRuntimeEffectiveConfig
    let nativeCapabilities: NativeCapabilitySnapshot?
}

public final class RelayDaemonService: NSObject {
    private struct PersistedSnapshotKey: Equatable {
        let mode: String
        let connectionState: RelayConnectionState
        let deviceId: String
        let lastHttpStatus: Int?
        let lastError: String?
        let publicKeyFingerprint: String?
        let hasRtt: Bool
        let autoConnect: Bool
        let showNotifications: Bool
        let enableAutoReconnect: Bool
        let reconnectInterval: Int
        let heartbeatInterval: Int
        let connectionTimeout: Int
    }

    private static let steadyStatePersistIntervalSeconds: TimeInterval = 300.0

    private var config: CicadaConfig
    private let commandGateway: any CommandExecuting
    private let notifier: any NotifierSending
    private let identityStore: RelayIdentityStore
    private let clientGrantStore: ClientGrantStore
    private let statePath: String
    private let stateLock = NSLock()
    private let commandQueue = DispatchQueue(label: "com.cicada.relay.command-exec", qos: .userInitiated, attributes: .concurrent)
    private let logQueue = DispatchQueue(label: "com.cicada.relay.log", qos: .utility)
    private let notifyQueue = DispatchQueue(label: "com.cicada.relay.notify", qos: .utility)
    private let networkMonitorQueue = DispatchQueue(label: "com.cicada.relay.network-monitor", qos: .utility)

    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var pathMonitor: NWPathMonitor?
    private var lastPathSatisfied: Bool?
    private var lastInterfaceSignature: String?
    private var identity: RelayIdentity?
    private var liveSessionId: String?
    private var pendingEnrollmentCode: String?
    private var lastHttpStatus: Int?
    private var lastError: String?
    private var lastSnapshotUpdatedAtMs: Int64?
    private var pingTimer: DispatchSourceTimer?
    private var healthTimer: DispatchSourceTimer?
    private var reconnectWorkItem: DispatchWorkItem?
    private var reconnectAttempts = 0
    private var lastPongAt = Date.distantPast
    private var lastPersistedKey: PersistedSnapshotKey?
    private var lastPersistedAt = Date.distantPast
    /// 最近一次 ping/pong 实测往返延迟（毫秒）。
    public private(set) var lastRttMs: Int?
    /// 已发出但未收到 pong 的 ping 时刻；nil 表示无未完成心跳。
    private var awaitingPongSince: Date?
    private var isStopping = false
    public private(set) var connectionState: RelayConnectionState = .stopped
#if DEBUG
    private var debugOutgoingMessagesStorage: [String] = []
#endif

    public init(
        config: CicadaConfig,
        commandGateway: any CommandExecuting,
        notifier: any NotifierSending,
        identityStore: RelayIdentityStore = RelayIdentityStore(),
        clientGrantStore: ClientGrantStore = ClientGrantStore(),
        enrollmentCode: String? = ProcessInfo.processInfo.environment["CICADA_ENROLLMENT_CODE"],
        statePath: String = RuntimePaths.daemonStatePath
    ) {
        self.config = config
        self.commandGateway = commandGateway
        self.notifier = notifier
        self.identityStore = identityStore
        self.clientGrantStore = clientGrantStore
        self.statePath = statePath
        let trimmed = enrollmentCode?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.pendingEnrollmentCode = (trimmed?.isEmpty == false) ? trimmed : nil
        super.init()
    }

    private var currentConfig: CicadaConfig {
        stateLock.withLock { config }
    }

    public var publicKeyFingerprint: String? {
        let (cachedIdentity, cfg) = stateLock.withLock { (identity, config) }
        if let cachedIdentity {
            return cachedIdentity.publicKeyFingerprint
        }
        return (try? identityStore.loadOrCreate(identityId: cfg.deviceId))?.publicKeyFingerprint
    }

    public var mode: String {
        activeRelayURL == nil ? "idle" : "connected"
    }

    public var activeRelayURL: String? { currentConfig.activeRelayURL }

    public func start() {
        let cfg: CicadaConfig = stateLock.withLock {
            isStopping = false
            return config
        }
        startNetworkMonitorIfNeeded()
        if cfg.activeRelayURL != nil {
            connect()
            return
        }

        transition(
            to: .idle,
            reason: cfg.isPlaceholderRelayURL ? "placeholder_relay_url" : "auto_connect_disabled"
        )
    }

    /// 重载地址后按已保存的配对重新连接。旧版 CLI 传入的凭据仅驻留内存。
    public func reloadConfiguration(_ newConfig: CicadaConfig, enrollmentCode: String? = nil) {
        let (oldTask, oldSession): (URLSessionWebSocketTask?, URLSession?) = stateLock.withLock {
            reconnectWorkItem?.cancel()
            reconnectWorkItem = nil
            pingTimer?.cancel()
            pingTimer = nil
            healthTimer?.cancel()
            healthTimer = nil
            awaitingPongSince = nil
            let prevTask = task
            let prevSession = session
            task = nil
            session = nil

            let relayURLChanged = config.relayURL != newConfig.relayURL
            config = newConfig
            reconnectAttempts = 0
            lastHttpStatus = nil
            lastError = nil
            if let trimmed = enrollmentCode?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                pendingEnrollmentCode = trimmed
            } else if relayURLChanged || enrollmentCode != nil {
                // 切换 Relay 地址或显式清空时清掉旧注册码，防止把旧服务器注册码泄露给新地址。
                pendingEnrollmentCode = nil
            }
            isStopping = false
            return (prevTask, prevSession)
        }
        oldTask?.cancel(with: .normalClosure, reason: nil)
        oldSession?.invalidateAndCancel()

        startNetworkMonitorIfNeeded()
        if newConfig.activeRelayURL != nil {
            connect()
        } else {
            stateLock.withLock { lastRttMs = nil }
            transition(
                to: .idle,
                reason: newConfig.isPlaceholderRelayURL ? "placeholder_relay_url" : "auto_connect_disabled"
            )
        }
    }

    public func stop() {
        let (oldTask, oldSession, monitor): (URLSessionWebSocketTask?, URLSession?, NWPathMonitor?) = stateLock.withLock {
            isStopping = true
            reconnectWorkItem?.cancel()
            reconnectWorkItem = nil
            pingTimer?.cancel()
            pingTimer = nil
            healthTimer?.cancel()
            healthTimer = nil
            let prevTask = task
            let prevSession = session
            let prevMonitor = pathMonitor
            task = nil
            session = nil
            pathMonitor = nil
            lastPathSatisfied = nil
            return (prevTask, prevSession, prevMonitor)
        }
        monitor?.cancel()
        oldTask?.cancel(with: .normalClosure, reason: nil)
        oldSession?.invalidateAndCancel()
        transition(to: .stopped, reason: "service_stopped")
    }

    private func startNetworkMonitorIfNeeded() {
        let shouldStart = stateLock.withLock { pathMonitor == nil }
        guard shouldStart else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let satisfied = path.status == .satisfied
            let interfaceSig = path.availableInterfaces.map(\.name).sorted().joined(separator: ",")
            enum PathAction {
                case reconnectNow
                case probeConnected
                case none
            }
            let action: PathAction = self.stateLock.withLock {
                let previouslySatisfied = self.lastPathSatisfied
                let previousSig = self.lastInterfaceSignature
                self.lastPathSatisfied = satisfied
                self.lastInterfaceSignature = interfaceSig
                guard satisfied,
                      !self.isStopping,
                      self.config.autoConnect,
                      !self.config.isPlaceholderRelayURL
                else {
                    return .none
                }
                if previouslySatisfied == false && self.connectionState == .reconnectWait {
                    self.reconnectWorkItem?.cancel()
                    self.reconnectWorkItem = nil
                    self.reconnectAttempts = 0
                    return .reconnectNow
                }
                // Wi-Fi 切换 / 休眠唤醒时接口变动可能维持 .satisfied 而不经过 .unsatisfied，立即发心跳探测半开死连接。
                if previousSig != nil && previousSig != interfaceSig && self.connectionState == .connected {
                    return .probeConnected
                }
                return .none
            }
            switch action {
            case .reconnectNow:
                Logger.info("RelayDaemon", "network path restored, reconnecting immediately")
                self.connect()
            case .probeConnected:
                Logger.info("RelayDaemon", "network interface changed while connected, probing socket")
                self.sendPing()
            case .none:
                break
            }
        }
        stateLock.withLock { pathMonitor = monitor }
        monitor.start(queue: networkMonitorQueue)
    }

    public func createClientGrant(
        name: String,
        clientId: String? = nil,
        commands: [String],
        ttlMs: Int64 = ClientGrantStore.defaultTtlMs,
        replaceExistingMatchingClient: Bool = false,
        existingToken: String? = nil
    ) throws -> ClientGrantCreateResult {
        let deviceId = currentConfig.deviceId
        let result = try clientGrantStore.create(
            deviceId: deviceId,
            name: name,
            clientId: clientId,
            commands: commands,
            ttlMs: ttlMs,
            replaceExistingMatchingClient: replaceExistingMatchingClient,
            existingToken: existingToken
        )
        // 授权已落盘。首次配对唤醒后台，连接成功后统一同步授权。
        let resume = stateLock.withLock {
            guard connectionState == .waitingForPairing || connectionState == .reconnectWait else { return false }
            reconnectWorkItem?.cancel()
            reconnectWorkItem = nil
            reconnectAttempts = 0
            lastHttpStatus = nil
            lastError = nil
            return true
        }
        if resume {
            connect()
        } else {
            for superseded in result.supersededGrants {
                sendGrantUpdate(state: "revoked", grant: superseded)
            }
            sendGrantUpdate(state: "active", grant: result.grant)
        }
        return result
    }

    public func listClientGrants() throws -> [ClientGrant] {
        try clientGrantStore.list()
    }

    public func revokeClientGrant(grantId: String) throws -> ClientGrant {
        let grant = try clientGrantStore.revoke(grantId: grantId)
        sendGrantUpdate(state: "revoked", grant: grant)
        return grant
    }

    public func executeLocalCommand(_ command: String) -> CommandExecutionResult {
        let result = commandGateway.execute(command: command)
        dispatchCommandPostActions(command: command, commandId: "daemon-control", result: result)
        return result
    }

    private func connect() {
        let snapshot: (CicadaConfig, String?)? = stateLock.withLock {
            guard !isStopping, task == nil, config.activeRelayURL != nil else { return nil }
            return (config, pendingEnrollmentCode)
        }
        guard let (currentConfig, code) = snapshot else { return }

        let identity: RelayIdentity
        let pairedClient: ClientGrant?
        do {
            let grants = try clientGrantStore.activeGrants().filter { $0.deviceId == currentConfig.deviceId }
            guard !grants.isEmpty || code != nil else {
                stateLock.withLock {
                    lastError = nil
                    lastHttpStatus = nil
                    lastRttMs = nil
                }
                transition(to: .waitingForPairing, reason: "no_active_clients")
                return
            }
            // 只有本机确认的配对才带 clientId。单独创建的 CLI 授权不能用于自助登记。
            pairedClient = grants.last { $0.clientId != nil }
            identity = try identityStore.loadOrCreate(identityId: currentConfig.deviceId)
            stateLock.withLock { self.identity = identity }
        } catch {
            Logger.error("RelayDaemon", "identity or grant load failed", data: ["error": String(describing: error)])
            scheduleReconnect(reason: "registration_load_failed")
            return
        }

        let liveSessionId = "live-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
        guard let request = RelayURLBuilder.buildAgentWebSocketRequest(
            config: currentConfig,
            liveSessionId: liveSessionId,
            identity: identity,
            enrollmentCode: code,
            pairedClient: pairedClient,
            displayName: Host.current().localizedName
        ) else {
            Logger.error("RelayDaemon", "invalid relayURL", data: ["relayURL": currentConfig.relayURL])
            scheduleReconnect(reason: "invalid_relay_url")
            return
        }

        let timeoutSeconds = max(5.0, Double(currentConfig.connectionTimeout) / 1000.0)
        let sessionConfig = URLSessionConfiguration.default
        sessionConfig.timeoutIntervalForRequest = timeoutSeconds
        // 绝不能把 timeoutIntervalForResource 设为短超时（Darwin 上它限定整条 WebSocket 连接总存活时长，
        // 设为 20s 会导致健康长连接每 20s 被 CFNetwork 强杀断连）。保留默认长连接上限（7 天）。
        sessionConfig.timeoutIntervalForResource = 7 * 24 * 60 * 60

        let newSession = URLSession(configuration: sessionConfig, delegate: self, delegateQueue: nil)
        let newTask = newSession.webSocketTask(with: request)
        let installed: Bool = stateLock.withLock {
            guard !isStopping, self.task == nil, config.activeRelayURL == currentConfig.activeRelayURL,
                  config.deviceId == currentConfig.deviceId else { return false }
            self.liveSessionId = liveSessionId
            self.session = newSession
            self.task = newTask
            return true
        }
        guard installed else {
            newTask.cancel()
            newSession.invalidateAndCancel()
            return
        }
        transition(to: .connecting, reason: "connect")

        // 仅在 didOpenWithProtocol 握手成功后再挂起 receive 循环，避免 HTTP 401/403/409 拒绝握手时
        // receive(.failure) 抢先触发 handleDisconnected 并吞掉 didCompleteWithError 中的状态码与清理逻辑。
        newTask.resume()
    }

    private func recordHandshakeHTTPRejectionIfPresent(for wsTask: URLSessionWebSocketTask) -> Int? {
        guard let httpResponse = wsTask.response as? HTTPURLResponse, httpResponse.statusCode >= 400 else {
            return nil
        }
        let status = httpResponse.statusCode
        let message: String
        switch status {
        case 401:
            message = "远程服务未接受自动登记，请检查服务地址和版本"
        case 403:
            message = "远程服务拒绝连接，请联系管理员核对设备授权"
        case 409:
            message = "远程连接发生冲突，正在重试"
        default:
            message = "Relay 握手被拒绝（HTTP \(status)）"
        }
        stateLock.withLock {
            self.lastHttpStatus = status
            self.lastError = message
            if status == 401 || status == 403 || status == 409 {
                // 清除已失效/被拒的注册码，避免退避重连时反复重放触发安全告警。
                self.pendingEnrollmentCode = nil
            }
        }
        Logger.warn("RelayDaemon", "websocket handshake rejected", data: ["httpStatus": String(status)])
        return status
    }

    private func startReceiveLoop(for activeTask: URLSessionWebSocketTask) {
        activeTask.receive { [weak self] result in
            guard let self else { return }
            let isCurrent = self.stateLock.withLock { self.task === activeTask }
            guard isCurrent else { return }

            switch result {
            case let .success(message):
                // 立即续挂下一次 receive，避免慢命令阻塞 WebSocket 心跳 pong 接收触发误断连。
                self.startReceiveLoop(for: activeTask)
                self.commandQueue.async { [weak self] in
                    self?.handleMessage(message)
                }
            case let .failure(error):
                if let status = self.recordHandshakeHTTPRejectionIfPresent(for: activeTask) {
                    self.handleDisconnected(reason: "http_\(status)", forTask: activeTask)
                    return
                }
                Logger.warn("RelayDaemon", "websocket receive failed", data: ["error": error.localizedDescription])
                self.handleDisconnected(reason: "receive_failed", forTask: activeTask)
            }
        }
    }

    private func handleMessage(_ message: URLSessionWebSocketTask.Message) {
        let raw: String
        switch message {
        case let .string(text):
            raw = text
        case let .data(data):
            raw = String(data: data, encoding: .utf8) ?? ""
        @unknown default:
            return
        }

        processRawMessage(raw)
    }

    private func processRawMessage(_ raw: String) {
        switch RelayMessageCodec.decodeIncoming(raw) {
        case .pong:
            let now = Date()
            stateLock.withLock {
                if let sentAt = awaitingPongSince {
                    lastRttMs = max(1, Int((now.timeIntervalSince(sentAt) * 1000.0).rounded()))
                }
                lastPongAt = now
                awaitingPongSince = nil
            }
            persistRuntimeSnapshot(force: false, now: now)

        case let .grantUpdateAck(acknowledgement):
            if !acknowledgement.accepted {
                Logger.warn(
                    "RelayDaemon",
                    "client grant update rejected",
                    data: ["code": acknowledgement.code]
                )
            }

        case let .controlCommand(incoming):
            processControlCommand(incoming)

        case .ignored:
            break
        }
    }

    private func processControlCommand(_ incoming: ControlRelayCommand) {
        let deviceId = currentConfig.deviceId
        let authorization = clientGrantStore.authorize(
            grantId: incoming.grantId,
            deviceId: deviceId,
            command: incoming.command
        )
        guard let params = MacOSCommandGateway.authorizedParameters(
            command: incoming.command, params: incoming.params, authorization: authorization
        ) else {
            sendControlResult(
                requestId: incoming.requestId,
                command: incoming.command,
                ok: false,
                success: false,
                message: authorization.error ?? "未获此操作的控制权",
                code: authorization.code ?? "command_not_allowed",
                error: authorization.error ?? "未获此操作的控制权"
            )
            return
        }

        let result = params.isEmpty
            ? commandGateway.execute(command: incoming.command)
            : commandGateway.execute(command: incoming.command, params: params)

        // 优先通过 WebSocket 立即回传控制结果，避免 UDS 通知弹窗或日志磁盘 I/O 阻塞命令尾延迟。
        sendControlResult(
            requestId: incoming.requestId,
            command: incoming.command,
            ok: result.success,
            success: result.success,
            message: result.message,
            data: result.data,
            code: result.success ? nil : "command_execution_failed",
            error: result.success ? nil : result.message
        )

        let commandId = incoming.requestId.isEmpty ? "control" : incoming.requestId
        dispatchCommandPostActions(command: incoming.command, commandId: commandId, result: result)
    }

    private func dispatchCommandPostActions(
        command: String,
        commandId: String,
        result: CommandExecutionResult
    ) {
        logQueue.async {
            if result.success {
                Logger.info(
                    "RelayDaemon",
                    "command executed",
                    data: ["command": command, "commandId": commandId, "message": result.message]
                )
            } else {
                Logger.error(
                    "RelayDaemon",
                    "command failed",
                    data: ["command": command, "commandId": commandId, "message": result.message]
                )
            }
        }
        guard currentConfig.showNotifications, command != RemoteCommand.status.rawValue else { return }
        let notifier = self.notifier
        notifyQueue.async { [weak self] in
            if let self, self.stateLock.withLock({ self.isStopping }) {
                return
            }
            let level: NotificationLevel = result.success ? .success : .error
            let title = NotificationTitles.command(command)
            _ = notifier.notifyQuick(
                source: "daemon",
                level: level,
                title: title,
                message: result.message,
                durationMs: 2500
            )
        }
    }

    private func sendControlResult(
        requestId: String,
        command: String,
        ok: Bool,
        success: Bool,
        message: String,
        data: [String: String]? = nil,
        code: String? = nil,
        error: String? = nil
    ) {
        guard let text = RelayMessageCodec.controlResult(
            requestId: requestId,
            command: command,
            ok: ok,
            success: success,
            message: message,
            data: data,
            code: code,
            error: error,
            sentAt: Int64(Date().timeIntervalSince1970 * 1000)
        ) else { return }
        sendRelayText(text)
    }

    private func handleConnected(forTask openedTask: URLSessionWebSocketTask? = nil) {
        let cfg: CicadaConfig = stateLock.withLock {
            reconnectAttempts = 0
            pendingEnrollmentCode = nil
            lastHttpStatus = nil
            lastError = nil
            lastPongAt = Date()
            awaitingPongSince = nil
            return config
        }
        if let openedTask {
            startReceiveLoop(for: openedTask)
        }
        startPingLoop()
        startHealthLoop(for: openedTask)
        transition(to: .connected, reason: "connected")
        publishActiveClientGrants()
        Logger.info("RelayDaemon", "connected", data: ["deviceId": cfg.deviceId])
        if cfg.showNotifications {
            let notifier = self.notifier
            let deviceId = cfg.deviceId
            notifyQueue.async { [weak self] in
                if let self, self.stateLock.withLock({ self.isStopping }) {
                    return
                }
                _ = notifier.notifyQuick(
                    source: "daemon",
                    level: .success,
                    title: "Cicada 已连接",
                    message: deviceId,
                    durationMs: 2500
                )
            }
        }
    }

    private func publishActiveClientGrants() {
        let deviceId = currentConfig.deviceId
        guard let allGrants = try? clientGrantStore.list() else {
            return
        }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let revocationSyncWindowMs: Int64 = 30 * 24 * 60 * 60 * 1000
        for grant in allGrants where grant.deviceId == deviceId {
            if let revokedAt = grant.revokedAt {
                // 同步离线期间撤销的授权，防止 Relay 继续接受已撤销令牌。
                if nowMs - revokedAt <= revocationSyncWindowMs {
                    sendGrantUpdate(state: "revoked", grant: grant)
                }
            } else if grant.expiresAt > nowMs {
                sendGrantUpdate(state: "active", grant: grant)
            }
        }
    }

    private func handleDisconnected(reason: String, forTask originTask: URLSessionWebSocketTask? = nil) {
        let decision: (action: RelayDisconnectionAction, oldTask: URLSessionWebSocketTask?, oldSession: URLSession?)? = stateLock.withLock {
            if let originTask, self.task !== originTask {
                // 忽略已被新连接替换或已被 reloadConfiguration/stop 主动释放的旧任务回调，防止误杀新连接或重复叠加退避。
                return nil
            }
            pingTimer?.cancel()
            pingTimer = nil
            healthTimer?.cancel()
            healthTimer = nil
            awaitingPongSince = nil

            let prevTask = task
            let prevSession = session
            task = nil
            session = nil

            let action = RelayConnectionLifecycle.disconnectionAction(
                isStopping: isStopping,
                autoConnect: config.autoConnect,
                enableAutoReconnect: config.enableAutoReconnect
            )
            return (action, prevTask, prevSession)
        }
        guard let decision else { return }
        decision.oldTask?.cancel(with: .goingAway, reason: nil)
        decision.oldSession?.invalidateAndCancel()

        switch decision.action {
        case .stop:
            transition(to: .stopped, reason: reason)
        case .reconnect:
            scheduleReconnect(reason: reason)
        }
    }

    private func scheduleReconnect(reason: String) {
        let scheduled: (delayMs: Int, attempt: Int, workItem: DispatchWorkItem)? = stateLock.withLock {
            guard !isStopping else { return nil }
            reconnectWorkItem?.cancel()
            reconnectAttempts += 1
            let delayMs = RelayConnectionLifecycle.fastJitteredReconnectDelayMs(
                attempt: reconnectAttempts,
                reconnectIntervalMs: config.reconnectInterval,
                reason: reason
            )
            let workItem = DispatchWorkItem { [weak self] in
                self?.connect()
            }
            reconnectWorkItem = workItem
            return (delayMs, reconnectAttempts, workItem)
        }
        guard let scheduled else { return }
        transition(to: .reconnectWait, reason: reason)
        Logger.warn("RelayDaemon", "schedule reconnect", data: ["delayMs": String(scheduled.delayMs), "attempt": String(scheduled.attempt)])
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(scheduled.delayMs), execute: scheduled.workItem)
    }

    private func startPingLoop() {
        let intervalSeconds = max(1, currentConfig.heartbeatInterval / 1000)
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
        // 连接后立即发首个 ping 验证往返，之后按 heartbeatInterval 周期发送。
        timer.schedule(deadline: .now(), repeating: .seconds(intervalSeconds))
        timer.setEventHandler { [weak self] in
            self?.sendPing()
        }
        stateLock.withLock {
            pingTimer?.cancel()
            pingTimer = timer
        }
        timer.resume()
    }

    private func startHealthLoop(for activeTask: URLSessionWebSocketTask? = nil) {
        let intervalSeconds = max(1, currentConfig.connectionTimeout / 1000)
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
        timer.schedule(deadline: .now() + .seconds(intervalSeconds), repeating: .seconds(intervalSeconds))
        timer.setEventHandler { [weak self] in
            self?.checkConnectionHealth(expectedTask: activeTask)
        }
        stateLock.withLock {
            healthTimer?.cancel()
            healthTimer = timer
        }
        timer.resume()
    }

    private func sendPing() {
        stateLock.withLock {
            if awaitingPongSince == nil {
                awaitingPongSince = Date()
            }
        }
        sendRelayText(RelayMessageCodec.staticHeartbeatPing)
    }

    private func sendGrantUpdate(state: String, grant: ClientGrant) {
        guard let text = RelayMessageCodec.grantUpdate(
            state: state,
            grant: grant,
            sentAt: Int64(Date().timeIntervalSince1970 * 1000)
        ) else { return }
        sendRelayText(text)
    }

    private func sendRelayText(_ text: String) {
        let activeTask = stateLock.withLock { self.task }
#if DEBUG
        if activeTask == nil {
            stateLock.withLock { debugOutgoingMessagesStorage.append(text) }
            return
        }
#endif
        guard let activeTask else { return }
        activeTask.send(.string(text)) { [weak self] error in
            if let error {
                Logger.warn("RelayDaemon", "websocket send failed", data: ["error": error.localizedDescription])
                self?.handleDisconnected(reason: "send_failed", forTask: activeTask)
            }
        }
    }

    private func checkConnectionHealth(now: Date = Date(), expectedTask: URLSessionWebSocketTask? = nil) {
        let check: (sentAt: Date?, timeoutMs: Int, activeTask: URLSessionWebSocketTask?)? = stateLock.withLock {
            if let expectedTask, self.task !== expectedTask {
                return nil
            }
            guard connectionState == .connected else { return nil }
            return (awaitingPongSince, config.connectionTimeout, self.task)
        }
        guard let check else { return }

        if !RelayConnectionLifecycle.isPongTimedOut(
            awaitingPongSince: check.sentAt,
            now: now,
            timeoutMs: check.timeoutMs
        ) {
            return
        }

        let elapsedMs = check.sentAt.map { now.timeIntervalSince($0) * 1000 } ?? 0

        Logger.warn(
            "RelayDaemon",
            "pong timeout",
            data: [
                "elapsedMs": String(Int(elapsedMs)),
                "connectionTimeout": String(check.timeoutMs),
            ]
        )
        handleDisconnected(reason: "pong_timeout", forTask: check.activeTask)
    }

    private func transition(to newState: RelayConnectionState, reason: String) {
        let changed: Bool = stateLock.withLock {
            guard connectionState != newState else { return false }
            connectionState = newState
            return true
        }
        if changed {
            Logger.info("RelayDaemon", "state changed", data: ["state": newState.rawValue, "reason": reason])
        }
        persistRuntimeSnapshot(force: true)
    }

    public func currentRuntimeSnapshot() -> CicadaIPC.DaemonRuntimeSnapshot {
        stateLock.withLock {
            CicadaIPC.DaemonRuntimeSnapshot(
                mode: config.activeRelayURL == nil ? "idle" : "connected",
                connectionState: connectionState.rawValue,
                updatedAt: lastSnapshotUpdatedAtMs,
                lastRttMs: lastRttMs,
                lastHttpStatus: lastHttpStatus,
                lastError: lastError,
                publicKeyFingerprint: identity?.publicKeyFingerprint
            )
        }
    }

    private func persistRuntimeSnapshot(force: Bool = false, now: Date = Date()) {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let snapshot: DaemonRuntimeSnapshot? = stateLock.withLock {
            lastSnapshotUpdatedAtMs = nowMs
            let currentMode = config.activeRelayURL == nil ? "idle" : "connected"
            let key = PersistedSnapshotKey(
                mode: currentMode,
                connectionState: connectionState,
                deviceId: config.deviceId,
                lastHttpStatus: lastHttpStatus,
                lastError: lastError,
                publicKeyFingerprint: identity?.publicKeyFingerprint,
                hasRtt: lastRttMs != nil,
                autoConnect: config.autoConnect,
                showNotifications: config.showNotifications,
                enableAutoReconnect: config.enableAutoReconnect,
                reconnectInterval: config.reconnectInterval,
                heartbeatInterval: config.heartbeatInterval,
                connectionTimeout: config.connectionTimeout
            )
            if !force,
               key == lastPersistedKey,
               now.timeIntervalSince(lastPersistedAt) < Self.steadyStatePersistIntervalSeconds
            {
                return nil
            }
            lastPersistedKey = key
            lastPersistedAt = now
            return DaemonRuntimeSnapshot(
                mode: currentMode,
                connectionState: connectionState.rawValue,
                updatedAt: nowMs,
                lastRttMs: lastRttMs,
                lastHttpStatus: lastHttpStatus,
                lastError: lastError,
                publicKeyFingerprint: identity?.publicKeyFingerprint,
                effectiveConfig: DaemonRuntimeEffectiveConfig(
                    autoConnect: config.autoConnect,
                    showNotifications: config.showNotifications,
                    enableAutoReconnect: config.enableAutoReconnect,
                    reconnectInterval: config.reconnectInterval,
                    heartbeatInterval: config.heartbeatInterval,
                    connectionTimeout: config.connectionTimeout
                ),
                nativeCapabilities: (commandGateway as? MacOSCommandGateway)?.nativeCapabilitySnapshot()
            )
        }
        guard let snapshot else { return }

        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(snapshot)
            try AtomicFileWriter.writePrivate(data, to: statePath)
        } catch {
            Logger.warn("RelayDaemon", "failed to persist runtime snapshot", data: ["error": error.localizedDescription])
        }
    }

#if DEBUG
    func debugHandleRawMessage(_ raw: String) {
        processRawMessage(raw)
    }

    func debugOutgoingMessages() -> [String] {
        stateLock.withLock { debugOutgoingMessagesStorage }
    }

    func debugSetAwaitingPong(_ date: Date?) {
        stateLock.withLock { awaitingPongSince = date }
    }

    func debugSetConnectionState(_ state: RelayConnectionState) {
        transition(to: state, reason: "debug_set_state")
    }

    func debugInstallTask(_ wsTask: URLSessionWebSocketTask?) {
        stateLock.withLock { task = wsTask }
    }

    func debugCheckConnectionHealth(now: Date = Date(), expectedTask: URLSessionWebSocketTask? = nil) {
        checkConnectionHealth(now: now, expectedTask: expectedTask)
    }
#endif
}

extension RelayDaemonService: URLSessionWebSocketDelegate {
    public func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        let isCurrent = stateLock.withLock { self.task === webSocketTask }
        guard isCurrent else { return }
        handleConnected(forTask: webSocketTask)
    }

    public func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let isCurrent = stateLock.withLock { self.task === webSocketTask }
        guard isCurrent else { return }
        Logger.warn("RelayDaemon", "websocket closed", data: ["code": String(closeCode.rawValue)])
        let rawCode = closeCode.rawValue
        let reasonPrefix = RelayCloseCodes.isRetryableAgentAbsence(rawCode)
            ? "agent_retryable_absence"
            : "websocket_closed"
        handleDisconnected(reason: "\(reasonPrefix)_\(rawCode)", forTask: webSocketTask)
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let wsTask = task as? URLSessionWebSocketTask else { return }
        let isCurrent = stateLock.withLock { self.task === wsTask }
        guard isCurrent else { return }

        if let status = recordHandshakeHTTPRejectionIfPresent(for: wsTask) {
            handleDisconnected(reason: "http_\(status)", forTask: wsTask)
            return
        }

        if let error {
            stateLock.withLock {
                self.lastError = error.localizedDescription
            }
            handleDisconnected(reason: "task_failed", forTask: wsTask)
        }
    }
}
