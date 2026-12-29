import ApplicationServices
import CicadaCore
import Darwin
import Foundation

final class NativeLockController: NativeLockControlling {
    private typealias SACLockScreenImmediateFn = @convention(c) () -> Void
    static let screenLockedNotification = Notification.Name("com.apple.screenIsLocked")
    static let defaultConfirmTimeout: TimeInterval = 1.0
    private static let fallbackPollIntervalsMs: [Int] = [5, 10, 20]

    /// `login.framework` 位于系统 dyld 共享缓存中，进程内仅解析一次函数符号避免重复 `dlopen`/`dlsym`/`dlclose`。
    private static let sacLockScreenImmediate: SACLockScreenImmediateFn? = {
        let path = "/System/Library/PrivateFrameworks/login.framework/Versions/A/login"
        guard let handle = dlopen(path, RTLD_LAZY) else { return nil }
        guard let sym = dlsym(handle, "SACLockScreenImmediate") else {
            dlclose(handle)
            return nil
        }
        return unsafeBitCast(sym, to: SACLockScreenImmediateFn.self)
    }()

    private let isScreenLockedProvider: () -> Bool?
    private let triggerLockHandler: (() -> Result<Void, NativeCommandError>)?
    private let notificationCenter: NotificationCenter
    private let notificationName: Notification.Name
    private let confirmTimeout: TimeInterval

    init(
        isScreenLockedProvider: @escaping () -> Bool? = { MacSession.isScreenLocked },
        triggerLockHandler: (() -> Result<Void, NativeCommandError>)? = nil,
        notificationCenter: NotificationCenter = DistributedNotificationCenter.default(),
        notificationName: Notification.Name = NativeLockController.screenLockedNotification,
        confirmTimeout: TimeInterval = NativeLockController.defaultConfirmTimeout
    ) {
        self.isScreenLockedProvider = isScreenLockedProvider
        self.triggerLockHandler = triggerLockHandler
        self.notificationCenter = notificationCenter
        self.notificationName = notificationName
        self.confirmTimeout = confirmTimeout
    }

    var isScreenLocked: Bool? { isScreenLockedProvider() }

    func lockScreen() -> Result<Void, NativeCommandError> {
        if isScreenLocked == true { return .success(()) }

        // 先订阅系统锁屏通知再触发锁屏，避免竞态丢事件，同时保留渐进式短轮询兜底。
        let semaphore = DispatchSemaphore(value: 0)
        let observer = notificationCenter.addObserver(
            forName: notificationName,
            object: nil,
            queue: nil
        ) { _ in
            semaphore.signal()
        }
        defer {
            notificationCenter.removeObserver(observer)
        }

        let triggerResult = triggerLockHandler?() ?? requestLock()
        if case let .failure(error) = triggerResult { return .failure(error) }
        if isScreenLocked == true { return .success(()) }

        let deadlineNanos = DispatchTime.now().uptimeNanoseconds
            &+ UInt64(max(confirmTimeout, 0) * 1_000_000_000)
        var backoffIndex = 0

        while true {
            let nowNanos = DispatchTime.now().uptimeNanoseconds
            if nowNanos >= deadlineNanos {
                break
            }
            let remainingNanos = deadlineNanos - nowNanos
            let sliceMs = Self.fallbackPollIntervalsMs[min(backoffIndex, Self.fallbackPollIntervalsMs.count - 1)]
            let waitNanos = min(remainingNanos, UInt64(sliceMs) * 1_000_000)
            _ = semaphore.wait(timeout: DispatchTime(uptimeNanoseconds: nowNanos &+ waitNanos))

            if isScreenLocked == true { return .success(()) }
            if backoffIndex + 1 < Self.fallbackPollIntervalsMs.count {
                backoffIndex += 1
            }
        }

        return isScreenLocked == true
            ? .success(())
            : .failure(.message("未能确认 Mac 已锁屏，请重试"))
    }

    private func requestLock() -> Result<Void, NativeCommandError> {
        // 首选 macOS 原生 login.framework 的 SACLockScreenImmediate：免辅助功能权限、可在 LaunchAgent 中即时真锁屏。
        if invokeSACLockScreenImmediate() {
            return .success(())
        }

        guard isAccessibilityTrusted() else {
            return .failure(.message("锁屏需要辅助功能权限，请在系统设置中允许 Cicada 控制这台 Mac"))
        }

        guard let source = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 12, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 12, keyDown: false) else {
            return .failure(.message("无法创建锁屏快捷键事件"))
        }

        let flags: CGEventFlags = [.maskCommand, .maskControl]
        keyDown.flags = flags
        keyUp.flags = flags
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return .success(())
    }

    func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    private func invokeSACLockScreenImmediate() -> Bool {
        guard let fn = Self.sacLockScreenImmediate else { return false }
        fn()
        return true
    }
}
