import Foundation
import XCTest
@testable import CicadaCore
@testable import CicadaIPC
@testable import CicadaSystem

private final class FakeLockController: NativeLockControlling {
    var isScreenLocked: Bool? = false
    var result: Result<Void, NativeCommandError> = .success(())
    private(set) var callCount = 0
    var accessibilityTrusted = true

    func lockScreen() -> Result<Void, NativeCommandError> {
        callCount += 1
        return result
    }

    func isAccessibilityTrusted() -> Bool {
        accessibilityTrusted
    }
}

private final class FakePowerController: NativePowerControlling {
    var startResult: Result<String, NativeCommandError> = .success("started")
    var stopResult: Result<String, NativeCommandError> = .success("stopped")
    var battery: String? = "88%（接通电源）"
    var noSleepAssertionActive = false

    func startNoSleepAssertion() -> Result<String, NativeCommandError> {
        noSleepAssertionActive = true
        return startResult
    }

    func stopNoSleepAssertion() -> Result<String, NativeCommandError> {
        noSleepAssertionActive = false
        return stopResult
    }

    func batteryDescription() -> String? {
        battery
    }
}

private final class FakeDisplayController: NativeDisplayControlling {
    var sleepResult: Result<Void, NativeCommandError> = .success(())
    var wakeResult: Result<Void, NativeCommandError> = .success(())
    private(set) var sleepCallCount = 0
    private(set) var wakeCallCount = 0

    func sleepDisplays() -> Result<Void, NativeCommandError> {
        sleepCallCount += 1
        return sleepResult
    }

    func wakeDisplays() -> Result<Void, NativeCommandError> {
        wakeCallCount += 1
        return wakeResult
    }
}

private final class FakeSleepHoldLeaseController: SleepHoldLeasing {
    var active = false
    var startResult: Result<SleepHoldLeaseState, NativeCommandError> = .success(
        SleepHoldLeaseState(status: "active", sessionId: "sleep-1")
    )
    var stopResult: Result<SleepHoldLeaseState, NativeCommandError> = .success(
        SleepHoldLeaseState(status: "stopped", sessionId: "sleep-1")
    )

    var isActive: Bool {
        active
    }

    func start() -> Result<SleepHoldLeaseState, NativeCommandError> {
        if case .success = startResult {
            active = true
        }
        return startResult
    }

    func stop() -> Result<SleepHoldLeaseState, NativeCommandError> {
        if case .success = stopResult {
            active = false
        }
        return stopResult
    }
}

private final class FakeSentinelControlClient: SentinelControlClienting {
    private let lock = NSLock()
    private var recordedActions: [SentinelControlAction] = []
    var actions: [SentinelControlAction] {
        lock.withLock { recordedActions }
    }
    var failingActions: Set<SentinelControlAction> = []
    var throwingHandler: ((SentinelControlRequest) throws -> SentinelControlResponse)?
    var response = SentinelControlResponse(
        ok: true,
        message: "Sentry started",
        status: SentinelStatusSnapshot(
            state: "Running",
            activityHint: "",
            recordingEnabled: false,
            sleepHoldActive: true,
            sleepHoldSessionId: "cicada-daemon-power-assertion"
        )
    )

    func request(_ request: SentinelControlRequest) throws -> SentinelControlResponse {
        let customHandler: ((SentinelControlRequest) throws -> SentinelControlResponse)? = lock.withLock {
            recordedActions.append(request.action)
            return throwingHandler
        }
        if let customHandler {
            return try customHandler(request)
        }
        let shouldFail = lock.withLock { failingActions.contains(request.action) }
        if shouldFail {
            return SentinelControlResponse(ok: false, code: "unavailable", message: "sentinel offline")
        }
        return lock.withLock { response }
    }
}

final class MacOSCommandGatewayTests: XCTestCase {
    func testSleepDisplaysLocksDismissesShieldArmsSentryAndSleepsDisplays() {
        let fixture = GatewayFixture()

        let result = fixture.gateway.execute(command: "sleep_displays")
        fixture.gateway.flushPassiveNotificationsForTesting()

        XCTAssertTrue(result.success)
        XCTAssertEqual(fixture.lock.callCount, 1)
        XCTAssertEqual(Set(fixture.sentinel.actions), [.systemLockConfirmed, .start])
        XCTAssertEqual(fixture.sentinel.actions.count, 2)
        XCTAssertEqual(fixture.display.sleepCallCount, 1)
        XCTAssertEqual(result.data?["away_mode"], "system_lock")
        XCTAssertEqual(result.data?["shield_active"], "false")
        XCTAssertEqual(result.data?["sentry_state"], "running")

        XCTAssertTrue(fixture.gateway.execute(command: "wake").success)
        fixture.lock.result = .failure(.message("not locked"))
        XCTAssertFalse(fixture.gateway.execute(command: "lock").success)
        fixture.gateway.flushPassiveNotificationsForTesting()
        XCTAssertEqual(fixture.sentinel.actions.count, 2)
        fixture.lock.result = .success(())
        XCTAssertTrue(fixture.gateway.execute(command: "lock").success)
        fixture.gateway.flushPassiveNotificationsForTesting()
        XCTAssertEqual(fixture.sentinel.actions.filter { $0 == .systemLockConfirmed }.count, 2)
        XCTAssertEqual(fixture.sentinel.actions.filter { $0 == .start }.count, 1)
    }

