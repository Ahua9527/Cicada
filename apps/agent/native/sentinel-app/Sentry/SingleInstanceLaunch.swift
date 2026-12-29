import AppKit
import Darwin
import Foundation

enum ProcessLockAcquisition: Equatable {
    case acquired
    case contended
    case unavailable
}

final class SingleInstanceProcessLock {
    private var descriptor: Int32 = -1

    deinit {
        guard descriptor >= 0 else { return }
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }

    func acquire(at path: String) -> ProcessLockAcquisition {
        guard descriptor < 0 else { return .acquired }

        do {
            try FileManager.default.createDirectory(
                at: URL(fileURLWithPath: path).deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            return .unavailable
        }

        let candidate = open(path, O_CREAT | O_RDWR | O_CLOEXEC, mode_t(0o600))
        guard candidate >= 0 else { return .unavailable }
        guard flock(candidate, LOCK_EX | LOCK_NB) == 0 else {
            let acquisition = errno == EWOULDBLOCK ? ProcessLockAcquisition.contended : .unavailable
            close(candidate)
            return acquisition
        }

        descriptor = candidate
        return .acquired
    }
}

enum SingleInstanceLaunchDecision: Equatable {
    case launch
    case activateExisting(pid_t)
    case replaceExisting([pid_t])
}

enum StartupRegistrationAction: Equatable {
    case none
    case disableLoginItem
}

enum StartupRegistrationPolicy {
    static func isManagedLaunch(environment: [String: String]) -> Bool {
        guard let socketPath = environment["CICADA_SENTINEL_SOCKET"] else { return false }
        return !socketPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func action(
        isRunningTests: Bool,
        environment: [String: String],
        isLoginItemEnabled: () -> Bool
    ) -> StartupRegistrationAction {
        guard !isRunningTests,
              isManagedLaunch(environment: environment),
              isLoginItemEnabled()
        else {
            return .none
        }
        return .disableLoginItem
    }
}

enum SingleInstanceLaunchPolicy {
    static func evaluate(
        currentProcessIdentifier: pid_t,
        isManagedLaunch: Bool,
        runningProcessIdentifiers: [pid_t]
    ) -> SingleInstanceLaunchDecision {
        let existingProcessIdentifiers = runningProcessIdentifiers
            .filter { $0 != currentProcessIdentifier }
            .sorted()
        guard let firstExistingProcessIdentifier = existingProcessIdentifiers.first else {
            return .launch
        }
        return isManagedLaunch
            ? .replaceExisting(existingProcessIdentifiers)
            : .activateExisting(firstExistingProcessIdentifier)
    }
}

/// 基于 `kqueue(EVFILT_PROC, NOTE_EXIT)` 的事件驱动进程退出等待器，
/// 消除 50ms/100ms 固定 `Thread.sleep` 轮询延迟；遇到无法监听的 PID 时退化为短渐进退避（10ms → 20ms → 50ms）。
enum ProcessExitWaiter {
    static func waitForExit(of processIdentifiers: [pid_t], timeout: TimeInterval) -> Bool {
        var remaining = Set(processIdentifiers.filter { $0 > 0 })
        guard !remaining.isEmpty else { return true }

        let timeoutNs = UInt64(max(0, timeout) * 1_000_000_000)
        let deadline = DispatchTime.now().uptimeNanoseconds &+ timeoutNs

        let kq = kqueue()
        guard kq >= 0 else {
            return waitWithProgressiveBackoff(remaining: &remaining, deadline: deadline)
        }
        defer { close(kq) }

        var fallbackPIDs = Set<pid_t>()
        for pid in Array(remaining) {
            var kev = kevent(
                ident: UInt(pid),
                filter: Int16(EVFILT_PROC),
                flags: UInt16(EV_ADD | EV_ENABLE | EV_ONESHOT),
                fflags: UInt32(NOTE_EXIT),
                data: 0,
                udata: nil
            )
            if kevent(kq, &kev, 1, nil, 0, nil) < 0 {
                if errno == ESRCH {
                    remaining.remove(pid)
                } else {
                    remaining.remove(pid)
                    fallbackPIDs.insert(pid)
                }
            }
        }

        var events = Array(repeating: Darwin.kevent(), count: max(1, min(remaining.count, 16)))
        while !remaining.isEmpty {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { break }
            let remainingNs = deadline - now
            var ts = timespec(
                tv_sec: Int(remainingNs / 1_000_000_000),
                tv_nsec: Int(remainingNs % 1_000_000_000)
            )
            let count = kevent(kq, nil, 0, &events, Int32(events.count), &ts)
            if count > 0 {
                for index in 0 ..< Int(count) {
                    remaining.remove(pid_t(events[index].ident))
                }
            } else if count == 0 {
                break
            } else if errno != EINTR {
                fallbackPIDs.formUnion(remaining)
                remaining.removeAll()
                break
            }
        }

        if !remaining.isEmpty {
            return false
        }
        if !fallbackPIDs.isEmpty {
            return waitWithProgressiveBackoff(remaining: &fallbackPIDs, deadline: deadline)
        }
        return true
    }

