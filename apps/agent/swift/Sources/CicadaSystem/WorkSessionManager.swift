import Foundation

public struct WorkSessionSnapshot: Equatable, Sendable {
    public let sessionId: String
    public let leaseMinutes: Int
    public let startedAtMs: Int64
    public let expiresAtMs: Int64
    public let remainingSeconds: Int
    public let autoLockOnExpiry: Bool

    public init(
        sessionId: String,
        leaseMinutes: Int,
        startedAtMs: Int64,
        expiresAtMs: Int64,
        remainingSeconds: Int,
        autoLockOnExpiry: Bool
    ) {
        self.sessionId = sessionId
        self.leaseMinutes = leaseMinutes
        self.startedAtMs = startedAtMs
        self.expiresAtMs = expiresAtMs
        self.remainingSeconds = remainingSeconds
        self.autoLockOnExpiry = autoLockOnExpiry
    }
}

/// 真实工作会话租约计时器：在租约到期时自动触发释放防休眠（并可按策略升级系统锁屏）。
public final class WorkSessionManager: @unchecked Sendable {
    private struct ActiveState {
        let sessionId: String
        let leaseMinutes: Int
        let startedAtMs: Int64
        let expiresAtMs: Int64
        let autoLockOnExpiry: Bool
        var timer: DispatchSourceTimer?
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.cicada.work-session.timer")
    private var state: ActiveState?

    public init() {}

    deinit {
        cancelTimerOnly()
    }

    @discardableResult
    public func start(
        leaseMinutes: Int,
        autoLockOnExpiry: Bool = false,
        now: Date = Date(),
        durationOverrideSeconds: TimeInterval? = nil,
        onExpire: @escaping @Sendable (_ autoLock: Bool) -> Void
    ) -> WorkSessionSnapshot {
        let clampedMinutes = min(max(leaseMinutes, 15), 480)
        let durationSeconds = durationOverrideSeconds ?? TimeInterval(clampedMinutes * 60)
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let expiresAtMs = nowMs + Int64((durationSeconds * 1000.0).rounded())
        let sessionId = "ws_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased())"

        let timer = DispatchSource.makeTimerSource(queue: queue)
        let delayMs = max(10, Int((durationSeconds * 1000.0).rounded()))
        timer.schedule(deadline: .now() + .milliseconds(delayMs))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let shouldFire: Bool = self.lock.withLock {
                guard self.state?.sessionId == sessionId else { return false }
                self.state?.timer?.cancel()
                self.state = nil
                return true
            }
            if shouldFire {
                onExpire(autoLockOnExpiry)
            }
        }

        lock.withLock {
            state?.timer?.cancel()
            state = ActiveState(
                sessionId: sessionId,
                leaseMinutes: clampedMinutes,
                startedAtMs: nowMs,
                expiresAtMs: expiresAtMs,
                autoLockOnExpiry: autoLockOnExpiry,
                timer: timer
            )
        }
        timer.resume()

        return WorkSessionSnapshot(
            sessionId: sessionId,
            leaseMinutes: clampedMinutes,
            startedAtMs: nowMs,
            expiresAtMs: expiresAtMs,
            remainingSeconds: max(0, Int(durationSeconds.rounded())),
            autoLockOnExpiry: autoLockOnExpiry
        )
    }

    public func stop() {
        cancelTimerOnly()
    }

    public func currentSnapshot(now: Date = Date()) -> WorkSessionSnapshot? {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        return lock.withLock {
            guard let active = state else { return nil }
            let remainingMs = max(0, active.expiresAtMs - nowMs)
            return WorkSessionSnapshot(
                sessionId: active.sessionId,
                leaseMinutes: active.leaseMinutes,
                startedAtMs: active.startedAtMs,
                expiresAtMs: active.expiresAtMs,
                remainingSeconds: Int((Double(remainingMs) / 1000.0).rounded(.up)),
                autoLockOnExpiry: active.autoLockOnExpiry
            )
        }
    }

    private func cancelTimerOnly() {
        lock.withLock {
            state?.timer?.cancel()
            state = nil
        }
    }
}
