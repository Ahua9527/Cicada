import Darwin
import Foundation
import IOKit
import IOKit.pwr_mgt

final class NativeDisplayController: NativeDisplayControlling {
    private typealias SLSDisplayManagerRequestDisplaysIdleFn = @convention(c) () -> Int32

    /// 熄灭显示器：在 Apple Silicon 上 `IODisplayWrangler/IORequestIdle` 已失效，
    /// 优先调用与系统原生息屏同源的 `SkyLight.framework` `SLSDisplayManagerRequestDisplaysIdle()`（纯进程内调用），
    /// 不可用时再回退旧版 `IODisplayWrangler/IORequestIdle`。
    func sleepDisplays() -> Result<Void, NativeCommandError> {
        if let status = invokeSLSDisplayManagerRequestDisplaysIdle() {
            if status == 0 {
                return .success(())
            }
            return .failure(.message("显示器休眠调用失败: \(describeIOStatus(status))"))
        }
        return setLegacyDisplayWranglerIdle(true)
    }

    /// 唤醒显示器：通过 `IOKit.pwr_mgt` 原生 `IOPMAssertionDeclareUserActivity` 声明本机用户活动
    /// （兼容 Apple Silicon 与 Intel，无需外部进程），保持 2 秒后释放断言，确保内建与外接屏完整点亮。
    func wakeDisplays() -> Result<Void, NativeCommandError> {
        var assertionID: IOPMAssertionID = 0
        let status = IOPMAssertionDeclareUserActivity(
            "Cicada Display Wake" as CFString,
            kIOPMUserActiveLocal,
            &assertionID
        )
        if status == kIOReturnSuccess {
            let idToRelease = assertionID
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0) {
                IOPMAssertionRelease(idToRelease)
            }
            return .success(())
        }
        return setLegacyDisplayWranglerIdle(false)
    }

    private func invokeSLSDisplayManagerRequestDisplaysIdle() -> Int32? {
        let path = "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight"
        guard let handle = dlopen(path, RTLD_LAZY) else { return nil }
        defer { dlclose(handle) }
        guard let sym = dlsym(handle, "SLSDisplayManagerRequestDisplaysIdle") else { return nil }
        let fn = unsafeBitCast(sym, to: SLSDisplayManagerRequestDisplaysIdleFn.self)
        return fn()
    }

    private func setLegacyDisplayWranglerIdle(_ idle: Bool) -> Result<Void, NativeCommandError> {
        let service = IORegistryEntryFromPath(kIOMainPortDefault, "IOService:/IOResources/IODisplayWrangler")
        guard service != 0 else {
            return .failure(.message("无法连接显示器电源管理服务"))
        }
        defer { IOObjectRelease(service) }

        let value: CFBoolean = idle ? kCFBooleanTrue : kCFBooleanFalse
        let result = IORegistryEntrySetCFProperty(service, "IORequestIdle" as CFString, value)
        guard result == kIOReturnSuccess else {
            let verb = idle ? "显示器休眠调用失败" : "唤醒显示器失败"
            return .failure(.message("\(verb): \(describeIOStatus(result))"))
        }
        return .success(())
    }

    private func describeIOStatus(_ status: IOReturn) -> String {
        if let message = mach_error_string(status) {
            return String(cString: message)
        }
        return "IOReturn(\(status))"
    }
}
