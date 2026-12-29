import AppKit
import Carbon.HIToolbox
import PermissionFlow

/// 只在幕帘期间过滤当前会话。实测 UU 的鼠标也使用 HID 状态，不能按状态值过滤。
@MainActor
final class PrivacyShieldInputFilter {
    static var permissionName: String {
        if #available(macOS 27, *) { return "设备控制和数据访问" }
        return "辅助功能"
    }

    static var isAuthorized: Bool { AXIsProcessTrusted() }

    static func openPermissionSettings() {
        // 直接打开对应的隐私页。首次使用时可从引导面板把 Cicada 拖入列表。
        PermissionFlowController().authorize(pane: .accessibility)
    }

    enum Interruption {
        case ownerRequested
        case lockRequested
        case disabled
    }

    private static let eventMask: CGEventMask = [
        CGEventType.keyDown, .keyUp, .flagsChanged, .mouseMoved, .scrollWheel,
        .leftMouseDown, .leftMouseUp, .leftMouseDragged,
        .rightMouseDown, .rightMouseUp, .rightMouseDragged,
        .otherMouseDown, .otherMouseUp, .otherMouseDragged,
    ].reduce(0) { $0 | (1 << $1.rawValue) }

    private var tap: CFMachPort?
    private var interruption: ((Interruption) -> Void)?
    private var localPointer: ((CGEventType, CGPoint) -> Void)?
    var onFirstRemoteInput: (() -> Void)?
    /// 仅在长虹玻璃材质下转发 125-1000Hz `mouseMoved` 事件，避免白纱/雨窗无谓的跨线程和 Combine 派发。
    var forwardMouseMoved: Bool = false

    deinit {
        if let tap { CFMachPortInvalidate(tap) }
    }

    var isActive: Bool {
        guard let tap else { return false }
        return CFMachPortIsValid(tap) && CGEvent.tapIsEnabled(tap: tap)
    }

    func start(
        onLocalPointer: @escaping (CGEventType, CGPoint) -> Void,
        onInterruption: @escaping (Interruption) -> Void
    ) -> Bool {
        stop()
        guard Self.isAuthorized,
              let port = CGEvent.tapCreate(
                  tap: .cgSessionEventTap,
                  place: .headInsertEventTap,
                  options: .defaultTap,
                  eventsOfInterest: Self.eventMask,
                  callback: { _, type, event, pointer in
                      guard let pointer else { return Unmanaged.passUnretained(event) }
                      let filter = Unmanaged<PrivacyShieldInputFilter>.fromOpaque(pointer).takeUnretainedValue()
                      return MainActor.assumeIsolated { filter.handle(type, event) }
                  },
                  userInfo: Unmanaged.passUnretained(self).toOpaque()
              ) else { return false }

        tap = port
        guard let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            stop()
            return false
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        guard isActive, hasCompleteMask() else {
            stop()
            return false
        }
        interruption = onInterruption
        localPointer = onLocalPointer
        return true
    }

    func stop() {
        interruption = nil
        localPointer = nil
        onFirstRemoteInput = nil
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            self.tap = nil
        }
    }

    // macOS 可在创建成功时移除无权过滤的键盘事件，须核对实际注册的事件集合。
    private func hasCompleteMask() -> Bool {
        var count: UInt32 = 0
        guard CGGetEventTapList(0, nil, &count) == .success, count > 0 else { return false }
        var taps = [CGEventTapInformation](repeating: .init(), count: Int(count))
        guard CGGetEventTapList(count, &taps, &count) == .success else { return false }
        return taps.contains {
            $0.tappingProcess == getpid() && $0.tapPoint == .cgSessionEventTap &&
                $0.options == .defaultTap && $0.enabled &&
                $0.eventsOfInterest & Self.eventMask == Self.eventMask
        }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            notify(.disabled)
            return nil
        }
        // 放行进程合成的事件（远程控制和 GUI 自动化）。来源 PID 不能用于鉴别授权身份。
        let sourcePID = event.getIntegerValueField(.eventSourceUnixProcessID)
        if sourcePID > 0 {
            if let releaseFocus = onFirstRemoteInput, sourcePID != getpid() {
                onFirstRemoteInput = nil
                releaseFocus()
            }
            return Unmanaged.passUnretained(event)
        }
        // 只把本机事件发生时的屏幕坐标交给幕帘，点击不再投递给桌面。
        if let tap, type == .mouseMoved || type == .leftMouseDown || type == .leftMouseDragged || type == .leftMouseUp {
            if type == .mouseMoved && !forwardMouseMoved {
                return nil
            }
            let location = event.unflippedLocation
            DispatchQueue.main.async { [weak self] in
                guard let self, self.tap === tap else { return }
                self.localPointer?(type, location)
            }
            return nil
        }
        if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
            switch Int(event.getIntegerValueField(.keyboardEventKeycode)) {
            case kVK_Escape:
                notify(.ownerRequested)
            case kVK_ANSI_Q where event.flags.contains([.maskControl, .maskCommand]):
                notify(.lockRequested)
            default:
                break
            }
        }
        return nil
    }

    private func notify(_ reason: Interruption) {
        guard let tap else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.tap === tap else { return }
            self.interruption?(reason)
        }
    }
}
