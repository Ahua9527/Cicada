import Foundation

enum RelayDisconnectionAction: Equatable {
    case stop
    case reconnect
}

enum RelayConnectionLifecycle {
    static func disconnectionAction(
        isStopping: Bool,
        autoConnect: Bool,
        enableAutoReconnect: Bool
    ) -> RelayDisconnectionAction {
        if isStopping || !autoConnect || !enableAutoReconnect {
            return .stop
        }
        return .reconnect
    }

    /// 第 attempt 次重连前的等待时间：逐次拉长，最长 60 秒。
    /// 重连不设次数上限，避免断网超过若干分钟后永久放弃，必须手动重启 daemon。
    static func reconnectDelayMs(
        attempt: Int,
        reconnectIntervalMs: Int
    ) -> Int {
        let baseDelay = max(1_000, reconnectIntervalMs)
        let boundedAttempt = max(1, min(attempt, 60))
        return min(baseDelay * boundedAttempt, 60_000)
    }

    /// 面向瞬断快速自愈的带抖动指数退避：
    /// - 瞬断/正常断连（如 4004 / receive_failed / pong_timeout）首次尝试从 250ms 起步并按指数翻倍（250ms → 500ms → 1s → 2s … 封顶 60s）；
    /// - HTTP 4xx 拒绝或配置/身份加载失败保留配置基线退避，避免高频重试打爆鉴权端点；
    /// - 叠加 ±15% 抖动（测试可传入固定 `jitterUnit ∈ [0, 1]`）打散并发重连风暴。
    static func fastJitteredReconnectDelayMs(
        attempt: Int,
        reconnectIntervalMs: Int,
        reason: String,
        jitterUnit: Double = Double.random(in: 0 ... 1)
    ) -> Int {
        let boundedAttempt = max(1, attempt)
        let isHardFailure = reason.hasPrefix("http_4")
            || reason == "registration_load_failed"
            || reason == "invalid_relay_url"

        let rawBase: Int
        let minDelay: Int
        if isHardFailure {
            rawBase = reconnectDelayMs(attempt: boundedAttempt, reconnectIntervalMs: reconnectIntervalMs)
            minDelay = 1_000
        } else {
            let initialFastMs = min(250, max(100, reconnectIntervalMs))
            let shift = min(boundedAttempt - 1, 9)
            rawBase = min(initialFastMs * (1 << shift), 60_000)
            minDelay = 100
        }

        let clampedJitter = max(0.0, min(1.0, jitterUnit))
        let jitterFactor = 0.85 + clampedJitter * 0.30
        let jittered = Int((Double(rawBase) * jitterFactor).rounded())
        return max(minDelay, min(60_000, jittered))
    }

    /// 心跳超时判定：只在有已发出但未应答的 ping 时才可能超时。
    /// 空闲连接（无未完成 ping）不算超时——ping 间隔（heartbeatInterval）通常
    /// 大于 connectionTimeout，旧实现用 lastPongAt 新鲜度判定会让连接在
    /// 首个心跳发出前就被误杀（真机复现：连接后 10s 必断）。
    static func isPongTimedOut(
        awaitingPongSince: Date?,
        now: Date,
        timeoutMs: Int
    ) -> Bool {
        guard let awaitingPongSince else { return false }
        return now.timeIntervalSince(awaitingPongSince) * 1_000 > Double(timeoutMs)
    }
}
