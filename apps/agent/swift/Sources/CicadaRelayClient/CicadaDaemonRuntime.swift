import CicadaCore
@preconcurrency import CicadaIPC
import CicadaSystem
import Darwin
import Foundation

public enum CicadaDaemonStartOutcome: Equatable, Sendable {
    case started
    case alreadyRunning
    case lockHeldByAnotherProcess
    case failed(String)
}

/// 可复用的 Cicada 后台控制运行时：
/// - 在 `Cicada.app` 内自动随主程序启动，免去 `SMAppService.agent` 在「登录项与扩展」的手动授权；
/// - 同时也供独立 CLI 可执行文件 `cicada-agent` 复用同一套 Relay / LocalControl / UDS 控制实现。
public final class CicadaDaemonRuntime {
    private let configStore: ConfigStore
    private let policyStore: LocalPolicyStore
    private let grantStore: ClientGrantStore
    private let identityStore: RelayIdentityStore
    private let daemonSocketPath: String
    private let notifierSocketPath: String
    private let daemonLogPath: String
    private let daemonStatePath: String
    private let enableLocalNetworkServer: Bool
    private let commandGatewayFactory: () -> MacOSCommandGateway

    private let lifecycleLock = NSLock()
    private let stateLock = NSLock()
    private var running = false
    private var service: RelayDaemonService?
    private var controlServer: UdsDaemonControlServer?
    private var localServer: LocalControlServer?
    private var commandGateway: MacOSCommandGateway?
    private var instanceLockFD: Int32 = -1
    private var cachedPolicy: LocalPolicy?
    private var cachedActiveGrants: [ClientGrant]?
    private var cachedPublicKeyFingerprint: String?
    private var manualPowerHoldFallbackActive = false

    public init(
        configStore: ConfigStore = ConfigStore(),
        policyStore: LocalPolicyStore = LocalPolicyStore(),
        grantStore: ClientGrantStore = ClientGrantStore(),
        identityStore: RelayIdentityStore = RelayIdentityStore(),
        daemonSocketPath: String = RuntimePaths.daemonSocketPath,
        notifierSocketPath: String = RuntimePaths.notifierSocketPath,
        daemonLogPath: String = RuntimePaths.daemonLogPath,
        daemonStatePath: String = RuntimePaths.daemonStatePath,
        enableLocalNetworkServer: Bool = true,
        commandGatewayFactory: @escaping () -> MacOSCommandGateway = { MacOSCommandGateway() }
    ) {
        self.configStore = configStore
        self.policyStore = policyStore
        self.grantStore = grantStore
        self.identityStore = identityStore
        self.daemonSocketPath = daemonSocketPath
        self.notifierSocketPath = notifierSocketPath
        self.daemonLogPath = daemonLogPath
        self.daemonStatePath = daemonStatePath
        self.enableLocalNetworkServer = enableLocalNetworkServer
        self.commandGatewayFactory = commandGatewayFactory
    }

    deinit {
        stop()
    }

    public var isRunning: Bool {
        stateLock.withLock { running }
    }

    public func start(enableFileLogging: Bool = true) -> CicadaDaemonStartOutcome {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }

        signal(SIGPIPE, SIG_IGN)
        if stateLock.withLock({ running }) {
            return .alreadyRunning
        }

        if enableFileLogging {
            Logger.enableFileLogging(at: daemonLogPath)
        }

        guard let lockFD = acquireInstanceLock() else {
            Logger.info("Daemon", "cicada-agent already running (lock held), skipping duplicate start")
            return .lockHeldByAnotherProcess
        }

        let config: CicadaConfig
        do {
            config = try configStore.initializeLocalDefaultIfNeeded()
        } catch {
            releaseInstanceLock(lockFD)
            Logger.error("Daemon", "启动失败: 配置读取错误", data: ["error": String(describing: error)])
            return .failed("配置读取错误: \(error.localizedDescription)")
        }

        let initialPolicy = policyStore.load()
        let initialIdentity = try? identityStore.loadOrCreate(identityId: config.deviceId)
        let initialActiveGrants = (try? grantStore.activeGrants()) ?? []