    func testSleepDisplaysAbortsWhenLockFails() {
        let fixture = GatewayFixture()
        fixture.lock.result = .failure(.message("锁屏失败"))

        let result = fixture.gateway.execute(command: "sleep_displays")

        XCTAssertFalse(result.success)
        XCTAssertTrue(result.message.contains("锁屏失败"))
        XCTAssertEqual(fixture.lock.callCount, 1)
        XCTAssertEqual(fixture.sentinel.actions, [])
        XCTAssertEqual(fixture.display.sleepCallCount, 0)
    }

    func testSleepDisplaysStillSleepsDisplayWhenSentryStartFailsAfterLock() {
        let fixture = GatewayFixture()
        fixture.sentinel.failingActions = [.start]

        let result = fixture.gateway.execute(command: "sleep_displays")
        fixture.gateway.flushPassiveNotificationsForTesting()

        XCTAssertTrue(result.success)
        XCTAssertEqual(fixture.lock.callCount, 1)
        XCTAssertEqual(Set(fixture.sentinel.actions), [.systemLockConfirmed, .start])
        XCTAssertEqual(fixture.sentinel.actions.count, 2)
        XCTAssertEqual(fixture.display.sleepCallCount, 1)
        XCTAssertEqual(result.data?["away_mode"], "system_lock")
        XCTAssertEqual(result.data?["sentry_state"], "idle")
        XCTAssertEqual(result.data?["sentry_error"], "sentinel offline")
    }

    func testSleepDisplaysRespectsAuthorizedParametersForRestrictedGrants() {
        let restrictedAuth = ClientGrantAuthorization(
            allowed: true,
            code: nil,
            error: nil,
            allowedCommands: ["sleep_displays"]
        )
        let restrictedParams = MacOSCommandGateway.authorizedParameters(
            command: "sleep_displays",
            params: [:],
            authorization: restrictedAuth
        )
        XCTAssertEqual(restrictedParams, ["lock": "false", "sentry_start": "false"])

        let fixture = GatewayFixture()
        let result = fixture.gateway.execute(command: "sleep_displays", params: restrictedParams ?? [:])
        XCTAssertTrue(result.success)
        XCTAssertEqual(fixture.lock.callCount, 0)
        XCTAssertEqual(fixture.sentinel.actions, [])
        XCTAssertEqual(fixture.display.sleepCallCount, 1)

        let fullAuth = ClientGrantAuthorization(
            allowed: true,
            code: nil,
            error: nil,
            allowedCommands: ControlScope.commands(for: ControlScope.iosDefaultScopes)
        )
        let fullParams = MacOSCommandGateway.authorizedParameters(
            command: "sleep_displays",
            params: [:],
            authorization: fullAuth
        )
        XCTAssertEqual(fullParams, ["lock": "true", "sentry_start": "true"])
    }

    func testStatusTracksSessionUnlockIndependentlyOfSentry() {
        let fixture = GatewayFixture()
        fixture.lock.isScreenLocked = true
        XCTAssertEqual(fixture.gateway.execute(command: "status").data?["away_mode"], "system_lock")
        fixture.lock.isScreenLocked = false
        let unlocked = fixture.gateway.execute(command: "status").data
        XCTAssertEqual(unlocked?["sentry_state"], "running")
        XCTAssertEqual(unlocked?["away_mode"], "awake")
        fixture.lock.isScreenLocked = nil
        XCTAssertNil(fixture.gateway.execute(command: "status").data?["away_mode"])
    }

