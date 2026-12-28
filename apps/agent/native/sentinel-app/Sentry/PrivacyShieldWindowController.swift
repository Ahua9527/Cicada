import AppKit
import CicadaUI
import LocalAuthentication
import SwiftUI

/// 原生 AppKit 全屏无边框 Privacy Shield 窗口控制器。
///
/// 职责：
/// - 在不锁定 macOS 会话的前提下，为每块外接/内建屏幕铺设 `.screenSaver` 层级不透明窗口，
///   保持 WindowServer 活跃以支持 GUI 自动化测试继续运行。
/// - 接入 `LAContext`（Touch ID / Apple Watch / 系统密码）鉴权解除幕帘。
/// - 支持一键升级至真实系统锁屏（⌘⌃Q / `SentinelController.shared.start()`）。
@MainActor
final class PrivacyShieldWindowController {
    static let shared = PrivacyShieldWindowController()

    private var windows: [NSWindow] = []
    private weak var boundModel: PrivacyShieldModel?
    private var weatherController: ShieldWeatherController?
    private var savedPresentationOptions: NSApplication.PresentationOptions?
    private var savedActivationPolicy: NSApplication.ActivationPolicy?
    private var screenParametersObserver: NSObjectProtocol?

    private init() {}

    func bind(to model: PrivacyShieldModel) {
        weatherController?.stop()
        boundModel = model
        let controller = ShieldWeatherController(model: model)
        weatherController = controller
        controller.beginIfAlreadyAuthorized()
        model.onEngageChanged = { [weak self] engaged in
            guard let self else { return }
            if engaged {
                if model.environment.scene == .clock || model.environment.scene == .live {
                    self.weatherController?.beginIfAlreadyAuthorized()
                }
                self.presentAllScreens(model: model)
            } else {
                self.dismissAllScreens()
            }
        }
        model.onAuthenticateUnlockOutcome = { [weak self] in
            await self?.authenticateOwnerOutcome() ?? .failed(nil)
        }
        model.onAuthenticateUnlock = { [weak self] in
            await self?.authenticateOwnerOutcome() == .authenticated
        }
        model.onEscalateToSystemLock = { [weak self] in
            if SentryConfigurationManager.shared.hasTriggerEnabled {
                _ = SentinelController.shared.start()
            }
            // 先触发系统锁屏，待 loginwindow 锁屏帷幕真正覆盖后再撤除隐私幕帘，严禁闪现未保护桌面。
            Self.triggerImmediateScreenLock()
            Task { @MainActor [weak self] in
                for _ in 0 ..< 12 {
                    try? await Task.sleep(nanoseconds: 40_000_000)
                    if DeviceCheck.isMacLocked() == true {
                        break
                    }
                }
                self?.boundModel?.disengage()
            }
        }
    }

    private static func triggerImmediateScreenLock() {
        typealias LockFn = @convention(c) () -> Void
        let path = "/System/Library/PrivateFrameworks/login.framework/Versions/A/login"
        guard let handle = dlopen(path, RTLD_LAZY) else { return }
        defer { dlclose(handle) }
        guard let sym = dlsym(handle, "SACLockScreenImmediate") else { return }
        unsafeBitCast(sym, to: LockFn.self)()
    }

    func presentAllScreens(model: PrivacyShieldModel) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        installScreenObserverIfNeeded()

        // 若幕帘窗口已按当前屏幕集合完整展示，直接复用并同步 frame，避免闪烁与卸载系统拦截策略。
        if windows.count == screens.count,
           windows.allSatisfy(\.isVisible),
           zip(windows, screens).allSatisfy({ $0.screen == $1 }) {
            for (window, screen) in zip(windows, screens) {
                window.setFrame(screen.frame, display: true)
                window.orderFrontRegardless()
            }
            applyShieldPresentationLockdown()
            NSApp.activate(ignoringOtherApps: true)
            windows.first?.makeKeyAndOrderFront(nil)
            return
        }

        // 重建窗口时保留屏幕监听与系统级拦截策略，避免外接屏热插拔瞬间闪出 Dock 或允许 Cmd+Tab。
        teardownWindowsOnly()

