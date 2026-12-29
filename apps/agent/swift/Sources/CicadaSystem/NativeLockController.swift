import ApplicationServices
import CicadaCore
import Darwin
import Foundation

final class NativeLockController: NativeLockControlling {
    private typealias SACLockScreenImmediateFn = @convention(c) () -> Void

    var isScreenLocked: Bool? { MacSession.isScreenLocked }

    func lockScreen() -> Result<Void, NativeCommandError> {
        if isScreenLocked == true { return .success(()) }
        if case let .failure(error) = requestLock() { return .failure(error) }
        // 发出快捷键或调用系统接口并不表示登录窗口已经接管。调用方在后台等待确认。
        for _ in 0..<25 {
            if isScreenLocked == true { return .success(()) }
            Thread.sleep(forTimeInterval: 0.04)
        }
        return .failure(.message("未能确认 Mac 已锁屏，请重试"))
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
        let path = "/System/Library/PrivateFrameworks/login.framework/Versions/A/login"
        guard let handle = dlopen(path, RTLD_LAZY) else { return false }
        defer { dlclose(handle) }
        guard let sym = dlsym(handle, "SACLockScreenImmediate") else { return false }
        let fn = unsafeBitCast(sym, to: SACLockScreenImmediateFn.self)
        fn()
        return true
    }
}