    func testCoreCommandsUseNativeControllers() {
        let fixture = GatewayFixture()

        XCTAssertTrue(fixture.gateway.execute(command: "lock").success)
        XCTAssertEqual(fixture.lock.callCount, 1)

        XCTAssertEqual(fixture.gateway.execute(command: "ping").message, "pong")

        XCTAssertTrue(fixture.gateway.execute(command: "sleep_displays").success)
        XCTAssertEqual(fixture.display.sleepCallCount, 1)

        XCTAssertTrue(fixture.gateway.execute(command: "wake").success)
        XCTAssertEqual(fixture.display.wakeCallCount, 1)

        XCTAssertTrue(fixture.gateway.execute(command: "work_session_start").success)
        XCTAssertTrue(fixture.gateway.execute(command: "work_session_stop").success)

        let status = fixture.gateway.execute(command: "status")
        XCTAssertTrue(status.success)
        XCTAssertEqual(status.data?["battery"], "88%（接通电源）")
    }

    func testRemovedCommandsAreRejected() {
        let fixture = GatewayFixture()
        for removed in [
            "bt_toggle", "bt_on", "bt_off", "bt_status",
            "volume_mute", "mute", "unmute", "volume_up", "volume_down", "volume_set",
            "brightness_up", "brightness_down", "brightness_set",
            "sleep", "restart", "shutdown", "screenshot",
            "app_open", "app_close", "app_switch", "app_list",
            "caffeinate", "decaffeinate", "sentry_open",
        ] {
            let result = fixture.gateway.execute(command: removed)
            XCTAssertFalse(result.success, "expected \(removed) to be rejected")
        }
    }

    func testNativeDisplayFailureReturnsErrorWithoutFallback() {
        let fixture = GatewayFixture()
        fixture.display.sleepResult = .failure(.message("iokit denied"))

        let result = fixture.gateway.execute(command: "sleep_displays")

        XCTAssertFalse(result.success)
        XCTAssertEqual(result.message, "iokit denied")
        XCTAssertEqual(fixture.display.sleepCallCount, 1)
    }

    func testWorkSessionStartStartsSleepHoldLeaseWhenAvailable() {
        let fixture = GatewayFixture()

        let result = fixture.gateway.execute(command: "work_session_start")

        XCTAssertTrue(result.success)
        XCTAssertEqual(result.data?["sleep_hold_state"], "active")
        XCTAssertTrue(fixture.sleepHold.active)
        XCTAssertTrue(fixture.power.noSleepAssertionActive)
    }

    func testWorkSessionStartReportsSleepHoldUnavailableWithoutLosingNativeAssertion() {
        let fixture = GatewayFixture()
        fixture.sleepHold.startResult = .failure(.message("SleepHold helper is not installed"))

        let result = fixture.gateway.execute(command: "work_session_start")

        XCTAssertTrue(result.success)
        XCTAssertEqual(result.data?["sleep_hold_state"], "unavailable")
        XCTAssertTrue(fixture.power.noSleepAssertionActive)
    }

    func testWorkSessionStopStopsSleepHoldLease() {
        let fixture = GatewayFixture()
        _ = fixture.gateway.execute(command: "work_session_start")

        let result = fixture.gateway.execute(command: "work_session_stop")

        XCTAssertTrue(result.success)
        XCTAssertEqual(result.data?["sleep_hold_state"], "stopped")
        XCTAssertFalse(fixture.sleepHold.active)
    }

    func testSentryCommandsUseSentinelIPC() {
        let fixture = GatewayFixture()
        let commands: [(String, SentinelControlAction)] = [
            ("sentry_start", .start),
            ("sentry_stop", .stop),
            ("sentry_status", .status),
            ("sentry_unlock", .unlock),
        ]

        for (command, action) in commands {
            let result = fixture.gateway.execute(command: command)

            XCTAssertTrue(result.success, command)
            XCTAssertEqual(result.message, "Sentry started", command)
            XCTAssertEqual(result.data?["state"], "Running", command)
            XCTAssertEqual(result.data?["sleep_hold_active"], "true", command)
            XCTAssertEqual(fixture.sentinel.actions.last, action, command)
        }
        XCTAssertEqual(fixture.sentinel.actions, commands.map { $0.1 })
    }

