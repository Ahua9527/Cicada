import Foundation

enum NativeCommandError: Error {
    case message(String)

    var message: String {
        switch self {
        case let .message(text):
            return text
        }
    }
}

protocol NativeLockControlling {
    var isScreenLocked: Bool? { get }
    func lockScreen() -> Result<Void, NativeCommandError>
    func isAccessibilityTrusted() -> Bool
}

protocol NativePowerControlling: AnyObject {
    var noSleepAssertionActive: Bool { get }

    func startNoSleepAssertion() -> Result<String, NativeCommandError>
    func stopNoSleepAssertion() -> Result<String, NativeCommandError>
    func batteryDescription() -> String?
}

protocol NativeDisplayControlling {
    func sleepDisplays() -> Result<Void, NativeCommandError>
    func wakeDisplays() -> Result<Void, NativeCommandError>
}