    private static func waitWithProgressiveBackoff(
        remaining: inout Set<pid_t>,
        deadline: UInt64
    ) -> Bool {
        let backoffSchedule: [TimeInterval] = [0.01, 0.02, 0.05]
        var step = 0
        while !remaining.isEmpty {
            remaining = remaining.filter { kill($0, 0) == 0 || errno == EPERM }
            if remaining.isEmpty { return true }
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { break }
            let remainingSec = Double(deadline - now) / 1_000_000_000.0
            let sleepDuration = min(backoffSchedule[min(step, backoffSchedule.count - 1)], remainingSec)
            if sleepDuration > 0 {
                Thread.sleep(forTimeInterval: sleepDuration)
            }
            step += 1
        }
        return remaining.allSatisfy { kill($0, 0) != 0 && errno == ESRCH }
    }
}

enum SingleInstanceLaunchCoordinator {
    private static let processLock = SingleInstanceProcessLock()

    static func shouldLaunch(isManagedLaunch: Bool) -> Bool {
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else { return true }

        let currentProcessIdentifier = getpid()
        let runningApplications = otherRunningApplications(
            bundleIdentifier: bundleIdentifier,
            currentProcessIdentifier: currentProcessIdentifier
        )
        let decision = SingleInstanceLaunchPolicy.evaluate(
            currentProcessIdentifier: currentProcessIdentifier,
            isManagedLaunch: isManagedLaunch,
            runningProcessIdentifiers: runningApplications.map(\.processIdentifier)
        )

        switch decision {
        case .launch:
            break
        case let .activateExisting(processIdentifier):
            runningApplications
                .first { $0.processIdentifier == processIdentifier }?
                .activate(options: [.activateIgnoringOtherApps])
            return false
        case let .replaceExisting(processIdentifiers):
            let duplicates = runningApplications.filter {
                processIdentifiers.contains($0.processIdentifier)
            }
            guard terminateAndWait(for: duplicates) else { return false }
        }

        let lockPath = CicadaSentinelPaths.sentinelSocketPath() + ".instance.lock"
        switch processLock.acquire(at: lockPath) {
        case .acquired, .unavailable:
            return true
        case .contended:
            return resolveLockContention(
                bundleIdentifier: bundleIdentifier,
                currentProcessIdentifier: currentProcessIdentifier,
                isManagedLaunch: isManagedLaunch,
                lockPath: lockPath
            )
        }
    }

    private static func resolveLockContention(
        bundleIdentifier: String,
        currentProcessIdentifier: pid_t,
        isManagedLaunch: Bool,
        lockPath: String
    ) -> Bool {
        let runningApplications = waitForOtherRunningApplications(
            bundleIdentifier: bundleIdentifier,
            currentProcessIdentifier: currentProcessIdentifier
        )
        guard isManagedLaunch else {
            runningApplications.first?.activate(options: [.activateIgnoringOtherApps])
            return false
        }
        guard !runningApplications.isEmpty,
              terminateAndWait(for: runningApplications)
        else {
            return false
        }
        return processLock.acquire(at: lockPath) == .acquired
    }

    private static func otherRunningApplications(
        bundleIdentifier: String,
        currentProcessIdentifier: pid_t
    ) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .filter {
                $0.processIdentifier != currentProcessIdentifier && !$0.isTerminated
            }
    }

    private static func waitForOtherRunningApplications(
        bundleIdentifier: String,
        currentProcessIdentifier: pid_t,
        timeout: TimeInterval = 1
    ) -> [NSRunningApplication] {
        let deadline = Date().addingTimeInterval(timeout)
        let backoffSchedule: [TimeInterval] = [0.01, 0.02, 0.05]
        var step = 0
        repeat {
            let applications = otherRunningApplications(
                bundleIdentifier: bundleIdentifier,
                currentProcessIdentifier: currentProcessIdentifier
            )
            if !applications.isEmpty {
                return applications
            }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }
            Thread.sleep(forTimeInterval: min(backoffSchedule[min(step, backoffSchedule.count - 1)], remaining))
            step += 1
        } while Date() < deadline
        return []
    }

    private static func terminateAndWait(for applications: [NSRunningApplication]) -> Bool {
        let processIdentifiers = applications.map(\.processIdentifier)
        applications.forEach { $0.terminate() }
        if waitForTermination(of: processIdentifiers, timeout: 2) {
            return true
        }

        applications.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
        return waitForTermination(of: processIdentifiers, timeout: 1)
    }

    static func waitForTermination(
        of processIdentifiers: [pid_t],
        timeout: TimeInterval
    ) -> Bool {
        ProcessExitWaiter.waitForExit(of: processIdentifiers, timeout: timeout)
    }
}