    func testPassiveStatusCircuitBreakerTripsOnTimeoutAndRecoversAfterCooldown() {
        var now: TimeInterval = 100.0
        let clockLock = NSLock()
        let sentinel = FakeSentinelControlClient()
        var shouldTimeout = true
        sentinel.throwingHandler = { _ in
            if shouldTimeout {
                throw DaemonControlError.unavailable("sentinel control timeout")
            }
            return sentinel.response
        }

        let gateway = MacOSCommandGateway(
            lockController: FakeLockController(),
            powerController: FakePowerController(),
            displayController: FakeDisplayController(),
            sleepHoldLeaseController: FakeSleepHoldLeaseController(),
            sentinelControlClient: sentinel,
            passiveCircuitBreakerCooldown: 5.0,
            monotonicClock: { clockLock.withLock { now } }
        )

        // 首次超时触发 5s 熔断，仍立即返回完整系统状态。
        let first = gateway.execute(command: "status")
        XCTAssertTrue(first.success)
        XCTAssertEqual(first.data?["sentry_state"], "idle")
        XCTAssertEqual(first.data?["battery"], "88%（接通电源）")
        XCTAssertEqual(sentinel.actions.count, 1)

        // 冷却窗口内的连续轮询跳过 Sentinel IPC，不再卡顿。
        clockLock.withLock { now = 102.0 }
        let second = gateway.execute(command: "status")
        clockLock.withLock { now = 104.9 }
        let third = gateway.execute(command: "status")
        XCTAssertTrue(second.success)
        XCTAssertTrue(third.success)
        XCTAssertEqual(second.data?["sentry_state"], "idle")
        XCTAssertEqual(third.data?["sentry_state"], "idle")
        XCTAssertEqual(sentinel.actions.count, 1)

        // 冷却结束且 Sentinel 恢复后自动探测并恢复正常。
        shouldTimeout = false
        clockLock.withLock { now = 105.1 }
        let recovered = gateway.execute(command: "status")
        XCTAssertTrue(recovered.success)
        XCTAssertEqual(recovered.data?["sentry_state"], "running")
        XCTAssertEqual(sentinel.actions.count, 2)
    }

    func testExplicitSentryStartAndStopResetPassiveCircuitBreakerImmediately() {
        let now: TimeInterval = 200.0
        let activeClient = FakeSentinelControlClient()
        let passiveClient = FakeSentinelControlClient()
        var passiveTimedOut = true
        passiveClient.throwingHandler = { _ in
            if passiveTimedOut {
                throw DaemonControlError.unavailable("sentinel control timeout")
            }
            return passiveClient.response
        }

        let gateway = MacOSCommandGateway(
            lockController: FakeLockController(),
            powerController: FakePowerController(),
            displayController: FakeDisplayController(),
            sleepHoldLeaseController: FakeSleepHoldLeaseController(),
            sentinelControlClient: activeClient,
            passiveSentinelClient: activeClient,
            passiveStatusClient: passiveClient,
            passiveCircuitBreakerCooldown: 5.0,
            monotonicClock: { now }
        )

        // 触发被动熔断
        _ = gateway.execute(command: "status")
        XCTAssertEqual(passiveClient.actions.count, 1)
        _ = gateway.execute(command: "status")
        XCTAssertEqual(passiveClient.actions.count, 1)

        // 显式 sentry_start 同步执行并立即重置被动熔断
        passiveTimedOut = false
        let startRes = gateway.execute(command: "sentry_start")
        XCTAssertTrue(startRes.success)
        XCTAssertEqual(activeClient.actions, [.start])

        let afterStart = gateway.execute(command: "status")
        XCTAssertEqual(afterStart.data?["sentry_state"], "running")
        XCTAssertEqual(passiveClient.actions.count, 2)

        // 再次触发熔断后，显式 sentry_stop 同样立即重置熔断
        passiveTimedOut = true
        _ = gateway.execute(command: "status")
        XCTAssertEqual(passiveClient.actions.count, 3)
        _ = gateway.execute(command: "status")
        XCTAssertEqual(passiveClient.actions.count, 3)

        passiveTimedOut = false
        let stopRes = gateway.execute(command: "sentry_stop")
        XCTAssertTrue(stopRes.success)
        let afterStop = gateway.execute(command: "status")
        XCTAssertEqual(afterStop.data?["sentry_state"], "running")
        XCTAssertEqual(passiveClient.actions.count, 4)
    }

    func testLockCommandDispatchesSystemLockConfirmedWithoutBlockingCaller() {
        let releaseGate = DispatchSemaphore(value: 0)
        let startedNotification = expectation(description: "async systemLockConfirmed started")
        let passiveClient = FakeSentinelControlClient()
        passiveClient.throwingHandler = { req in
            if req.action == .systemLockConfirmed {
                startedNotification.fulfill()
                _ = releaseGate.wait(timeout: .now() + 2.0)
            }
            return passiveClient.response
        }

        let gateway = MacOSCommandGateway(
            lockController: FakeLockController(),
            powerController: FakePowerController(),
            displayController: FakeDisplayController(),
            sleepHoldLeaseController: FakeSleepHoldLeaseController(),
            sentinelControlClient: FakeSentinelControlClient(),
            passiveStatusClient: passiveClient
        )

        let started = DispatchTime.now().uptimeNanoseconds
        let result = gateway.execute(command: "lock")
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000.0

        XCTAssertTrue(result.success)
        XCTAssertLessThan(elapsedMs, 100.0, "lock 命令不应被慢速 Sentinel 阻塞")

        wait(for: [startedNotification], timeout: 1.5)
        releaseGate.signal()
        gateway.flushPassiveNotificationsForTesting()
        XCTAssertEqual(passiveClient.actions, [.systemLockConfirmed])
    }

