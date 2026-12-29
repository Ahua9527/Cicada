import AppKit
import CicadaIPC
import CicadaUI
import Foundation

struct SentinelCommandResult: Codable, Equatable {
    let ok: Bool
    let code: String?
    let message: String
    let status: SentinelStatusSnapshot?
}

struct SentinelStatusSnapshot: Codable, Equatable {
    let state: String
    let activityHint: String
    let recordingEnabled: Bool
    let sleepHoldActive: Bool
    let sleepHoldSessionId: String
    let privacyShieldActive: Bool?
    let privacyShieldTheme: String?

    init(
        state: String,
        activityHint: String,
        recordingEnabled: Bool,
        sleepHoldActive: Bool,
        sleepHoldSessionId: String,
        privacyShieldActive: Bool? = nil,
        privacyShieldTheme: String? = nil
    ) {
        self.state = state
        self.activityHint = activityHint
        self.recordingEnabled = recordingEnabled
        self.sleepHoldActive = sleepHoldActive
        self.sleepHoldSessionId = sleepHoldSessionId
        self.privacyShieldActive = privacyShieldActive
        self.privacyShieldTheme = privacyShieldTheme
    }
}

@MainActor
final class SentinelController: ObservableObject, AlarmEngineDelegate {
    static let shared = SentinelController()

    @Published private(set) var sentry: Sentry?
    @Published private(set) var activityHint: String = ""

    let viewModel = ViewModel.shared
    private var mainWindowOpener: (() -> Void)?
    private var isMacLockedProvider: () -> Bool? = DeviceCheck.isMacLocked
    private var sentryFactory: (() -> Sentry)?
    /// 记录本轮哨兵启动后是否曾处于系统锁屏态：远程或手动在未锁屏时开启哨兵，不因定时轮询看到未锁屏而 1 秒内误停。
    private var sawLockedDuringSession = false

    private init() {}

    var showsSavedClips: Bool {
        sentry?.configuration.sentryRecordingEnabled
            ?? SentryConfigurationManager.shared.cfg.sentryRecordingEnabled
    }

    var statusTitle: String {
        switch viewModel.status {
        case .welcome:
            return "Ready"
        case .running:
            return "Running"
        case .activityDetected:
            return "Activity Detected"
        case .completed:
            return "Completed"
        }
    }

    var localizedStatusTitle: String {
        switch viewModel.status {
        case .welcome:
            return String(localized: "Ready")
        case .running:
            return String(localized: "Running")
        case .activityDetected:
            return String(localized: "Activity Detected")
        case .completed:
            return String(localized: "Completed")
        }
    }

    func handleTimerTick() {
        print("[*] interface timer tik: \(viewModel.status)")
        defer { print("[*] interface timer tik out: \(viewModel.status)") }

        switch viewModel.status {
        case .welcome:
            startFromWelcomeIfLocked()
        case .running:
            completeIfUnlocked()
        case .activityDetected:
            stopAlarmIfUnlocked()
        case .completed:
            rearmIfUnlocked()
        }
    }

    func start() -> SentinelCommandResult {
        AppModel.shared.alarm.delegate = self
        if let sentry, sentry.currentStatus != .idle {
            if isMacLockedProvider() == true {
                sawLockedDuringSession = true
            }
            if !AppModel.shared.privacyShield.isEngaged {
                sentry.showOverlayIfNeeded()
            }
            return result(ok: true, code: "already_running", message: "Sentry is already running")
        }

        let sentry = makeSentry()
        self.sentry = sentry
        sawLockedDuringSession = (isMacLockedProvider() == true)
        sentry.run()
        viewModel.status = .running
        return result(ok: true, code: nil, message: "Sentry started")
    }

    func stop() -> SentinelCommandResult {
        guard sentry != nil, sentry?.currentStatus != .idle else {
            sentry = nil
            AppModel.shared.alarm.reset()
            viewModel.status = .completed
            return result(ok: true, code: "already_stopped", message: "Sentry is not running")
        }

        viewModel.status = .completed
        finishCurrentSession()
        return result(ok: true, code: nil, message: "Sentry stopped")
    }

    func unlockAlarm() -> SentinelCommandResult {
        AppModel.shared.alarm.reset()
        guard let sentry else {
            return result(ok: false, code: "not_running", message: "Sentry is not running")
        }

        sentry.unlockAlarm()
        if viewModel.status == .activityDetected {
            viewModel.status = .running
        }
        return result(ok: true, code: nil, message: "Sentry alarm unlocked")
    }

