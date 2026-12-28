import AppKit
import CicadaUI
import Combine
import LocalAuthentication
import SwiftUI
import SystemSettingsKit

/// 两种幕帘都可拨开查看。只有确认本机输入已过滤后，才让远程操作到达工作窗口。
@MainActor
final class PrivacyShieldWindowController: NSObject {
    static let shared = PrivacyShieldWindowController()

    private var windows: [CGDirectDisplayID: PrivacyShieldOverlayWindow] = [:]
    private let inputFilter = PrivacyShieldInputFilter()
    private var localPointer: CGPoint?
    private weak var pointerWindow: PrivacyShieldOverlayWindow?
    private weak var boundModel: PrivacyShieldModel?
    private var weatherController: ShieldWeatherController?
    private var savedPresentationOptions: NSApplication.PresentationOptions?
    private var savedActivationPolicy: NSApplication.ActivationPolicy?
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
                // IPC 可直接接管正在交互的本机幕帘。先收起所有屏幕的透视，再尝试启用过滤器。
                if !model.prefersLocalInteraction, model.inputMode == .localInteractive {
                    model.inputMode = .inactive
                    self.windows.values.forEach { $0.applyInputMode(.inactive) }
                }
                if model.environment.scene == .clock || model.environment.scene == .live {
                    self.weatherController?.beginIfAlreadyAuthorized()
                }
                self.screensChanged()
                self.checkSession(retry: true)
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

    private static var permissionName: String {
        if #available(macOS 27, *) { return "设备控制和数据访问" }
        return "辅助功能"
    }

