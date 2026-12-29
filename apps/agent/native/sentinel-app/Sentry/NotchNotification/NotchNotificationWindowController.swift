import Cocoa
import Combine
import SwiftUI

private final class NotchNotificationHost: NSHostingView<NotchNotificationWindowView> {
    // 配对时用户常在其他应用里。让非激活面板的首击直接送到按钮。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        rootView.vm.payload?.pairingRequest != nil || super.acceptsFirstMouse(for: event)
    }
}

final class NotchNotificationWindow: NSPanel {
    override init(
        contentRect: NSRect,
        styleMask: NSWindow.StyleMask,
        backing: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: backing,
            defer: flag
        )

        isOpaque = false
        alphaValue = 1
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        backgroundColor = .clear
        isMovable = false
        hasShadow = false
        hidesOnDeactivate = false
        level = .statusBar + 8
        collectionBehavior = [
            .fullScreenAuxiliary,
            .stationary,
            .canJoinAllSpaces,
            .ignoresCycle,
        ]
        ignoresMouseEvents = true
    }

    override var canBecomeKey: Bool {
        false
    }

    override var canBecomeMain: Bool {
        false
    }
}

@MainActor
final class NotchNotificationWindowController: NSWindowController {
    var vm: NotchNotificationViewModel?
    weak var screen: NSScreen?

    private var cancellables: Set<AnyCancellable> = []
    private var shrinkWorkItem: DispatchWorkItem?

    /// Wait for the closing spring animation to finish before shrinking and hiding the panel.
    private static let shrinkDelay: TimeInterval = 0.7

    nonisolated static func compactFrame(screenFrame: CGRect, notchRect: CGRect) -> CGRect {
        let size = notchRect.size
        return CGRect(
            x: screenFrame.midX - size.width / 2,
            y: screenFrame.maxY - size.height,
            width: size.width,
            height: size.height
        )
    }

    nonisolated static func openedFrame(screenFrame: CGRect, openedSize: CGSize) -> CGRect {
        let size = CGSize(width: openedSize.width + 100, height: 200)
        return CGRect(
            x: screenFrame.midX - size.width / 2,
            y: screenFrame.maxY - size.height,
            width: size.width,
            height: size.height
        )
    }

    static func resolveNotchRect(for screen: NSScreen) -> CGRect {
        let measuredNotch = screen.notchSize
        let notchSize = measuredNotch == .zero ? CGSize(width: 150, height: 28) : measuredNotch
        return CGRect(
            x: screen.frame.origin.x + (screen.frame.width - notchSize.width) / 2,
            y: screen.frame.origin.y + screen.frame.height - notchSize.height,
            width: notchSize.width,
            height: notchSize.height
        )
    }

    init(window: NSWindow, screen: NSScreen) {
        self.screen = screen
        super.init(window: window)

        let vm = NotchNotificationViewModel()
        self.vm = vm

        let host = NotchNotificationHost(rootView: NotchNotificationWindowView(vm: vm))
        host.sizingOptions = []
        window.contentView = host

        vm.deviceNotchRect = Self.resolveNotchRect(for: screen)
        vm.screenRect = screen.frame

        let compact = Self.compactFrame(screenFrame: screen.frame, notchRect: vm.deviceNotchRect)
        if window.frame != compact {
            window.setFrame(compact, display: false)
        }
        window.ignoresMouseEvents = true
        window.orderOut(nil)

        vm.$status
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak vm] status in
                guard let self, let vm, let window = self.window else { return }
                let resolvedScreen = self.screen ?? window.screen ?? NSScreen.main
                self.shrinkWorkItem?.cancel()
                self.shrinkWorkItem = nil

                switch status {
                case .opened:
                    guard let screen = resolvedScreen else { return }
                    self.screen = screen
                    let frame = Self.openedFrame(screenFrame: screen.frame, openedSize: vm.openedSize)
                    if window.frame != frame {
                        window.setFrame(frame, display: false)
                    }
                    window.ignoresMouseEvents = false
                    window.orderFrontRegardless()
                case .closed:
                    // 关闭瞬间立即透传鼠标事件，避免 0.7s 收起动画期间在屏幕顶部中央拦截菜单栏或浏览器标签点击。
                    window.ignoresMouseEvents = true
                    let item = DispatchWorkItem { [weak self, weak vm] in
                        guard let self,
                              let vm,
                              vm.status == .closed,
                              let window = self.window,
                              let screen = self.screen ?? window.screen ?? NSScreen.main
                        else {
                            return
                        }
                        self.shrinkWorkItem = nil
                        let frame = Self.compactFrame(screenFrame: screen.frame, notchRect: vm.deviceNotchRect)
                        if window.frame != frame {
                            window.setFrame(frame, display: false)
                        }
                        window.ignoresMouseEvents = true
                        window.orderOut(nil)
                    }
                    self.shrinkWorkItem = item
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.shrinkDelay, execute: item)
                }
            }
            .store(in: &cancellables)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    convenience init(screen: NSScreen) {
        let notchRect = Self.resolveNotchRect(for: screen)
        let compact = Self.compactFrame(screenFrame: screen.frame, notchRect: notchRect)
        let window = NotchNotificationWindow(
            contentRect: compact,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false,
            screen: screen
        )
        self.init(window: window, screen: screen)
    }

    func destroy() {
        shrinkWorkItem?.cancel()
        shrinkWorkItem = nil
        cancellables.removeAll()
        vm?.onDismiss = nil
        vm?.onPairingDecision = nil
        vm = nil
        window?.orderOut(nil)
        window?.contentView = nil
        window?.close()
        window = nil
    }
}
