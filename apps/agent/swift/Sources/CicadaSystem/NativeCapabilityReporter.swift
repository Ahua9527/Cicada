import Foundation

public struct NativeCapabilitySnapshot: Codable, Equatable {
    public let accessibilityTrusted: Bool
    public let noSleepAssertionActive: Bool
    public let sleepHoldActive: Bool

    public init(
        accessibilityTrusted: Bool,
        noSleepAssertionActive: Bool,
        sleepHoldActive: Bool = false
    ) {
        self.accessibilityTrusted = accessibilityTrusted
        self.noSleepAssertionActive = noSleepAssertionActive
        self.sleepHoldActive = sleepHoldActive
    }

    public func dictionary() -> [String: Any] {
        [
            "accessibilityTrusted": accessibilityTrusted,
            "noSleepAssertionActive": noSleepAssertionActive,
            "sleepHoldActive": sleepHoldActive,
        ]
    }
}

public final class NativeCapabilityReporter {
    private let lockController: any NativeLockControlling
    private let powerController: any NativePowerControlling

    public convenience init() {
        self.init(
            lockController: NativeLockController(),
            powerController: NativePowerController()
        )
    }

    init(
        lockController: any NativeLockControlling,
        powerController: any NativePowerControlling
    ) {
        self.lockController = lockController
        self.powerController = powerController
    }

    public func snapshot() -> NativeCapabilitySnapshot {
        NativeCapabilitySnapshot(
            accessibilityTrusted: lockController.isAccessibilityTrusted(),
            noSleepAssertionActive: powerController.noSleepAssertionActive
        )
    }
}
