import AppKit
import CicadaUI
import LocalAuthentication
import SwiftUI
import SystemSettingsKit

/// 物理屏保持遮挡。只有确认本机输入已过滤后，才让远程操作到达原来的工作窗口。
@MainActor
final class PrivacyShieldWindowController: NSObject {
    static let shared = PrivacyShieldWindowController()

    private var windows: [CGDirectDisplayID: PrivacyShieldOverlayWindow] = [:]
    private let inputFilter = PrivacyShieldInputFilter()
    private weak var boundModel: PrivacyShieldModel?
    private var weatherController: ShieldWeatherController?
    private var savedPresentationOptions: NSApplication.PresentationOptions?
    private var previousApp: NSRunningApplication?
    private weak var previousKeyWindow: NSWindow?
    private var authentication: LAContext?
    private var workspacePaused = false

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(self, selector: #selector(pauseWorkspace), name: name, object: nil)
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(self, selector: #selector(resumeWorkspace), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(suspendInput), name: .init("com.apple.screenIsLocked"), object: nil
        )
    }

    func bind(to model: PrivacyShieldModel) {
        weatherController?.stop()
        boundModel = model
        let controller = ShieldWeatherController(model: model)
        weatherController = controller
        controller.beginIfAlreadyAuthorized()
        model.onPrepareLocalEngagement = Self.prepareLocalEngagement
        model.onEngageChanged = { [weak self, weak model] engaged in
            guard let self, let model else { return }
            if engaged {
                if model.environment.scene == .clock || (model.environment.scene == .live && model.environment.weather == nil) {
                    self.weatherController?.beginIfAlreadyAuthorized()
                }
                self.screensChanged()
                self.checkSession(retry: true)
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

    private static var permissionName: String {
        if #available(macOS 27, *) { return "设备控制和数据访问" }
        return "辅助功能"
    }

    private static func prepareLocalEngagement() -> Bool {
        guard !AXIsProcessTrusted() else { return true }
        let alert = NSAlert()
        alert.messageText = "允许 Cicada 在幕帘期间暂停本机键鼠"
        alert.informativeText = "要继续用远程桌面操作，请在「\(permissionName)」中允许 Cicada，再开启幕帘。也可以只遮挡屏幕，此时远端会看到幕帘。"
        alert.addButton(withTitle: "前往系统设置")
        alert.addButton(withTitle: "只开启本机幕帘")
        alert.addButton(withTitle: "取消")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            SystemSettings.open(.privacy(anchor: .privacyAccessibility))
            return false
        case .alertSecondButtonReturn:
            return true
        default:
            return false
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

    // 新屏先补帘，待系统给出稳定的屏幕列表后再移除断开屏的窗口。
    @objc private func screensChanged() {
        guard let model = boundModel, model.isEngaged else { return }
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            suspendInput()
            return
        }
        var current = Set<CGDirectDisplayID>()
        for (index, screen) in screens.enumerated() {
            guard let id = screen.displayID else { continue }
            current.insert(id)
            let window = windows[id] ?? PrivacyShieldOverlayWindow()
            window.setFrame(screen.frame, display: false)
            if windows[id] == nil || window.isPrimary != (index == 0) {
                window.isPrimary = index == 0
                window.contentView = NSHostingView(
                    rootView: PrivacyShieldOverlayView(model: model, enablePassiveTouchID: window.isPrimary)
                )
                windows[id] = window
            }
            if model.inputMode == .inactive {
                window.sharingType = .none
            } else {
                window.setRemote(model.inputMode == .remote && inputFilter.isActive)
            }
            window.orderFrontRegardless()
        }
        for id in Set(windows.keys).subtracting(current) {
            windows.removeValue(forKey: id)?.close()
        }
        if model.inputMode.allowsLocalControls {
            primaryWindow?.makeKeyAndOrderFront(nil)
        }
    }

    private var primaryWindow: PrivacyShieldOverlayWindow? {
        windows.values.first(where: \.isPrimary)
    }

    @objc private func pauseWorkspace() {
        workspacePaused = true
        suspendInput()
    }

    @objc private func resumeWorkspace() {
        workspacePaused = false
        checkSession()
    }

    @objc private func suspendInput() {
        guard let model = boundModel, model.isEngaged, model.inputMode != .suspended else { return }
        model.cancelUnlock()
        authentication?.invalidate()
        authentication = nil
        model.inputMode = .suspended
        windows.values.forEach { $0.setRemote(false) }
        inputFilter.stop()
        restorePresentation()
    }

    /// 同步检查系统锁屏、权限撤销和 macOS 静默停用过滤器的情况。
    func checkSession(retry: Bool = false) {
        guard let model = boundModel, model.isEngaged else { return }
        let screens = NSScreen.screens
        guard !workspacePaused, DeviceCheck.isMacLocked() == false, !screens.isEmpty else {
            suspendInput()
            return
        }
        if windows.count != screens.count || screens.contains(where: { screen in
            guard let id = screen.displayID, let window = windows[id] else { return true }
            return !window.isVisible || window.frame != screen.frame
        }) {
            screensChanged()
        }
        guard windows.count == screens.count, windows.values.allSatisfy(\.isVisible) else {
            suspendInput()
            return
        }
        switch model.inputMode {
        case .authenticating:
            return
        case .remote:
            if !inputFilter.isActive || !AXIsProcessTrusted() { fallBackToLocal() }
        case .localOnly where !retry:
            return
        default:
            enableRemoteInput()
        }
    }

    private func enableRemoteInput() {
        guard let model = boundModel, model.isEngaged else { return }
        guard inputFilter.start(onInterruption: { [weak self, weak model] reason in
            guard let self, let model, model.inputMode == .remote else { return }
            switch reason {
            case .ownerRequested:
                Task { await model.requestUnlock() }
            case .lockRequested:
                // 保留系统锁屏快捷键。登录界面接管前不能先撤帘。
                Self.triggerImmediateScreenLock()
            case .disabled:
                self.fallBackToLocal()
            }
        }) else {
            fallBackToLocal()
            return
        }
        model.isThemeHubOpen = false
        model.inputMode = .remote
        windows.values.forEach { $0.setRemote(true) }
        restorePresentation()
    }

    private func fallBackToLocal() {
        let reason = AXIsProcessTrusted()
            ? "本机键鼠过滤不可用，已切换为本机幕帘。请解除后重试。"
            : "仅本机遮挡，远程操作已暂停。请在「系统设置 → 隐私与安全性 → \(Self.permissionName)」中允许 Cicada 后重试。"
        takeLocalFocus(.localOnly(reason))
    }

    private func takeLocalFocus(_ mode: PrivacyShieldInputMode) {
        boundModel?.inputMode = mode
        windows.values.forEach { $0.setRemote(false) }
        if !NSApp.isActive {
            previousApp = NSWorkspace.shared.frontmostApplication
        } else if let keyWindow = NSApp.keyWindow, !(keyWindow is PrivacyShieldOverlayWindow) {
            previousKeyWindow = keyWindow
        }
        if NSApp.activationPolicy() == .regular && savedPresentationOptions == nil {
            savedPresentationOptions = NSApp.presentationOptions
            NSApp.presentationOptions = [.autoHideDock, .autoHideMenuBar, .disableHideApplication, .disableProcessSwitching]
        }
        NSApp.activate(ignoringOtherApps: true)
        primaryWindow?.makeKeyAndOrderFront(nil)
        inputFilter.stop()
    }

    private func restorePresentation() {
        if let saved = savedPresentationOptions {
            if NSApp.activationPolicy() == .regular {
                NSApp.presentationOptions = saved
            }
            savedPresentationOptions = nil
        }
        if NSApp.isActive && !workspacePaused && boundModel?.inputMode != .suspended {
            if let previousApp {
                previousApp.activate(options: [])
            } else if previousKeyWindow?.isVisible == true {
                previousKeyWindow?.makeKey()
            }
        }
        previousApp = nil
        previousKeyWindow = nil
    }

    func dismissAllScreens() {
        authentication?.invalidate()
        authentication = nil
        inputFilter.stop()
        for window in windows.values {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        windows.removeAll()
        restorePresentation()
    }

    private func authenticateOwner() async -> Bool {
        guard let model = boundModel, model.isEngaged, model.inputMode != .suspended else { return false }
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
            takeLocalFocus(.localOnly("暂时无法验证机主身份，请使用右下角的系统锁屏。"))
            return false
        }
        authentication = context
        takeLocalFocus(.authenticating)
        do {
            let success = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "验证身份以解除 Cicada 隐私幕帘")
            guard authentication === context else { return false }
            authentication = nil
            if success { return true }
        } catch {
            guard authentication === context else { return false }
            authentication = nil
            if let code = (error as? LAError)?.code, [.appCancel, .userCancel, .systemCancel].contains(code) {
                model.cancelUnlock()
            }
        }
        model.inputMode = .inactive
        checkSession(retry: true)
        return false
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

private final class PrivacyShieldOverlayWindow: NSPanel {
    var isPrimary = false
    override var canBecomeKey: Bool { !ignoresMouseEvents }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        level = .screenSaver
        isOpaque = true
        backgroundColor = NSColor(srgbRed: 0.18, green: 0.25, blue: 0.34, alpha: 1)
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    func setRemote(_ enabled: Bool) {
        // .none 的效果取决于系统及远端采集方式，不能作为访问控制。
        sharingType = enabled ? .none : .readOnly
        ignoresMouseEvents = enabled
    }
}
