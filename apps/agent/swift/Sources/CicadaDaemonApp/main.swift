import Darwin
import Foundation
import CicadaCore
import CicadaIPC
import CicadaRelayClient
import CicadaSystem

final class DaemonRuntime {
    private var service: RelayDaemonService?
    private var controlServer: UdsDaemonControlServer?
    private var localServer: LocalControlServer?
    private var commandGateway: MacOSCommandGateway?
    private var instanceLockFD: Int32 = -1
    private var signalSources: [DispatchSourceSignal] = []
    private let policyStore = LocalPolicyStore()
    private let grantStore = ClientGrantStore()

    private func acquireInstanceLock() -> Bool {
        let lockPath = RuntimePaths.daemonSocketPath + ".lock"
        let dir = (lockPath as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let fd = open(lockPath, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return true }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return false
        }
        instanceLockFD = fd
        let pidStr = "\(getpid())\n"
        _ = ftruncate(fd, 0)
        _ = pidStr.withCString { ptr in
            write(fd, ptr, strlen(ptr))
        }
        return true
    }

    func start() -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        Logger.enableFileLogging(at: RuntimePaths.daemonLogPath)
        guard acquireInstanceLock() else {
            Logger.info("Daemon", "cicada-agent already running (lock held), exiting duplicate instance")
            return 0
        }

        let store = ConfigStore()
        let config: CicadaConfig

        do {
            config = try store.initializeLocalDefaultIfNeeded()
        } catch {
            Logger.error("Daemon", "启动失败: 配置读取错误", data: ["error": String(describing: error)])
            return 1
        }

        let gateway = MacOSCommandGateway()
        commandGateway = gateway
        let notifier = UdsNotifier(autoStart: false)

        let relayService = RelayDaemonService(config: config, commandGateway: gateway, notifier: notifier)
        service = relayService
        relayService.start()

        startLocalControlServer(config: config, gateway: gateway, notifier: notifier)
        startControlServer(relayService)

        setupSignalHandlers()
        Logger.info(
            "Daemon",
            "cicada-agent started",
            data: [
                "deviceId": config.deviceId,
                "mode": relayService.mode,
                "connectionState": relayService.connectionState.rawValue,
            ]
        )
        RunLoop.main.run()