    func testPassiveNonTimeoutUnavailableErrorDoesNotTripCircuitBreaker() {
        let passiveClient = FakeSentinelControlClient()
        var unavailable = true
        passiveClient.throwingHandler = { _ in
            if unavailable {
                throw DaemonControlError.unavailable("No such file or directory")
            }
            return passiveClient.response
        }

        let gateway = MacOSCommandGateway(
            lockController: FakeLockController(),
            powerController: FakePowerController(),
            displayController: FakeDisplayController(),
            sleepHoldLeaseController: FakeSleepHoldLeaseController(),
            sentinelControlClient: passiveClient,
            passiveCircuitBreakerCooldown: 5.0
        )

        let first = gateway.execute(command: "status")
        XCTAssertEqual(first.data?["sentry_state"], "idle")
        XCTAssertEqual(passiveClient.actions.count, 1)

        unavailable = false
        let second = gateway.execute(command: "status")
        XCTAssertEqual(second.data?["sentry_state"], "running")
        XCTAssertEqual(passiveClient.actions.count, 2)
    }

    func testNativeLockControllerWakesImmediatelyOnNotificationAndFallsBack() {
        // 1. 事件通知驱动唤醒：锁屏在 6ms 完成并发送通知，耗时远低于旧 40ms 盲轮询下限
        let center = NotificationCenter()
        let name = Notification.Name("com.cicada.test.screenIsLocked")
        let stateLock = NSLock()
        var locked = false

        let controller = NativeLockController(
            isScreenLockedProvider: { stateLock.withLock { locked } },
            triggerLockHandler: {
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(6)) {
                    stateLock.withLock { locked = true }
                    center.post(name: name, object: nil)
                }
                return .success(())
            },
            notificationCenter: center,
            notificationName: name,
            confirmTimeout: 1.0
        )

        let t0 = DispatchTime.now().uptimeNanoseconds
        let result = controller.lockScreen()
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
        if case let .failure(err) = result {
            XCTFail("expected lock success, got: \(err.message)")
        }
        XCTAssertLessThan(elapsedMs, 35.0, "通知唤醒应消除 40ms 盲轮询地板，实测 \(elapsedMs)ms")

        // 2. 无通知时走 5ms -> 10ms -> 20ms 渐进轮询兜底
        stateLock.withLock { locked = false }
        let fallbackController = NativeLockController(
            isScreenLockedProvider: { stateLock.withLock { locked } },
            triggerLockHandler: {
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(8)) {
                    stateLock.withLock { locked = true }
                }
                return .success(())
            },
            notificationCenter: center,
            notificationName: name,
            confirmTimeout: 1.0
        )
        let f0 = DispatchTime.now().uptimeNanoseconds
        let fallbackResult = fallbackController.lockScreen()
        let fallbackMs = Double(DispatchTime.now().uptimeNanoseconds - f0) / 1_000_000.0
        if case let .failure(err) = fallbackResult {
            XCTFail("expected fallback lock success, got: \(err.message)")
        }
        XCTAssertLessThan(fallbackMs, 40.0)

        // 3. 超时失败保留原有错误文案与截止时间上限
        let timeoutController = NativeLockController(
            isScreenLockedProvider: { false },
            triggerLockHandler: { .success(()) },
            notificationCenter: center,
            notificationName: name,
            confirmTimeout: 0.05
        )
        let timeoutResult = timeoutController.lockScreen()
        switch timeoutResult {
        case .success:
            XCTFail("expected lock confirmation timeout failure")
        case let .failure(error):
            XCTAssertEqual(error.message, "未能确认 Mac 已锁屏，请重试")
        }
    }
}

private final class GatewayFixture {
    let lock = FakeLockController()
    let power = FakePowerController()
    let display = FakeDisplayController()
    let sleepHold = FakeSleepHoldLeaseController()
    let sentinel = FakeSentinelControlClient()
    let gateway: MacOSCommandGateway

    init() {
        gateway = MacOSCommandGateway(
            lockController: lock,
            powerController: power,
            displayController: display,
            sleepHoldLeaseController: sleepHold,
            sentinelControlClient: sentinel
        )
    }
}
