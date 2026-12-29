import AppKit
import Carbon.HIToolbox
import CicadaSystem
import CicadaUI
import Combine
import LocalAuthentication
import SwiftUI

/// 幕帘始终可拨开查看。只有确认本机输入已过滤后，才让远程操作到达工作窗口。
@MainActor
final class PrivacyShieldWindowController: NSObject {
    static let shared = PrivacyShieldWindowController()

    private var windows: [CGDirectDisplayID: PrivacyShieldOverlayWindow] = [:]
    private let inputFilter = PrivacyShieldInputFilter()
    private weak var pointerWindow: PrivacyShieldOverlayWindow?
    private weak var boundModel: PrivacyShieldModel?
    private var weatherController: ShieldWeatherController?
    private var savedPresentationOptions: NSApplication.PresentationOptions?
    private var savedActivationPolicy: NSApplication.ActivationPolicy?
    private var previousApp: NSRunningApplication?
    private weak var previousKeyWindow: NSWindow?
    private var authentication: LAContext?
    private var workspacePaused = false
    private var themeSubscription: AnyCancellable?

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
        workspace.addObserver(self, selector: #selector(displayDidSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(displayDidWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(systemScreenDidLock), name: .init("com.apple.screenIsLocked"), object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(displayDidWake), name: .init("com.apple.screenIsUnlocked"), object: nil
        )
    }

    func bind(to model: PrivacyShieldModel) {
        weatherController?.stop()
        themeSubscription = nil
        boundModel = model
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            MetalPrivacyShieldRenderer.warmUpAsync()
            BiometrySupportCache.warmUpAsync()
        }
        inputFilter.forwardMouseMoved = model.activeTheme == .flutedGlass
        themeSubscription = model.$activeTheme.sink { [weak self] theme in
            guard let self else { return }
            let wantsMouseMoved = theme == .flutedGlass
            self.inputFilter.forwardMouseMoved = wantsMouseMoved
            self.windows.values.forEach { $0.setMouseMovedNeeded(wantsMouseMoved) }
        }
        let controller = ShieldWeatherController(model: model)
        weatherController = controller
        controller.beginIfAlreadyAuthorized()
        model.onEngageChanged = { [weak self, weak model] engaged in
            guard let self, let model else { return }
            if engaged {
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
        model.onEscalateToSystemLock = { [weak model] in
            Task { @MainActor in
                let result = await Task.detached(priority: .userInitiated) {
                    MacOSCommandGateway.lockCurrentSession()
                }.value
                if result.success {
                    SentinelController.shared.systemLockConfirmed()
                } else if model?.isEngaged == true {
                    model?.authErrorMessage = result.message
                } else {
                    AppModel.shared.localInstrument.toastMessage = result.message
                }
            }
        }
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
                window.installContent(for: model, isPrimary: index == 0)
                windows[id] = window
            }
            window.setMouseMovedNeeded(model.activeTheme == .flutedGlass)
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

    @objc private func displayDidSleep() {
        resetLocalPointer()
    }

    @objc private func displayDidWake() {
        BiometrySupportCache.invalidate()
        BiometrySupportCache.warmUpAsync()
        checkSession()
        // 亮屏后恢复原本等待指纹的窗口。远程键鼠已接管时不抢回焦点。
        if let primaryWindow, primaryWindow.acceptsTouchIDFocus, !primaryWindow.isKeyWindow {
            activatePrimaryWindow()
        }
    }

    @objc private func systemScreenDidLock() {
        // 系统已真正锁屏时立即撤帘并交给锁屏守护，避免后续解锁 macOS 后还要再解一次幕帘。
        if DeviceCheck.isMacLocked() == true {
            SentinelController.shared.systemLockConfirmed()
        } else {
            suspendInput()
        }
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
        case .authenticating:
            return
        case .localInteractive:
            if PrivacyShieldInputFilter.isAuthorized { enableRemoteInput() }
        case .remote:
            if !inputFilter.isActive || !PrivacyShieldInputFilter.isAuthorized { fallBackToLocal() }
        case .localOnly where !retry:
            return
        default:
            // 未授予辅助功能时，窗口直接接收本机手势。授予后自动切到事件过滤，不再让用户选模式。
            if PrivacyShieldInputFilter.isAuthorized {
                enableRemoteInput()
            } else {
                takeLocalFocus(.localInteractive)
            }
        }
    }

    private func enableRemoteInput() {
        guard let model = boundModel, model.isEngaged else { return }
        inputFilter.forwardMouseMoved = model.activeTheme == .flutedGlass
        guard inputFilter.start(onLocalPointer: { [weak self] type, location in
            self?.moveLocalPointer(type, location: location)
        }, onInterruption: { [weak self, weak model] reason in
            guard let self, let model, model.inputMode == .remote else { return }
            switch reason {
            case .ownerRequested:
                if model.isThemeHubOpen {
                    model.isThemeHubOpen = false
                } else {
                    Task { await model.requestUnlock() }
                }
            case .lockRequested:
                model.onEscalateToSystemLock?()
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
        // 本机、手机、命令行和唤醒都在窗口就绪后进入这里。切换材质不会重新抢焦点。
        focusForTouchID()
    }

    // 系统仍会移动指针。用同一事件的绝对坐标定位手势，避免累计鼠标位移造成偏移。
    private func moveLocalPointer(_ type: CGEventType, location: CGPoint) {
        guard boundModel?.inputMode == .remote else { return }
        if type == .mouseMoved && boundModel?.activeTheme != .flutedGlass { return }
        guard let window = windows.values.first(where: { NSMouseInRect(location, $0.frame, false) }) else {
            resetLocalPointer()
            return
        }
        let frame = window.frame
        let crossedScreen = pointerWindow != nil && pointerWindow !== window
        if pointerWindow !== window {
            pointerWindow?.pointer.send(.exited)
            pointerWindow = window
        }
        let position = CGPoint(x: location.x - frame.minX, y: frame.maxY - location.y)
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
    }

    private func fallBackToLocal() {
        let reason = PrivacyShieldInputFilter.isAuthorized
            ? "无法拦截本机操作，屏幕仍完全遮挡。请解除后重试。"
            : "屏幕仍完全遮挡，远程操作已暂停。"
        takeLocalFocus(.localOnly(reason))
    }

    // 有输入过滤权限时幕帘仍需穿透远程点击。只让主屏临时成为键盘焦点，
    // 使系统内嵌指纹控件可见，不切走输入过滤器，也不禁止切换应用。
    private func focusForTouchID() {
        guard boundModel?.inputMode == .remote, let primaryWindow else { return }
        if let cached = BiometrySupportCache.cachedValue {
            guard cached else { return }
            activateTouchIDFocus(on: primaryWindow)
            return
        }
        Task { @MainActor [weak self, weak primaryWindow] in
            let supported = await BiometrySupportCache.refreshIfNeeded()
            guard supported, let self, let primaryWindow,
                  self.boundModel?.inputMode == .remote,
                  self.primaryWindow === primaryWindow else { return }
            self.activateTouchIDFocus(on: primaryWindow)
        }
    }

    private func activateTouchIDFocus(on primaryWindow: PrivacyShieldOverlayWindow) {
        primaryWindow.acceptsTouchIDFocus = true
        inputFilter.onFirstRemoteInput = { [weak self] in self?.releaseTouchIDFocus() }
        activatePrimaryWindow()
    }

    private func releaseTouchIDFocus() {
        guard let primaryWindow, primaryWindow.acceptsTouchIDFocus else { return }
        primaryWindow.acceptsTouchIDFocus = false
        inputFilter.onFirstRemoteInput = nil
        restorePresentation()
    }

    private func takeLocalFocus(_ mode: PrivacyShieldInputMode) {
        if mode.allowsLocalControls && !PrivacyShieldInputFilter.isAuthorized {
            boundModel?.onOpenControlSettings = { PrivacyShieldInputFilter.openPermissionSettings() }
        } else {
            boundModel?.onOpenControlSettings = nil
        }
        boundModel?.inputMode = mode
        resetLocalPointer()
        windows.values.forEach { $0.applyInputMode(mode) }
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
        activatePrimaryWindow()
        inputFilter.stop()
    }

    private func activatePrimaryWindow() {
        if !NSApp.isActive {
            previousApp = NSWorkspace.shared.frontmostApplication
        } else if let keyWindow = NSApp.keyWindow, !(keyWindow is PrivacyShieldOverlayWindow) {
            previousKeyWindow = keyWindow
        }
        NSApp.activate(ignoringOtherApps: true)
        primaryWindow?.makeKeyAndOrderFront(nil)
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
        if NSApp.isActive && !workspacePaused && boundModel?.inputMode != .suspended && DeviceCheck.isMacLocked() == false {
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
        rootView.model.prefersLocalInteraction || super.acceptsFirstMouse(for: event)
    }
}

final class PrivacyShieldOverlayWindow: NSPanel {
    private static let backdrop = NSColor(srgbRed: 0.18, green: 0.25, blue: 0.34, alpha: 1)

    private(set) var isPrimary = false
    let pointer = PassthroughSubject<ShieldPointerEvent, Never>()
    var acceptsTouchIDFocus = false
    private var needsMouseMoved = false
    private var currentInputMode: PrivacyShieldInputMode = .inactive
    override var canBecomeKey: Bool { !ignoresMouseEvents || (isPrimary && acceptsTouchIDFocus) }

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

    func installContent(for model: PrivacyShieldModel, isPrimary: Bool) {
        self.isPrimary = isPrimary
        let host = PrivacyShieldHost(
            rootView: PrivacyShieldOverlayView(model: model, enablePassiveTouchID: isPrimary, pointer: pointer)
        )
        // 幕帘尺寸由屏幕决定。避免锁屏切换时 SwiftUI 反复测量内容并更新窗口约束。
        host.sizingOptions = []
        contentView = host
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // 没有输入过滤权限时，幕帘窗口自己接收本机快捷键。
        if !ignoresMouseEvents, event.type == .keyDown, event.keyCode == kVK_ANSI_Q,
           event.modifierFlags.contains([.command, .control]),
           event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) == 0,
           let host = contentView as? PrivacyShieldHost {
            if !event.isARepeat { host.rootView.model.onEscalateToSystemLock?() }
            return true
        }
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

    func setMouseMovedNeeded(_ needed: Bool) {
        needsMouseMoved = needed
        acceptsMouseMovedEvents = currentInputMode == .localInteractive && needed
    }

    func applyInputMode(_ mode: PrivacyShieldInputMode, filterActive: Bool = false) {
        currentInputMode = mode
        let remote = mode == .remote && filterActive
        if !remote { acceptsTouchIDFocus = false }
        let interactive = mode == .localInteractive || remote
        // 本机的透视区域仍保留一层极淡的底色，避免窗口服务器将点击送给桌面。
        backgroundColor = interactive ? Self.backdrop.withAlphaComponent(0.04) : Self.backdrop
        isOpaque = !interactive
        acceptsMouseMovedEvents = mode == .localInteractive && needsMouseMoved
        // .none 的效果取决于系统及远端采集方式，不能作为访问控制。
        sharingType = remote || mode == .inactive ? .none : .readOnly
        ignoresMouseEvents = remote
    }
}