        for (index, screen) in screens.enumerated() {
            let isPrimary = (index == 0)
            let window = PrivacyShieldOverlayWindow(
                contentRect: screen.frame,
                styleMask: [.borderless, .fullSizeContentView],
                backing: .buffered,
                defer: false,
                screen: screen
            )
            window.isReleasedWhenClosed = false
            window.level = .screenSaver
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.ignoresMouseEvents = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            window.contentViewController = NSHostingController(
                rootView: PrivacyShieldOverlayView(model: model, enablePassiveTouchID: isPrimary)
            )
            window.setFrame(screen.frame, display: true)
            window.orderFrontRegardless()
            windows.append(window)
        }

        applyShieldPresentationLockdown()
        NSApp.activate(ignoringOtherApps: true)
        // 确保挂载 LAAuthenticationView 的主屏窗口成为 key window，实现无需点击直接轻触 Touch ID 解锁。
        windows.first?.makeKeyAndOrderFront(nil)
    }

    func dismissAllScreens() {
        removeScreenObserver()
        teardownWindowsOnly()
        // 必须先恢复 presentationOptions，再还原 activationPolicy（仅 .regular 状态下允许修改 presentationOptions）。
        if let saved = savedPresentationOptions {
            if NSApp.activationPolicy() == .regular {
                NSApp.presentationOptions = saved
            }
            savedPresentationOptions = nil
        }
        if let savedPolicy = savedActivationPolicy {
            NSApp.setActivationPolicy(savedPolicy)
            savedActivationPolicy = nil
        }
    }

    private func teardownWindowsOnly() {
        for window in windows {
            window.orderOut(nil)
            window.contentViewController = nil
            window.close()
        }
        windows.removeAll()
    }

    private func applyShieldPresentationLockdown() {
        // 菜单栏常驻模式默认使用 .accessory；若不临时切为 .regular，AppKit 会忽略 presentationOptions，
        // 导致旁人可通过 Cmd+Tab / Cmd+H / Dock 绕过隐私幕帘。
        if savedActivationPolicy == nil {
            let currentPolicy = NSApp.activationPolicy()
            if currentPolicy != .regular {
                savedActivationPolicy = currentPolicy
                NSApp.setActivationPolicy(.regular)
            }
        }
        if NSApp.activationPolicy() == .regular {
            if savedPresentationOptions == nil {
                savedPresentationOptions = NSApp.presentationOptions
            }
            // AppKit 强制要求 disableHideApplication / disableProcessSwitching 必须同时指定 autoHideDock 或 hideDock，
            // 否则 setPresentationOptions 会抛出 NSInvalidArgumentException 导致进程 SIGABRT 崩溃。
            NSApp.presentationOptions = [
                .autoHideDock,
                .autoHideMenuBar,
                .disableHideApplication,
                .disableProcessSwitching,
            ]
        }
    }

    private func installScreenObserverIfNeeded() {
        guard screenParametersObserver == nil else { return }
        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let model = self.boundModel, model.isEngaged else { return }
                self.presentAllScreens(model: model)
            }
        }
    }

    private func removeScreenObserver() {
        if let observer = screenParametersObserver {
            NotificationCenter.default.removeObserver(observer)
            screenParametersObserver = nil
        }
    }

    private func authenticateOwnerOutcome() async -> PrivacyShieldAuthOutcome {
        let context = LAContext()
        var authError: NSError?
        let policy: LAPolicy = .deviceOwnerAuthentication
        guard context.canEvaluatePolicy(policy, error: &authError) else {
            return .failed("系统身份验证不可用")
        }
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(policy, localizedReason: "验证身份以解除 Cicada 隐私幕帘") { success, error in
                if success {
                    continuation.resume(returning: .authenticated)
                    return
                }
                let code = (error as? LAError)?.code
                switch code {
                case .userCancel, .appCancel, .systemCancel:
                    continuation.resume(returning: .cancelled)
                case .biometryLockout:
                    continuation.resume(returning: .failed("生物识别已锁定，请使用系统密码"))
                default:
                    continuation.resume(returning: .failed(nil))
                }
            }
        }
    }
}

private final class PrivacyShieldOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
