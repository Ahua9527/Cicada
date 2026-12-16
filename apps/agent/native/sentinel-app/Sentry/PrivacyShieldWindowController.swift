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
                if model.environment.scene == .clock || (model.environment.scene == .live && model.environment.weather == nil) {
                    self.weatherController?.beginIfAlreadyAuthorized()
                }
                self.presentAllScreens(model: model)
            } else {
                self.dismissAllScreens()
            }
        }
        model.onAuthenticateUnlock = { [weak self] in
            await self?.authenticateOwner() ?? false
        }
        model.onEscalateToSystemLock = { [weak self] in
            self?.boundModel?.disengage()
            _ = SentinelController.shared.start()
            Self.triggerImmediateScreenLock()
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
        // 若幕帘窗口已按当前屏幕数完整展示，仅切换主题时复用现有窗口以实现 0 闪烁切换
        if windows.count == screens.count, windows.allSatisfy(\.isVisible) {
            for (window, screen) in zip(windows, screens) {
                window.setFrame(screen.frame, display: true)
                window.orderFrontRegardless()
            }
            return
        }

        dismissAllScreens()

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
        NSApp.activate(ignoringOtherApps: true)
        // 确保挂载 LAAuthenticationView 的主屏窗口成为 key window，实现无需点击直接轻触 Touch ID 解锁。
        windows.first?.makeKeyAndOrderFront(nil)
    }

    func dismissAllScreens() {
        for window in windows {
            window.orderOut(nil)
            window.contentViewController = nil
            window.close()
        }
        windows.removeAll()
        if let saved = savedPresentationOptions {
            if NSApp.activationPolicy() == .regular {
                NSApp.presentationOptions = saved
            }
            savedPresentationOptions = nil
        }
    }

    private func authenticateOwner() async -> Bool {
        let context = LAContext()
        var authError: NSError?
        let policy: LAPolicy = .deviceOwnerAuthentication
        guard context.canEvaluatePolicy(policy, error: &authError) else {
            return false
        }
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(policy, localizedReason: "验证身份以解除 Cicada 隐私幕帘") { success, _ in
                continuation.resume(returning: success)
            }
        }
    }
}

private final class PrivacyShieldOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
