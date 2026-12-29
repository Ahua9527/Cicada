import CicadaCore
import Foundation
import IOKit
import IOKit.pwr_mgt

final class NativeDisplayController: NativeDisplayControlling {
    func sleepDisplays() -> Result<Void, NativeCommandError> {
        // 由带显示控制权限的系统工具请求熄屏。请求失败时它可能只写入 stderr，仍以 0 退出。
        let result = ProcessRunner().run("/usr/bin/pmset", args: ["displaysleepnow"])
        guard result.code == 0, result.stderr.isEmpty else {
            let reason = result.stderr.isEmpty ? "退出码 \(result.code)" : result.stderr
            return .failure(.message("熄屏失败：\(reason)"))
        }
        return .success(())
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

        let service = IORegistryEntryFromPath(kIOMainPortDefault, "IOService:/IOResources/IODisplayWrangler")
        guard service != 0 else {
            return .failure(.message("无法连接显示器电源管理服务"))
        }
        defer { IOObjectRelease(service) }

        let result = IORegistryEntrySetCFProperty(service, "IORequestIdle" as CFString, kCFBooleanFalse)
        guard result == kIOReturnSuccess else {
            return .failure(.message("唤醒显示器失败: \(describeIOStatus(result))"))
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