        let gateway = commandGatewayFactory()
        let notifier = UdsNotifier(socketPath: notifierSocketPath, autoStart: false)
        let relayService = RelayDaemonService(
            config: config,
            commandGateway: gateway,
            notifier: notifier,
            identityStore: identityStore,
            clientGrantStore: grantStore,
            statePath: daemonStatePath
        )

        let localControlServer: LocalControlServer? = enableLocalNetworkServer
            ? makeAndStartLocalControlServer(
                config: config,
                policy: initialPolicy,
                identity: initialIdentity,
                gateway: gateway,
                notifier: notifier,
                relayService: relayService
            )
            : nil

        let udsServer: UdsDaemonControlServer
        do {
            udsServer = try makeAndStartControlServer(
                relayService: relayService,
                gateway: gateway,
                localServer: localControlServer
            )
        } catch {
            localControlServer?.stop()
            gateway.shutdown()
            releaseInstanceLock(lockFD)
            Logger.error("Daemon", "daemon control server failed", data: ["error": String(describing: error)])
            return .failed("控制通道启动失败: \(String(describing: error))")
        }

        stateLock.withLock {
            instanceLockFD = lockFD
            commandGateway = gateway
            localServer = localControlServer
            controlServer = udsServer
            service = relayService
            cachedPolicy = initialPolicy
            cachedActiveGrants = initialActiveGrants
            cachedPublicKeyFingerprint = initialIdentity?.publicKeyFingerprint
            manualPowerHoldFallbackActive = false
            running = true
        }

        relayService.start()

