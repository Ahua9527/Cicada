import Foundation

public struct SleepHoldMutationSnapshot: Equatable {
    public let sessionId: String
    public let status: SleepHoldPowerStatus
    public let activeSessions: Int
}

public struct SleepHoldStatusSnapshot: Equatable {
    public let status: SleepHoldPowerStatus
    public let activeSessions: Int
}

public final class SleepHoldSessionManager {
    private let sessionDuration: TimeInterval
    private let powerController: any SleepHoldPowerControlling
    private let now: () -> Date
    private let lock = NSLock()
    private let cleanupQueue = DispatchQueue(label: "com.cicada.sleephold.cleanup")
    private var sessions: [String: Date] = [:]
    private var cleanupTimerEnabled = false
    private var cleanupTimer: DispatchSourceTimer?

    public init(
        sessionDuration: TimeInterval = 30,
        powerController: any SleepHoldPowerControlling = SleepHoldIOPowerController(),
        now: @escaping () -> Date = Date.init
    ) {
        self.sessionDuration = sessionDuration
        self.powerController = powerController
        self.now = now
        _ = powerController.set(.canSleep)
    }

    deinit {
        stopCleanupTimer()
        _ = powerController.set(.canSleep)
    }

    public var isCleanupTimerArmed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cleanupTimer != nil
    }

    public func createSession() -> String {
        createSessionSnapshot().sessionId
    }

    public func createSessionSnapshot() -> SleepHoldMutationSnapshot {
        lock.lock()
        defer { lock.unlock() }

        let sessionId = UUID().uuidString
        sessions[sessionId] = now().addingTimeInterval(sessionDuration)
        armCleanupTimerIfNeededLocked()
        let status = updateSleepStateLocked()
        return SleepHoldMutationSnapshot(sessionId: sessionId, status: status, activeSessions: sessions.count)
    }

    public func extendSession(_ sessionId: String) -> Bool {
        extendSessionSnapshot(sessionId) != nil
    }

    public func extendSessionSnapshot(_ sessionId: String) -> SleepHoldMutationSnapshot? {
        lock.lock()
        defer { lock.unlock() }

        guard sessions[sessionId] != nil else {
            return nil
        }
        sessions[sessionId] = now().addingTimeInterval(sessionDuration)
        let status = updateSleepStateLocked()
        return SleepHoldMutationSnapshot(sessionId: sessionId, status: status, activeSessions: sessions.count)
    }

    public func terminateSession(_ sessionId: String) -> Bool {
        terminateSessionSnapshot(sessionId) != nil
    }

    public func terminateSessionSnapshot(_ sessionId: String) -> SleepHoldMutationSnapshot? {
        let outcome: (snapshot: SleepHoldMutationSnapshot?, timerToCancel: DispatchSourceTimer?) = {
            lock.lock()
            defer { lock.unlock() }

            guard sessions.removeValue(forKey: sessionId) != nil else {
                return (nil, nil)
            }
            let status = updateSleepStateLocked()
            let timerToCancel = disarmCleanupTimerIfEmptyLocked()
            return (
                SleepHoldMutationSnapshot(sessionId: sessionId, status: status, activeSessions: sessions.count),
                timerToCancel
            )
        }()
        outcome.timerToCancel?.cancel()
        return outcome.snapshot
    }

    public func cleanupExpiredSessions() {
        let timerToCancel: DispatchSourceTimer? = {
            lock.lock()
            defer { lock.unlock() }

            if pruneExpiredSessionsLocked() {
                _ = updateSleepStateLocked()
            }
            return disarmCleanupTimerIfEmptyLocked()
        }()
        timerToCancel?.cancel()
    }

    public func statusSnapshot() -> SleepHoldStatusSnapshot {
        let outcome: (snapshot: SleepHoldStatusSnapshot, timerToCancel: DispatchSourceTimer?) = {
            lock.lock()
            defer { lock.unlock() }

            let expiredAny = pruneExpiredSessionsLocked()
            let status = expiredAny ? updateSleepStateLocked() : powerController.read()
            let timerToCancel = disarmCleanupTimerIfEmptyLocked()
            return (
                SleepHoldStatusSnapshot(status: status, activeSessions: sessions.count),
                timerToCancel
            )
        }()
        outcome.timerToCancel?.cancel()
        return outcome.snapshot
    }

    public func activeSessionsCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return sessions.count
    }

    public func clearSessions() {
        let timerToCancel: DispatchSourceTimer? = {
            lock.lock()
            defer { lock.unlock() }
            sessions.removeAll()
            _ = updateSleepStateLocked()
            return disarmCleanupTimerIfEmptyLocked()
        }()
        timerToCancel?.cancel()
    }

    public func currentPowerStatus() -> SleepHoldPowerStatus {
        powerController.read()
    }

    /// 按需启停清理定时器：空会话时不挂起任何 1s 周期唤醒（0 次/天空闲唤醒），
    /// 仅在首个活跃会话创建时挂起，最后一个会话结束或过期后立即撤除。
    public func startCleanupTimer() {
        lock.lock()
        defer { lock.unlock() }

        cleanupTimerEnabled = true
        armCleanupTimerIfNeededLocked()
    }

    public func stopCleanupTimer() {
        lock.lock()
        cleanupTimerEnabled = false
        let timer = cleanupTimer
        cleanupTimer = nil
        lock.unlock()
        timer?.cancel()
    }

    private func pruneExpiredSessionsLocked() -> Bool {
        guard !sessions.isEmpty else { return false }
        let current = now()
        var expiredAny = false
        for (sessionId, expiry) in sessions where expiry < current {
            sessions.removeValue(forKey: sessionId)
            expiredAny = true
        }
        return expiredAny
    }

    private func armCleanupTimerIfNeededLocked() {
        guard cleanupTimerEnabled, !sessions.isEmpty, cleanupTimer == nil else {
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: cleanupQueue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            self?.cleanupExpiredSessions()
        }
        timer.resume()
        cleanupTimer = timer
    }

    private func disarmCleanupTimerIfEmptyLocked() -> DispatchSourceTimer? {
        guard sessions.isEmpty, let timer = cleanupTimer else {
            return nil
        }
        cleanupTimer = nil
        return timer
    }

    @discardableResult
    private func updateSleepStateLocked() -> SleepHoldPowerStatus {
        let target: SleepHoldPowerStatus = sessions.isEmpty ? .canSleep : .hold
        let current = powerController.read()
        if current != target {
            if case .success = powerController.set(target) {
                return target
            }
            return current
        }
        return current
    }
}