        return 0
    }

    private func startLocalControlServer(
        config: CicadaConfig,
        gateway: MacOSCommandGateway,
        notifier: UdsNotifier
    ) {
        let identity = try? RelayIdentityStore().loadOrCreate(identityId: config.deviceId)
        let fingerprint = identity?.publicKeyFingerprint ?? "unknown"
        let displayName = Host.current().localizedName ?? "Mac"
        let metadata = BonjourAdvertisementMetadata(
            deviceId: config.deviceId,
            displayName: displayName,
            publicKeyFingerprint: fingerprint
        )
        let coordinator = LocalPairingCoordinator { pending in
            _ = notifier.notifyQuick(
                source: "pairing",
                level: .warning,
                title: "收到新配对请求",
                message: "\(pending.clientName) 请求访问本机，请在 Cicada 配对页确认",
                durationMs: 6000
            )
        }
        let server = LocalControlServer(
            metadata: metadata,
            identity: identity,
            grantStore: grantStore,
            pairingCoordinator: coordinator,
            relayURLProvider: {
                guard let latest = try? ConfigStore().load(),
                      !latest.isPlaceholderRelayURL
                else { return nil }
                return latest.relayURL
            },
            modelTag: Self.detectPairingModelTag(),
            commandExecutor: { command, params in
                gateway.execute(command: command, params: params)
            }
        )
        localServer = server

        let policy = policyStore.load()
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
    }

    private func startControlServer(_ relayService: RelayDaemonService) {
        let server = UdsDaemonControlServer()
        do {
            try server.start { [weak self] request in
                guard let self else {
                    return DaemonControlResponse(ok: false, code: "daemon_stopping", error: "daemon stopping")
                }
                switch request.action {
                case .grantCreate:
                    do {
                        let result = try relayService.createClientGrant(
                            name: request.name ?? "Client",
                            commands: request.commands ?? ["ping", "status"],
                            ttlMs: request.ttlMs ?? ClientGrantStore.defaultTtlMs,
                            existingToken: request.existingToken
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
                        return DaemonControlResponse(ok: true, clientGrants: try relayService.listClientGrants())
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
                    let result = self.commandGateway?.acquirePowerHold(holder: holder)
                        ?? CommandExecutionResult(success: false, message: "gateway unavailable")
                    return DaemonControlResponse(
                        ok: result.success,
                        code: result.success ? nil : "power_assertion_start_failed",
                        error: result.success ? nil : result.message,
                        commandResult: result
                    )
                case .powerAssertionStop:
                    let holder = request.holder ?? "manual"
                    let result = self.commandGateway?.releasePowerHold(holder: holder)
                        ?? CommandExecutionResult(success: false, message: "gateway unavailable")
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
                    return DaemonControlResponse(
                        ok: true,
                        localPolicy: self.policyStore.load(),
                        localControlPort: self.localServer?.listeningPort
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
                        try self.policyStore.save(policy)
                        if policy.bonjourEnabled {
                            if self.localServer?.isRunning != true {
                                do {
                                    try self.localServer?.start(advertiseBonjour: true, port: 18787)
                                } catch {
                                    try? self.localServer?.start(advertiseBonjour: true, port: nil)
                                }
                            }
                        } else {
                            self.localServer?.stop()
                        }
                        return DaemonControlResponse(
                            ok: true,
                            localPolicy: policy,
                            localControlPort: self.localServer?.listeningPort
                        )
                    } catch {
                        return DaemonControlResponse(
                            ok: false,
                            code: "local_policy_save_failed",
                            error: String(describing: error)
                        )
                    }
                case .pairingChallengeCreate:
                    guard let localServer = self.localServer,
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
                    let pending = self.localServer?.pairingCoordinator.pendingRequests() ?? []
                    let activeChallenge = self.localServer?.pairingCoordinator.currentChallenge()
                    return DaemonControlResponse(
                        ok: true,
                        pairingCode: activeChallenge?.displayCode,
                        pairingExpiresAtMs: activeChallenge?.expiresAtMs,
                        pendingPairingRequests: pending,
                        localControlPort: self.localServer?.listeningPort
                    )
                case .pairingApprove:
                    guard let requestId = request.pairingRequestId,
                          let coordinator = self.localServer?.pairingCoordinator
                    else {
                        return DaemonControlResponse(
                            ok: false,
                            code: "pairing_request_id_required",
                            error: "pairingRequestId is required"
                        )
                    }
                    let requestedScopes = request.pairingScopes ?? ControlScope.iosDefaultScopes
                    let allowedCommands = ControlScope.commands(for: requestedScopes)
                    switch coordinator.approve(requestId: requestId, issueGrant: { pending in
                        try relayService.createClientGrant(
                            name: pending.clientName,
                            clientId: pending.clientId,
                            commands: allowedCommands,
                            ttlMs: ClientGrantStore.defaultTtlMs,
                            replaceExistingMatchingClient: true
                        )
                    }) {
                    case let .success(grant):
                        return DaemonControlResponse(ok: true, clientGrant: grant)
                    case let .failure(error):
                        return DaemonControlResponse(ok: false, code: "pairing_approve_failed", error: error.message)
                    }
                case .pairingReject:
                    guard let requestId = request.pairingRequestId,
                          let coordinator = self.localServer?.pairingCoordinator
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
                    let minutes = request.leaseMinutes ?? self.policyStore.load().defaultLeaseMinutes
                    var execParams: [String: Any] = ["lease_minutes": minutes]
                    if let extra = request.params {
                        for (k, v) in extra {
                            execParams[k] = v
                        }
                    }
                    let result = self.commandGateway?.execute(
                        command: RemoteCommand.workSessionStart.rawValue,
                        params: execParams
                    ) ?? CommandExecutionResult(success: false, message: "gateway unavailable")
                    let remaining = self.commandGateway?.workSessionManager.currentSnapshot()?.remainingSeconds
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
                    let result = self.commandGateway?.execute(
                        command: RemoteCommand.workSessionStop.rawValue,
                        params: execParams
                    ) ?? CommandExecutionResult(success: false, message: "gateway unavailable")
                    return DaemonControlResponse(
                        ok: result.success,
                        code: result.success ? nil : "work_session_stop_failed",
                        error: result.success ? nil : result.message,
                        commandResult: result,
                        workSessionRemainingSeconds: 0
                    )
                case .workSessionStatus:
                    let snapshot = self.commandGateway?.workSessionManager.currentSnapshot()
                    let remaining = snapshot?.remainingSeconds ?? 0
                    let cap = self.commandGateway?.nativeCapabilitySnapshot()
                    let noSleepActive = (cap?.noSleepAssertionActive == true) || (cap?.sleepHoldActive == true)
                    var statusData: [String: String] = [
                        "no_sleep_active": noSleepActive ? "true" : "false",
                        "sleep_hold_active": (cap?.sleepHoldActive == true) ? "true" : "false",
                    ]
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
                        let updatedConfig = try ConfigStore().load()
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
                }
            }
            controlServer = server
        } catch {
            Logger.warn("Daemon", "daemon control server failed", data: ["error": String(describing: error)])
        }
    }

    private func setupSignalHandlers() {
        signal(SIGPIPE, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)

        let queue = DispatchQueue(label: "com.cicada.agent.signal")

        let intSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: queue)
        intSource.setEventHandler { [weak self] in
            self?.shutdown()
        }
        intSource.resume()

        let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
        termSource.setEventHandler { [weak self] in
            self?.shutdown()
        }
        termSource.resume()

        signalSources = [intSource, termSource]
    }

    private static func detectPairingModelTag() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "macbook_pro" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &buf, &size, nil, 0)
        let model = String(cString: buf).lowercased()
        if model.contains("macstudio") || model.hasPrefix("mac13,1") || model.hasPrefix("mac13,2") || model.hasPrefix("mac14,13") || model.hasPrefix("mac14,14") {
            return "mac_studio"
        }
        if model.contains("macmini") || model.hasPrefix("mac14,3") || model.hasPrefix("mac14,12") || model.hasPrefix("mac16,10") || model.hasPrefix("mac16,11") {
            return "mac_mini"
        }
        return "macbook_pro"
    }

    private func shutdown() {
        commandGateway?.shutdown()
        localServer?.stop()
        controlServer?.stop()
        service?.stop()
        if instanceLockFD >= 0 {
            close(instanceLockFD)
            instanceLockFD = -1
        }
        Logger.info("Daemon", "cicada-agent stopped")
        exit(0)
    }
}

let runtime = DaemonRuntime()
exit(runtime.start())
