import Foundation
import XCTest
@testable import CicadaSleepHoldCore

final class SleepHoldSessionManagerTests: XCTestCase {
    func testSessionLifecycleControlsSleepDisabledState() {
        let power = FakeSleepHoldPowerController()
        let manager = SleepHoldSessionManager(sessionDuration: 30, powerController: power)

        let sessionId = manager.createSession()

        XCTAssertFalse(sessionId.isEmpty)
        XCTAssertEqual(power.states, [.canSleep, .hold])
        XCTAssertEqual(manager.activeSessionsCount(), 1)

        XCTAssertTrue(manager.extendSession(sessionId))
        XCTAssertEqual(power.states, [.canSleep, .hold])

        XCTAssertTrue(manager.terminateSession(sessionId))
        XCTAssertEqual(power.states, [.canSleep, .hold, .canSleep])
        XCTAssertEqual(manager.activeSessionsCount(), 0)
    }

    func testExpiredSessionsRestoreSleep() {
        let power = FakeSleepHoldPowerController()
        var now = Date(timeIntervalSince1970: 100)
        let manager = SleepHoldSessionManager(
            sessionDuration: 1,
            powerController: power,
            now: { now }
        )

        _ = manager.createSession()
        now = Date(timeIntervalSince1970: 102)
        manager.cleanupExpiredSessions()

        XCTAssertEqual(manager.activeSessionsCount(), 0)
        XCTAssertEqual(power.states, [.canSleep, .hold, .canSleep])
    }

    func testUnknownSessionCannotBeExtendedOrTerminated() {
        let manager = SleepHoldSessionManager(powerController: FakeSleepHoldPowerController())

        XCTAssertFalse(manager.extendSession("missing"))
        XCTAssertFalse(manager.terminateSession("missing"))
    }

    func testClearSessionsRestoresSleep() {
        let power = FakeSleepHoldPowerController()
        let manager = SleepHoldSessionManager(powerController: power)

        _ = manager.createSession()
        manager.clearSessions()

        XCTAssertEqual(manager.activeSessionsCount(), 0)
        XCTAssertEqual(power.states, [.canSleep, .hold, .canSleep])
    }

    func testCleanupTimerIsDemandDrivenAndAutoExpiresActiveSessions() {
        let power = FakeSleepHoldPowerController()
        let lock = NSLock()
        var nowCalls = 0
        let manager = SleepHoldSessionManager(
            sessionDuration: 0.15,
            powerController: power,
            now: {
                lock.withLock { nowCalls += 1 }
                return Date()
            }
        )

        // Starting cleanup timer with 0 sessions must NOT arm any timer (0 idle wakeups).
        manager.startCleanupTimer()
        XCTAssertFalse(manager.isCleanupTimerArmed)
        let baselineCalls = lock.withLock { nowCalls }
        usleep(120_000)
        XCTAssertEqual(lock.withLock { nowCalls }, baselineCalls)

        // Creating a session arms the timer; terminating it immediately disarms the timer.
        let sid = manager.createSession()
        XCTAssertTrue(manager.isCleanupTimerArmed)
        XCTAssertTrue(manager.terminateSession(sid))
        XCTAssertFalse(manager.isCleanupTimerArmed)

        // Active session auto-expires on the armed 1s timer and disarms itself afterward.
        _ = manager.createSession()
        XCTAssertTrue(manager.isCleanupTimerArmed)
        let deadline = Date().addingTimeInterval(2.5)
        while Date() < deadline && manager.activeSessionsCount() > 0 {
            usleep(25_000)
        }
        XCTAssertEqual(manager.activeSessionsCount(), 0)
        XCTAssertFalse(manager.isCleanupTimerArmed)
        XCTAssertEqual(power.states.last, .canSleep)
        manager.stopCleanupTimer()
    }

    func testSnapshotRPCMethodsPerformOnlyOnePowerReadEach() {
        let power = FakeSleepHoldPowerController()
        let manager = SleepHoldSessionManager(sessionDuration: 30, powerController: power)

        let created = manager.createSessionSnapshot()
        XCTAssertEqual(created.status, .hold)
        XCTAssertEqual(created.activeSessions, 1)
        XCTAssertEqual(power.readCount, 1)

        let extended = manager.extendSessionSnapshot(created.sessionId)
        XCTAssertEqual(extended?.status, .hold)
        XCTAssertEqual(extended?.activeSessions, 1)
        XCTAssertEqual(power.readCount, 2)

        let status = manager.statusSnapshot()
        XCTAssertEqual(status.status, .hold)
        XCTAssertEqual(status.activeSessions, 1)
        XCTAssertEqual(power.readCount, 3)

        let terminated = manager.terminateSessionSnapshot(created.sessionId)
        XCTAssertEqual(terminated?.status, .canSleep)
        XCTAssertEqual(terminated?.activeSessions, 0)
        XCTAssertEqual(power.readCount, 4)
    }

    func testRealIOPowerControllerReadWithCachedHandleIsConsistent() {
        let controller = SleepHoldIOPowerController()
        let first = controller.read()
        XCTAssertNotEqual(first, .unknown)
        for _ in 0 ..< 50 {
            XCTAssertEqual(controller.read(), first)
        }
    }
}

private final class FakeSleepHoldPowerController: SleepHoldPowerControlling {
    private(set) var states: [SleepHoldPowerStatus] = []
    private(set) var readCount = 0
    private var current: SleepHoldPowerStatus = .unknown

    func read() -> SleepHoldPowerStatus {
        readCount += 1
        return current
    }

    func set(_ status: SleepHoldPowerStatus) -> Result<Void, Error> {
        current = status
        states.append(status)
        return .success(())
    }
}
