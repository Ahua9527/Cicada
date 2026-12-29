import Darwin
import Foundation
import IOKit

public protocol SleepHoldPowerControlling: AnyObject {
    func read() -> SleepHoldPowerStatus
    func set(_ status: SleepHoldPowerStatus) -> Result<Void, Error>
}

public final class SleepHoldIOPowerController: SleepHoldPowerControlling {
    private static let rootDomainPath = "IOPower:/IOPowerConnection/IOPMrootDomain"
    private static let sleepDisabledKey: CFString = "SleepDisabled" as CFString

    private let lock = NSLock()
    private var rootDomainEntry: io_registry_entry_t

    public init() {
        self.rootDomainEntry = IORegistryEntryFromPath(kIOMainPortDefault, Self.rootDomainPath)
    }

    deinit {
        if rootDomainEntry != 0 {
            IOObjectRelease(rootDomainEntry)
            rootDomainEntry = 0
        }
    }

    private func cachedRootDomainEntry() -> io_registry_entry_t {
        lock.lock()
        defer { lock.unlock() }
        if rootDomainEntry == 0 {
            rootDomainEntry = IORegistryEntryFromPath(kIOMainPortDefault, Self.rootDomainPath)
        }
        return rootDomainEntry
    }

    /// 直接通过缓存的 `IOPMrootDomain` 句柄调用 `IORegistryEntryCreateCFProperty`：
    /// 避免每次 `IORegistryEntryFromPath` + 必败的 `IORegistryEntryGetProperty` (`kIOReturnUnsupported`) + `IOObjectRelease` 三次 Mach 往返。
    public func read() -> SleepHoldPowerStatus {
        let entry = cachedRootDomainEntry()
        guard entry != 0 else {
            return .unknown
        }
        guard let prop = IORegistryEntryCreateCFProperty(
            entry,
            Self.sleepDisabledKey,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue(), let value = prop as? Bool else {
            return .unknown
        }
        return value ? .hold : .canSleep
    }

    public func set(_ status: SleepHoldPowerStatus) -> Result<Void, Error> {
        let value: CFTypeRef
        switch status {
        case .canSleep:
            value = kCFBooleanFalse
        case .hold:
            value = kCFBooleanTrue
        case .unknown:
            return .failure(SleepHoldPowerError.invalidStatus)
        }

        let ret = Self.ioPMSetSystemPowerSetting(Self.sleepDisabledKey, value)
        guard ret == kIOReturnSuccess else {
            return .failure(NSError(domain: "IOPMSetSystemPowerSetting", code: Int(ret)))
        }
        return .success(())
    }

    private typealias SetSystemPowerSetting = @convention(c) (CFString, CFTypeRef) -> IOReturn

    private static let ioPMSetSystemPowerSetting: SetSystemPowerSetting = {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/Versions/A/IOKit", RTLD_NOW) else {
            fatalError("Failed to load IOKit framework")
        }
        guard let symbol = dlsym(handle, "IOPMSetSystemPowerSetting") else {
            fatalError("Failed to load IOPMSetSystemPowerSetting")
        }
        return unsafeBitCast(symbol, to: SetSystemPowerSetting.self)
    }()
}

enum SleepHoldPowerError: Error {
    case invalidStatus
}