    /// 控制中心窗口特征:常规层级、可成 key、非面板(排除 NSOpenPanel/NSAlert/菜单栏
    /// 面板)、非子窗口(排除 sheet)、宽度 ≥800(控制中心 minWidth 880;警戒窗 700、
    /// 刘海窗 level 33 均不命中)。internal 供 @testable 测试复用同一谓词。
    static func isControlCenterWindow(_ window: NSWindow) -> Bool {
        window.level == .normal
            && window.canBecomeKey
            && !(window is NSPanel)
            && window.parent == nil
            && window.frame.width >= 800
    }

    func openMainWindow() -> SentinelCommandResult {
        // 去重:已有可见或最小化的控制中心窗口则直接还原并置前,不再调 opener 新建重复窗口。
        if let existing = NSApp.windows.first(where: { Self.isControlCenterWindow($0) && ($0.isVisible || $0.isMiniaturized) }) {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            if existing.isMiniaturized {
                existing.deminiaturize(nil)
            }
            existing.makeKeyAndOrderFront(nil)
            return result(ok: true, code: nil, message: "Sentry window focused")
        }

        let hadOpenableWindow = NSApp.windows.contains { $0.canBecomeKey || $0.isVisible }
        guard mainWindowOpener != nil || hadOpenableWindow || !NSApp.windows.isEmpty else {
            return result(ok: false, code: "window_unavailable", message: "Sentry window unavailable")
        }

        // 先切回 .regular 再触发 WindowGroup opener，确保新创建窗口直接获焦置前而不落到其他应用后方。
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        mainWindowOpener?()

        let bringFront: @MainActor () -> Void = {
            NSApp.activate(ignoringOtherApps: true)
            for window in NSApp.windows where Self.isControlCenterWindow(window) {
                if window.isMiniaturized {
                    window.deminiaturize(nil)
                }
                window.makeKeyAndOrderFront(nil)
            }
        }
        bringFront()
        if !NSApp.windows.contains(where: { Self.isControlCenterWindow($0) && $0.isVisible }) {
            Task { @MainActor in
                bringFront()
            }
        }
        return result(ok: true, code: nil, message: "Sentry window opened")
    }

    func registerMainWindowOpener(_ opener: @escaping () -> Void) {
        mainWindowOpener = opener
    }

    func clearMainWindowOpenerForTesting() {
        mainWindowOpener = nil
    }

    func configureForTesting(
        isMacLocked: @escaping () -> Bool?,
        makeSentry: @escaping () -> Sentry
    ) {
        isMacLockedProvider = isMacLocked
        sentryFactory = makeSentry
    }

    func resetForTesting() {
        sentry?.stop()
        sentry = nil
        activityHint = ""
        AppModel.shared.alarm.reset()
        AppModel.shared.alarm.delegate = nil
        viewModel.status = .welcome
        isMacLockedProvider = DeviceCheck.isMacLocked
        sentryFactory = nil
    }

    func openSavedClips() {
        try? FileManager.default.createDirectory(
            atPath: videoClipDir.path,
            withIntermediateDirectories: true
        )
        NSWorkspace.shared.selectFile(
            nil,
            inFileViewerRootedAtPath: videoClipDir.path
        )
    }

    func showSleepHoldStatus() {
        let status = statusSnapshot()
        let holdState = status.sleepHoldActive ? String(localized: "Holding") : String(localized: "Idle")
        let session = status.sleepHoldActive
            ? status.sleepHoldSessionId
            : String(localized: "No current session")
        let currentHoldLabel = String(localized: "Current Hold")
        let sessionLabel = String(localized: "Session")
        let alert = NSAlert()
        alert.messageText = String(localized: "Sleep Hold Session")
        alert.informativeText = "\(currentHoldLabel): \(holdState)\n\(sessionLabel): \(session)"
        alert.addButton(withTitle: String(localized: "OK"))
        alert.runModal()
    }

    func statusResponse() -> SentinelCommandResult {
        result(ok: true, code: nil, message: statusTitle)
    }