    private static func prepareLocalEngagement() -> Bool {
        guard !AXIsProcessTrusted() else { return true }
        let alert = NSAlert()
        alert.messageText = "允许远程幕帘拦截本机桌面操作"
        alert.informativeText = "要继续使用远程桌面，请在「\(permissionName)」中允许 Cicada，再开启远程幕帘。选择只遮挡屏幕时，远端也会看到幕帘。"
        alert.addButton(withTitle: "前往系统设置")
        alert.addButton(withTitle: "只遮挡屏幕")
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
        resetLocalPointer()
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
                window.contentView = PrivacyShieldHost(
                    rootView: PrivacyShieldOverlayView(
                        model: model, enablePassiveTouchID: window.isPrimary, pointer: window.pointer
                    )
                )
                windows[id] = window
            }
            window.applyInputMode(model.inputMode, filterActive: inputFilter.isActive)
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
        resetLocalPointer()
        windows.values.forEach { $0.applyInputMode(.suspended) }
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
        case .authenticating, .localInteractive:
            return
        case .remote:
            if !inputFilter.isActive || !AXIsProcessTrusted() { fallBackToLocal() }
        case .localOnly where !retry:
            return
        default:
            if model.prefersLocalInteraction {
                takeLocalFocus(.localInteractive)
            } else {
                enableRemoteInput()
            }
        }
    }

    private func enableRemoteInput() {
        guard let model = boundModel, model.isEngaged else { return }
        guard inputFilter.start(onLocalPointer: { [weak self] type, location, delta in
            self?.moveLocalPointer(type, location: location, delta: delta)
        }, onInterruption: { [weak self, weak model] reason in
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
        windows.values.forEach { $0.applyInputMode(.remote, filterActive: true) }
        restorePresentation()
    }

    // 被拦截的鼠标不能移动远端的系统指针。单独累计物理位移，按屏幕路由到对应幕帘。
    private func moveLocalPointer(_ type: CGEventType, location: CGPoint, delta: CGVector) {
        guard boundModel?.inputMode == .remote, boundModel?.allowsDesktopReveal == true else { return }
        var point = localPointer ?? location
        if localPointer != nil && (type == .mouseMoved || type == .leftMouseDragged) {
            point.x += delta.dx
            point.y += delta.dy
        }
        guard let window = windows.values.first(where: { $0.frame.contains(point) }) ?? pointerWindow ?? primaryWindow else { return }
        let frame = window.frame
        let clamped = CGPoint(x: min(frame.maxX - 1, max(frame.minX, point.x)),
                              y: min(frame.maxY - 1, max(frame.minY, point.y)))
        let crossedScreen = pointerWindow != nil && pointerWindow !== window
        if pointerWindow !== window {
            pointerWindow?.pointer.send(.exited)
            pointerWindow = window
        }
        localPointer = clamped
        let position = CGPoint(x: clamped.x - frame.minX, y: frame.maxY - clamped.y)
        switch type {
        case .mouseMoved: window.pointer.send(.moved(position))
        case .leftMouseDown: window.pointer.send(.pressed(position))
        case .leftMouseDragged:
            // 换屏后从新屏边缘重新起笔，不连接两块屏幕上的擦痕。
            window.pointer.send(crossedScreen ? .pressed(position) : .dragged(position))
        case .leftMouseUp: window.pointer.send(.released)
        default: break
        }
    }

    private func resetLocalPointer() {
        pointerWindow?.pointer.send(.exited)
        pointerWindow = nil
        localPointer = nil
    }

    private func fallBackToLocal() {
        let reason = AXIsProcessTrusted()
            ? "无法拦截本机操作，屏幕仍完全遮挡。请解除后重试。"
            : "屏幕仍完全遮挡，远程操作已暂停。请在「系统设置 → 隐私与安全性 → \(Self.permissionName)」中允许 Cicada 后重试。"
        takeLocalFocus(.localOnly(reason))
    }

    private func takeLocalFocus(_ mode: PrivacyShieldInputMode) {
        boundModel?.inputMode = mode
        resetLocalPointer()
        windows.values.forEach { $0.applyInputMode(mode) }
        if !NSApp.isActive {
            previousApp = NSWorkspace.shared.frontmostApplication
        } else if let keyWindow = NSApp.keyWindow, !(keyWindow is PrivacyShieldOverlayWindow) {
            previousKeyWindow = keyWindow
        }
        // 菜单栏常驻模式默认使用 .accessory；临时切为 .regular 才能让 presentationOptions 生效并拦截 Cmd+Tab/Dock。
        if savedActivationPolicy == nil {
            let currentPolicy = NSApp.activationPolicy()
            if currentPolicy != .regular {
                savedActivationPolicy = currentPolicy
                NSApp.setActivationPolicy(.regular)
            }
        }
        if NSApp.activationPolicy() == .regular && savedPresentationOptions == nil {
            savedPresentationOptions = NSApp.presentationOptions
            NSApp.presentationOptions = [.hideDock, .hideMenuBar, .disableHideApplication, .disableProcessSwitching]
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
        if let savedPolicy = savedActivationPolicy {
            NSApp.setActivationPolicy(savedPolicy)
            savedActivationPolicy = nil
        }
        if NSApp.isActive && !workspacePaused && boundModel?.inputMode != .suspended {
            if let previousApp, !previousApp.isTerminated {
                previousApp.activate(options: [])
            } else if previousKeyWindow?.isVisible == true {
                previousKeyWindow?.makeKey()
            } else if boundModel?.inputMode == .remote, NSApp.keyWindow is PrivacyShieldOverlayWindow {
                // 从菜单栏开启时可能没有可恢复的主窗口。不能让旧幕帘继续接收远端键盘。
                NSApp.deactivate()
            }
        }
        previousApp = nil
        previousKeyWindow = nil
    }

    func dismissAllScreens() {
        resetLocalPointer()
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

    private func authenticateOwnerOutcome() async -> PrivacyShieldAuthOutcome {
        guard let model = boundModel, model.isEngaged, model.inputMode != .suspended else {
            return .cancelled
        }
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
            takeLocalFocus(.localOnly("暂时无法验证机主身份，请使用右下角的系统锁屏。"))
            return .failed("系统身份验证不可用")
        }
        authentication = context
        takeLocalFocus(.authenticating)
        do {
            let success = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "验证身份以解除 Cicada 隐私幕帘"
            )
            guard authentication === context else { return .cancelled }
            authentication = nil
            if success { return .authenticated }
            model.inputMode = .inactive
            checkSession(retry: true)
            return .failed(nil)
        } catch {
            guard authentication === context else { return .cancelled }
            authentication = nil
            let code = (error as? LAError)?.code
            if let code, [.appCancel, .userCancel, .systemCancel].contains(code) {
                model.cancelUnlock()
                model.inputMode = .inactive
                checkSession(retry: true)
                return .cancelled
            }
            model.inputMode = .inactive
            checkSession(retry: true)
            if code == .biometryLockout {
                return .failed("生物识别已锁定，请使用系统密码")
            }
            return .failed(nil)
        }
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

private final class PrivacyShieldHost: NSHostingView<PrivacyShieldOverlayView> {
    // 副屏和验证返回后的窗口可能尚未获得焦点。让起笔也交给幕帘手势。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        rootView.model.inputMode == .localInteractive || super.acceptsFirstMouse(for: event)
    }
}

private final class PrivacyShieldOverlayWindow: NSPanel {
    private static let backdrop = NSColor(srgbRed: 0.18, green: 0.25, blue: 0.34, alpha: 1)

    var isPrimary = false
    let pointer = PassthroughSubject<ShieldPointerEvent, Never>()
    override var canBecomeKey: Bool { !ignoresMouseEvents }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        isMovable = false
        level = .screenSaver
        isOpaque = true
        backgroundColor = Self.backdrop
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // 本机只操作幕帘，不能用 ⌘Q、⌘W 或 ⌘, 触发后台菜单。保留系统锁屏快捷键。
        if !ignoresMouseEvents, event.modifierFlags.contains(.command), !event.modifierFlags.contains(.control) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .mouseMoved, acceptsMouseMovedEvents, !ignoresMouseEvents {
            let point = event.locationInWindow
            pointer.send(.moved(CGPoint(x: point.x, y: frame.height - point.y)))
        }
        super.sendEvent(event)
    }

    func applyInputMode(_ mode: PrivacyShieldInputMode, filterActive: Bool = false) {
        let remote = mode == .remote && filterActive
        let interactive = mode == .localInteractive || remote
        // 本机的透视区域仍保留一层极淡的底色，避免窗口服务器将点击送给桌面。
        backgroundColor = interactive ? Self.backdrop.withAlphaComponent(0.04) : Self.backdrop
        isOpaque = !interactive
        acceptsMouseMovedEvents = mode == .localInteractive
        // .none 的效果取决于系统及远端采集方式，不能作为访问控制。
        sharingType = remote || mode == .inactive ? .none : .readOnly
        ignoresMouseEvents = remote
    }
}
