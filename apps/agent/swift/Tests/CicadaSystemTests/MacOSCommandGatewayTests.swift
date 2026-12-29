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
    private(set) var actions: [SentinelControlAction] = []
    var failingActions: Set<SentinelControlAction> = []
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
        actions.append(request.action)
        if failingActions.contains(request.action) {
            return SentinelControlResponse(ok: false, code: "unavailable", message: "sentinel offline")
        }
        return response
    }
}

final class MacOSCommandGatewayTests: XCTestCase {
    func testSleepDisplaysLocksDismissesShieldArmsSentryAndSleepsDisplays() {
        let fixture = GatewayFixture()

        let result = fixture.gateway.execute(command: "sleep_displays")

        XCTAssertTrue(result.success)
        XCTAssertEqual(fixture.lock.callCount, 1)
        XCTAssertEqual(fixture.sentinel.actions, [.systemLockConfirmed, .start])
        XCTAssertEqual(fixture.display.sleepCallCount, 1)
        XCTAssertEqual(result.data?["away_mode"], "system_lock")
        XCTAssertEqual(result.data?["shield_active"], "false")
        XCTAssertEqual(result.data?["sentry_state"], "running")

        XCTAssertTrue(fixture.gateway.execute(command: "wake").success)
        fixture.lock.result = .failure(.message("not locked"))
        XCTAssertFalse(fixture.gateway.execute(command: "lock").success)
        XCTAssertEqual(fixture.sentinel.actions, [.systemLockConfirmed, .start])
        fixture.lock.result = .success(())
        XCTAssertTrue(fixture.gateway.execute(command: "lock").success)
        XCTAssertEqual(fixture.sentinel.actions, [.systemLockConfirmed, .start, .systemLockConfirmed])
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

        XCTAssertTrue(result.success)
        XCTAssertEqual(fixture.lock.callCount, 1)
        XCTAssertEqual(fixture.sentinel.actions, [.systemLockConfirmed, .start])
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