        Logger.info(
            "Daemon",
            "cicada-agent started",
            data: [
                "deviceId": config.deviceId,
                "mode": relayService.mode,
                "connectionState": relayService.connectionState.rawValue,
            ]
        )
        return .started
    }

    public func stop() {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }

        let state: (
            gateway: MacOSCommandGateway?,
            localServer: LocalControlServer?,
            controlServer: UdsDaemonControlServer?,
            service: RelayDaemonService?,
            lockFD: Int32,
            wasRunning: Bool
        ) = stateLock.withLock {
            let captured = (commandGateway, localServer, controlServer, service, instanceLockFD, running)
            commandGateway = nil
            localServer = nil
            controlServer = nil
            service = nil
            instanceLockFD = -1
            cachedPolicy = nil
            cachedActiveGrants = nil
            cachedPublicKeyFingerprint = nil
            manualPowerHoldFallbackActive = false
            running = false
            return captured
        }

        state.gateway?.shutdown()
        state.localServer?.stop()
        state.controlServer?.stop()
        state.service?.stop()
        if state.lockFD >= 0 {
            releaseInstanceLock(state.lockFD)
        }
        if state.wasRunning {
            Logger.info("Daemon", "cicada-agent stopped")
        }
    }

    /// 直接读取进程内实时 UI 快照（零 socket、零 JSON 编解码、零磁盘 I/O，不触发 `AXIsProcessTrusted()`）。
    public func currentUISnapshot() -> DaemonUISnapshotPayload {
        let captured = stateLock.withLock {
            (
                relayService: service,
                gateway: commandGateway,
                localServer: localServer
            )
        }
        return buildUISnapshot(
            relayService: captured.relayService,
            gateway: captured.gateway,
            localServer: captured.localServer
        )
    }

    private func acquireInstanceLock() -> Int32? {
        let lockPath = daemonSocketPath + ".lock"
        let dir = (lockPath as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let fd = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return -1 }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return nil
        }
        let pidStr = "\(getpid())\n"
        _ = ftruncate(fd, 0)
        _ = pidStr.withCString { ptr in
            write(fd, ptr, strlen(ptr))
        }
        return fd
    }

    private func releaseInstanceLock(_ fd: Int32) {
        guard fd >= 0 else { return }
        _ = flock(fd, LOCK_UN)
        close(fd)
    }

    private func makeAndStartLocalControlServer(
        config: CicadaConfig,
        policy: LocalPolicy,
        identity: RelayIdentity?,
        gateway: MacOSCommandGateway,
        notifier: UdsNotifier,
        relayService: RelayDaemonService
    ) -> LocalControlServer {
        let fingerprint = identity?.publicKeyFingerprint ?? "unknown"
        let displayName = Host.current().localizedName ?? "Mac"
        let metadata = BonjourAdvertisementMetadata(
            deviceId: config.deviceId,
            displayName: displayName,
            publicKeyFingerprint: fingerprint
        )
        let coordinator = LocalPairingCoordinator { pending in
            DispatchQueue.global(qos: .utility).async {
                _ = notifier.notifyQuick(
                    source: "pairing",
                    level: .warning,
                    title: "收到新配对请求",
                    message: "\(pending.clientName) 请求控制这台 Mac",
                    durationMs: 6000
                )
            }
        }
        let server = LocalControlServer(
            metadata: metadata,
            identity: identity,
            grantStore: grantStore,
            pairingCoordinator: coordinator,
            relayURLProvider: { [weak relayService] in relayService?.activeRelayURL },
            modelTag: MacHardwareProfile.current.pairingModelTag,
            commandExecutor: { command, params in
                gateway.execute(command: command, params: params)
            }
        )

        if policy.bonjourEnabled {
            do {
                try server.start(advertiseBonjour: true, port: 18787)
            } catch {
                Logger.warn("Daemon", "preferred local port 18787 busy, falling back to ephemeral port", data: ["error": String(describing: error)])
                do {
                    try server.start(advertiseBonjour: true, port: nil)
                } catch {
                    Logger.warn("Daemon", "local control server start failed", data: ["error": String(describing: error)])
                }
            }
        }
        return server
    }

    private func makeAndStartControlServer(
        relayService: RelayDaemonService,
        gateway: MacOSCommandGateway,
        localServer: LocalControlServer?
    ) throws -> UdsDaemonControlServer {
        let dir = (daemonSocketPath as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        let server = UdsDaemonControlServer(socketPath: daemonSocketPath)
        try server.start { [weak self, weak relayService, weak gateway, weak localServer] request in
            guard let self, let relayService else {
                return DaemonControlResponse(ok: false, code: "daemon_stopping", error: "daemon stopping")
            }
            return self.handleControlRequest(
                request,
                relayService: relayService,
                gateway: gateway,
                localServer: localServer
            )
        }
        return server
    }

    private func handleControlRequest(
        _ request: DaemonControlRequest,
        relayService: RelayDaemonService,
        gateway: MacOSCommandGateway?,
        localServer: LocalControlServer?
    ) -> DaemonControlResponse {
        switch request.action {
        case .grantCreate:
            do {
                let result = try relayService.createClientGrant(
                    name: request.name ?? "Client",
                    commands: request.commands ?? ["ping", "status"],
                    ttlMs: request.ttlMs ?? ClientGrantStore.defaultTtlMs,
                    existingToken: request.existingToken
                )
                updateCachedActiveGrants(
                    adding: result.grant,
                    removing: result.supersededGrants.map(\.grantId)
                )
                return DaemonControlResponse(
                    ok: true,
                    clientToken: result.token,
                    clientGrant: result.grant
                )
            } catch {
                return DaemonControlResponse(
                    ok: false,
                    code: "grant_create_failed",
                    error: String(describing: error)
                )
            }
        case .grantList:
            do {
                let grants = try relayService.listClientGrants()
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                replaceCachedActiveGrants(grants.filter { $0.revokedAt == nil && $0.expiresAt > nowMs })
                return DaemonControlResponse(ok: true, clientGrants: grants)
            } catch {
                return DaemonControlResponse(
                    ok: false,
                    code: "grant_list_failed",
                    error: String(describing: error)
                )
            }
        case .grantRevoke:
            guard let grantId = request.grantId else {
                return DaemonControlResponse(
                    ok: false,
                    code: "grant_id_required",
                    error: "grantId is required"
                )
            }
            do {
                let grant = try relayService.revokeClientGrant(grantId: grantId)
                updateCachedActiveGrants(adding: nil, removing: [grant.grantId])
                return DaemonControlResponse(ok: true, clientGrant: grant)
            } catch {
                return DaemonControlResponse(
                    ok: false,
                    code: "grant_revoke_failed",
                    error: String(describing: error)
                )
            }
        case .powerAssertionStart:
            let holder = request.holder ?? "manual"
            let result = gateway?.acquirePowerHold(holder: holder)
                ?? CommandExecutionResult(success: false, message: "gateway unavailable")
            if result.success {
                stateLock.withLock { manualPowerHoldFallbackActive = true }
            }
            return DaemonControlResponse(
                ok: result.success,
                code: result.success ? nil : "power_assertion_start_failed",
                error: result.success ? nil : result.message,
                commandResult: result
            )
        case .powerAssertionStop:
            let holder = request.holder ?? "manual"
            let result = gateway?.releasePowerHold(holder: holder)
                ?? CommandExecutionResult(success: false, message: "gateway unavailable")
            if result.success, result.data?["no_sleep_state"] != "active" {
                stateLock.withLock { manualPowerHoldFallbackActive = false }
            }
            return DaemonControlResponse(
                ok: result.success,
                code: result.success ? nil : "power_assertion_stop_failed",
                error: result.success ? nil : result.message,
                commandResult: result
            )
        case .sentryStart, .sentryStop, .sentryStatus, .sentryUnlock:
            let result = relayService.executeLocalCommand(request.action.rawValue)
            return DaemonControlResponse(
                ok: result.success,
                code: result.success ? nil : "sentry_command_failed",
                error: result.success ? nil : result.message,
                commandResult: result
            )
        case .localPolicyGet:
            let policy = policyStore.load()
            stateLock.withLock { cachedPolicy = policy }
            return DaemonControlResponse(
                ok: true,
                localPolicy: policy,
                localControlPort: localServer?.listeningPort
            )
        case .localPolicySet:
            guard let policy = request.localPolicy else {
                return DaemonControlResponse(
                    ok: false,
                    code: "local_policy_required",
                    error: "localPolicy is required"
                )
            }
            do {
                let normalized = LocalPolicy(
                    bonjourEnabled: policy.bonjourEnabled,
                    defaultLeaseMinutes: policy.defaultLeaseMinutes,
                    autoLockOnLeaseExpiry: policy.autoLockOnLeaseExpiry
                )
                try policyStore.save(normalized)
                stateLock.withLock { cachedPolicy = normalized }
                if normalized.bonjourEnabled {
                    if localServer?.isRunning != true {
                        do {
                            try localServer?.start(advertiseBonjour: true, port: 18787)
                        } catch {
                            try? localServer?.start(advertiseBonjour: true, port: nil)
                        }
                    }
                } else {
                    localServer?.stop()
                }
                return DaemonControlResponse(
                    ok: true,
                    localPolicy: normalized,
                    localControlPort: localServer?.listeningPort
                )
            } catch {
                return DaemonControlResponse(
                    ok: false,
                    code: "local_policy_save_failed",
                    error: String(describing: error)
                )
            }
        case .pairingChallengeCreate:
            guard let localServer,
                  localServer.isRunning,
                  let boundPort = localServer.listeningPort
            else {
                return DaemonControlResponse(
                    ok: false,
                    code: "local_server_disabled",
                    error: "同网直连未开启或局域网端口未就绪，请先开启同网直连"
                )
            }
            let challenge = localServer.pairingCoordinator.createChallenge()
            return DaemonControlResponse(
                ok: true,
                pairingCode: challenge.displayCode,
                pairingExpiresAtMs: challenge.expiresAtMs,
                localControlPort: boundPort
            )
        case .pairingPendingList:
            let pending = localServer?.pairingCoordinator.pendingRequests() ?? []
            let activeChallenge = localServer?.pairingCoordinator.currentChallenge()
            return DaemonControlResponse(
                ok: true,
                pairingCode: activeChallenge?.displayCode,
                pairingExpiresAtMs: activeChallenge?.expiresAtMs,
                pendingPairingRequests: pending,
                localControlPort: localServer?.listeningPort
            )
        case .pairingApprove:
            guard let requestId = request.pairingRequestId,
                  let coordinator = localServer?.pairingCoordinator
            else {
                return DaemonControlResponse(
                    ok: false,
                    code: "pairing_request_id_required",
                    error: "pairingRequestId is required"
                )
            }
            let allowedCommands = request.approvedPairingCommands
            guard !allowedCommands.isEmpty else {
                return DaemonControlResponse(ok: false, code: "pairing_approve_failed", error: "请在 Mac 上确认允许控制")
            }
            switch coordinator.approve(requestId: requestId, issueGrant: { pending in
                let created = try relayService.createClientGrant(
                    name: pending.clientName,
                    clientId: pending.clientId,
                    commands: allowedCommands,
                    ttlMs: ClientGrantStore.defaultTtlMs,
                    replaceExistingMatchingClient: true
                )
                self.updateCachedActiveGrants(
                    adding: created.grant,
                    removing: created.supersededGrants.map(\.grantId)
                )
                return created
            }) {
            case let .success(grant):
                return DaemonControlResponse(ok: true, clientGrant: grant)
            case let .failure(error):
                return DaemonControlResponse(ok: false, code: "pairing_approve_failed", error: error.message)
            }
        case .pairingReject:
            guard let requestId = request.pairingRequestId,
                  let coordinator = localServer?.pairingCoordinator
            else {
                return DaemonControlResponse(
                    ok: false,
                    code: "pairing_request_id_required",
                    error: "pairingRequestId is required"
                )
            }
            let ok = coordinator.reject(requestId: requestId)
            return DaemonControlResponse(
                ok: ok,
                code: ok ? nil : "pairing_not_found",
                error: ok ? nil : "Pending pairing request not found"
            )
        case .workSessionStart:
            let minutes = request.leaseMinutes ?? stateLock.withLock { cachedPolicy }?.defaultLeaseMinutes ?? policyStore.load().defaultLeaseMinutes
            var execParams: [String: Any] = ["lease_minutes": minutes]
            if let extra = request.params {
                for (k, v) in extra {
                    execParams[k] = v
                }
            }
            let result = gateway?.execute(
                command: RemoteCommand.workSessionStart.rawValue,
                params: execParams
            ) ?? CommandExecutionResult(success: false, message: "gateway unavailable")
            let remaining = gateway?.workSessionManager.currentSnapshot()?.remainingSeconds
            return DaemonControlResponse(
                ok: result.success,
                code: result.success ? nil : "work_session_start_failed",
                error: result.success ? nil : result.message,
                commandResult: result,
                workSessionRemainingSeconds: remaining
            )
        case .workSessionStop:
            var execParams: [String: Any] = ["disable_privacy_shield": false]
            if let extra = request.params {
                for (k, v) in extra {
                    execParams[k] = v
                }
            }
            let result = gateway?.execute(
                command: RemoteCommand.workSessionStop.rawValue,
                params: execParams
            ) ?? CommandExecutionResult(success: false, message: "gateway unavailable")
            if result.success, result.data?["no_sleep_state"] != "active" {
                stateLock.withLock { manualPowerHoldFallbackActive = false }
            }
            return DaemonControlResponse(
                ok: result.success,
                code: result.success ? nil : "work_session_stop_failed",
                error: result.success ? nil : result.message,
                commandResult: result,
                workSessionRemainingSeconds: 0
            )
        case .workSessionStatus:
            let snapshot = gateway?.workSessionManager.currentSnapshot()
            let remaining = snapshot?.remainingSeconds ?? 0
            let cap = gateway?.nativeCapabilitySnapshot()
            let noSleepActive = (cap?.noSleepAssertionActive == true) || (cap?.sleepHoldActive == true)
            var statusData = gateway?.powerStatus ?? [:]
            statusData["no_sleep_active"] = String(noSleepActive)
            statusData["sleep_hold_active"] = String(cap?.sleepHoldActive == true)
            if let snapshot {
                statusData["work_session_id"] = snapshot.sessionId
                statusData["lease_minutes"] = String(snapshot.leaseMinutes)
            }
            return DaemonControlResponse(
                ok: true,
                commandResult: CommandExecutionResult(
                    success: true,
                    message: "ok",
                    data: statusData
                ),
                workSessionRemainingSeconds: remaining
            )
        case .relayConfigReload:
            do {
                let updatedConfig = try configStore.load()
                relayService.reloadConfiguration(
                    updatedConfig,
                    enrollmentCode: request.enrollmentCode
                )
                return DaemonControlResponse(ok: true)
            } catch {
                return DaemonControlResponse(
                    ok: false,
                    code: "relay_config_reload_failed",
                    error: String(describing: error)
                )
            }
        case .uiSnapshot:
            return DaemonControlResponse(
                ok: true,
                uiSnapshot: buildUISnapshot(
                    relayService: relayService,
                    gateway: gateway,
                    localServer: localServer
                )
            )
        }
    }

    private func buildUISnapshot(
        relayService: RelayDaemonService?,
        gateway: MacOSCommandGateway?,
        localServer: LocalControlServer?
    ) -> DaemonUISnapshotPayload {
        let now = Date()
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)

        let (policyFromCache, grantsFromCache, fingerprintFromCache, manualPowerFallback) = stateLock.withLock {
            (cachedPolicy, cachedActiveGrants, cachedPublicKeyFingerprint, manualPowerHoldFallbackActive)
        }

        let localPolicy = policyFromCache ?? policyStore.load()
        let activeGrants: [ClientGrant]
        if let cached = grantsFromCache {
            let filtered = cached.filter { $0.revokedAt == nil && $0.expiresAt > nowMs }
            if filtered.count != cached.count {
                stateLock.withLock {
                    if self.cachedActiveGrants != nil {
                        self.cachedActiveGrants = filtered
                    }
                }
            }
            activeGrants = filtered
        } else {
            activeGrants = (try? grantStore.activeGrants(now: now)) ?? []
        }

        let pendingRequests = localServer?.pairingCoordinator.pendingRequests(now: now) ?? []
        let activeChallenge = localServer?.pairingCoordinator.currentChallenge(now: now)
        let pairingCode = activeChallenge.map {
            PairingCodeState(code: $0.displayCode, expiresAtMs: $0.expiresAtMs)
        }
        let localControlPort = localServer?.listeningPort

        let wsSnap = gateway?.workSessionManager.currentSnapshot(now: now)
        let remainingSeconds = max(0, wsSnap?.remainingSeconds ?? 0)
        let powerStatus = gateway?.powerStatus ?? [:]
        let lidGuardActive = powerStatus["lid_guard_active"] == "true"
        let continuous = powerStatus["continuous"] == "true"
        let sleepHoldActive = MacHardwareProfile.current.isDesktop ? false : lidGuardActive
        let noSleepActive = lidGuardActive || wsSnap != nil || manualPowerFallback

        let workSession = DaemonWorkSessionSnapshot(
            remainingSeconds: remainingSeconds,
            sessionId: wsSnap?.sessionId,
            leaseMinutes: wsSnap?.leaseMinutes,
            noSleepActive: noSleepActive,
            sleepHoldActive: sleepHoldActive,
            continuous: continuous
        )

        let runtimeState: DaemonRuntimeSnapshot? = relayService.map { service in
            let live = service.currentRuntimeSnapshot()
            if live.publicKeyFingerprint != nil || fingerprintFromCache == nil {
                return live
            }
            return DaemonRuntimeSnapshot(
                mode: live.mode,
                connectionState: live.connectionState,
                updatedAt: live.updatedAt,
                lastRttMs: live.lastRttMs,
                lastHttpStatus: live.lastHttpStatus,
                lastError: live.lastError,
                publicKeyFingerprint: fingerprintFromCache
            )
        }

        return DaemonUISnapshotPayload(
            localPolicy: localPolicy,
            localControlPort: localControlPort,
            activeGrants: activeGrants,
            pendingRequests: pendingRequests,
            pairingCode: pairingCode,
            workSession: workSession,
            runtimeState: runtimeState
        )
    }

    private func replaceCachedActiveGrants(_ grants: [ClientGrant]) {
        stateLock.withLock {
            cachedActiveGrants = grants
        }
    }

    private func updateCachedActiveGrants(adding newGrant: ClientGrant?, removing removedIds: [String]) {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let removeSet = Set(removedIds)
        stateLock.withLock {
            var list = cachedActiveGrants ?? []
            if !removeSet.isEmpty {
                list.removeAll { removeSet.contains($0.grantId) }
            }
            if let newGrant, newGrant.revokedAt == nil, newGrant.expiresAt > nowMs {
                list.removeAll { $0.grantId == newGrant.grantId }
                list.append(newGrant)
            }
            cachedActiveGrants = list
        }
    }
}