    /// 系统确认锁屏后撤掉已有幕帘，避免解锁系统后再次解锁幕帘，并确保锁屏守护与浮层就绪。
    func systemLockConfirmed() {
        guard isMacLockedProvider() == true else { return }
        let shield = AppModel.shared.privacyShield
        if shield.isEngaged { shield.disengage() }
        if let sentry, sentry.currentStatus != .idle {
            sawLockedDuringSession = true
        }
        startFromWelcomeIfLocked()
        sentry?.showOverlayIfNeeded()
    }

    func statusSnapshot() -> SentinelStatusSnapshot {
        let config = SentryConfigurationManager.shared
        let sleepHoldId = config.sleepHoldSessionIdentifier
        let shield = AppModel.shared.privacyShield
        return SentinelStatusSnapshot(
            state: statusTitle,
            activityHint: activityHint,
            recordingEnabled: showsSavedClips,
            sleepHoldActive: config.hasSleepHoldSession,
            sleepHoldSessionId: sleepHoldId,
            privacyShieldActive: shield.isEngaged,
            privacyShieldTheme: shield.activeTheme.rawValue
        )
    }

    /// 供同进程 `SentinelsModel` 直接在 `@MainActor` 读取实时状态（零 `sentinel.sock` UDS / 零 JSON 编解码）。
    func currentStatusPayload() -> CicadaIPC.SentinelStatusSnapshot {
        let snap = statusSnapshot()
        return CicadaIPC.SentinelStatusSnapshot(
            state: snap.state,
            activityHint: snap.activityHint,
            recordingEnabled: snap.recordingEnabled,
            sleepHoldActive: snap.sleepHoldActive,
            sleepHoldSessionId: snap.sleepHoldSessionId,
            privacyShieldActive: snap.privacyShieldActive,
            privacyShieldTheme: snap.privacyShieldTheme
        )
    }

    private func startFromWelcomeIfLocked() {
        guard viewModel.status == .welcome else { return }
        guard SentryConfigurationManager.shared.hasTriggerEnabled else { return }
        guard sentry == nil || sentry?.currentStatus == .idle else { return }
        guard let isLocked = isMacLockedProvider(), isLocked else { return }
        _ = start()
    }

    private func completeIfUnlocked() {
        guard viewModel.status == .running else { return }
        guard sentry != nil else { return }
        let isLocked = isMacLockedProvider() ?? true
        if isLocked {
            sawLockedDuringSession = true
            return
        }
        // 若为未锁屏状态下远程/手动布防，保持运行直到经历过锁屏后再解锁或显式 stop
        guard sawLockedDuringSession else { return }
        sawLockedDuringSession = false
        viewModel.status = .completed
        finishCurrentSession()
    }

    private func stopAlarmIfUnlocked() {
        guard viewModel.status == .activityDetected else { return }
        guard sentry != nil else { return }
        let isLocked = isMacLockedProvider() ?? true
        if isLocked {
            sawLockedDuringSession = true
            return
        }
        guard sawLockedDuringSession else { return }
        sawLockedDuringSession = false
        viewModel.status = .completed
        finishCurrentSession()
    }

    private func rearmIfUnlocked() {
        guard viewModel.status == .completed else { return }
        guard isMacLockedProvider() == false else { return }
        viewModel.status = .welcome
    }

    private func makeSentry() -> Sentry {
        if let sentryFactory {
            return sentryFactory()
        }

        // 自动守护关闭时，主动布防只为这一次补齐监测条件，不改本机偏好和告警方式。
        var configuration = SentryConfigurationManager.shared.cfg
        if !configuration.hasTriggerEnabled { configuration.setDefaultTriggers(enabled: true) }
        let sentry = Sentry(configuration: configuration) { [weak self] alarmingReason in
            guard let self else { return }
            print("[*] alarming reason: \(alarmingReason)")
            viewModel.status = .activityDetected
            activityHint = String(
                format: String(localized: "An alarm was triggered at: %@. Reason: %@"),
                Date().formatted(),
                alarmingReason
            )
            AppModel.shared.alarm.activate(reason: alarmingReason)
        }
        return sentry
    }

    private func finishCurrentSession() {
        AppModel.shared.alarm.reset()
        let currentSentry = sentry
        sentry = nil
        currentSentry?.stop()
    }

    func alarmDidStop() async {
        _ = stop()
    }

    private func result(ok: Bool, code: String?, message: String) -> SentinelCommandResult {
        SentinelCommandResult(
            ok: ok,
            code: code,
            message: message,
            status: statusSnapshot()
        )
    }
}
