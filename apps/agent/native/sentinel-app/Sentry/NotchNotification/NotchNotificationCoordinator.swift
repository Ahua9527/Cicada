import AppKit
import CicadaCore
import CicadaUI
import Combine
import Foundation

@MainActor
final class NotchNotificationCoordinator: ObservableObject, SentinelNotificationRendering {
    static let shared = NotchNotificationCoordinator()

    private let presenter: any NotchNotificationPresenting
    private let defaultPresenter: NotchNotificationWindowPresenter?
    private var screenObserver: NSObjectProtocol?
    private var pairingObserver: AnyCancellable?
    private var notifiedPairings: [PendingPairingRequest] = []
    private var isNotificationInFlight = false
    private var needsWindowRebuild = false
    private var pendingNotifications: [NotchNotificationPayload] = []
    private let maxPendingNotifications = 100
    private var presentationGeneration: UInt64 = 0

    fileprivate var windowController: NotchNotificationWindowController?

    init(presenter: (any NotchNotificationPresenting)? = nil) {
        if let presenter {
            self.presenter = presenter
            self.defaultPresenter = nil
        } else {
            let windowPresenter = NotchNotificationWindowPresenter()
            self.presenter = windowPresenter
            self.defaultPresenter = windowPresenter
            windowPresenter.coordinator = self
        }
    }

    var pendingNotificationCount: Int {
        pendingNotifications.count
    }

    var hasWindowController: Bool {
        windowController != nil
    }

    func start() {
        if pairingObserver == nil {
            let app = AppModel.shared
            pairingObserver = app.localInstrument.$pendingPairingRequests
                .combineLatest(app.privacyShield.$isEngaged)
                .sink { [weak self] requests, shielded in
                    let visible = !requests.isEmpty && !shielded && DeviceCheck.isMacLocked() == false
                    self?.syncPairings(visible ? requests : [])
                }
        }
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.handleScreenParametersChanged()
                }
            }
        }
    }

    func stop() {
        presentationGeneration &+= 1
        pairingObserver = nil
        notifiedPairings.removeAll()
        defaultPresenter?.cancelActivePresentation()
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        windowController?.destroy()
        windowController = nil
        isNotificationInFlight = false
        needsWindowRebuild = false
        pendingNotifications.removeAll()
    }

    private func syncPairings(_ requests: [PendingPairingRequest]) {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let pending = requests.filter { $0.expiresAtMs > now }
        guard pending != notifiedPairings else { return }
        let previous = notifiedPairings
        notifiedPairings = pending
        pendingNotifications.removeAll { payload in
            guard let request = payload.pairingRequest else { return false }
            return !pending.contains(request)
        }
        if let vm = windowController?.vm, let active = vm.payload?.pairingRequest, !pending.contains(active) {
            vm.dismissNotification()
        }
        for request in pending.reversed() where !previous.contains(request) {
            render(NotchNotificationPayload(
                level: .warning,
                title: "“\(request.clientName)”请求配对",
                message: "允许后，这台设备可以控制这台 Mac",
                durationMs: 20_000,
                pairingRequest: request
            ))
        }
    }

    private var canDecidePairing: Bool {
        !AppModel.shared.privacyShield.isEngaged && DeviceCheck.isMacLocked() == false
    }

    fileprivate func decidePairing(_ request: PendingPairingRequest, allow: Bool) {
        guard let vm = windowController?.vm, vm.payload?.pairingRequest == request else { return }
        let model = AppModel.shared.localInstrument
        guard canDecidePairing, model.pendingPairingRequests.contains(request) else {
            vm.dismissNotification()
            return
        }
        // 当场撤下按钮，避免连点把下一部手机也授权。后台确认前不显示成功。
        let generation = presentationGeneration
        defaultPresenter?.cancelActivePresentation()
        vm.showNotification(.init(level: .info, title: "正在处理配对请求…", message: nil, durationMs: 3000))
        Task {
            let ok = await model.resolvePendingPairing(
                requestId: request.requestId, allow: allow
            )
            guard presentationGeneration == generation, vm.status == .opened else { return }
            defer { vm.dismissNotification() }
            guard canDecidePairing else { return }
            pendingNotifications.insert(.init(
                level: ok ? .success : .error,
                title: ok ? (allow ? "已允许配对" : "已拒绝配对") : "未能处理配对请求",
                message: ok ? request.clientName : "请确认请求仍有效，且后台服务已开启",
                durationMs: ok ? 1800 : 3500
            ), at: 0)
        }
    }

    func render(_ payload: NotchNotificationPayload) {
        if isNotificationInFlight {
            enqueue(payload)
            return
        }
        present(payload)
    }

    fileprivate func ensureWindowController() -> NotchNotificationWindowController? {
        if let windowController {
            return windowController
        }
        guard let screen = findScreen() else { return nil }
        let controller = NotchNotificationWindowController(screen: screen)
        windowController = controller
        return controller
    }

    private func handleScreenParametersChanged() {
        guard windowController != nil else { return }
        if isNotificationInFlight {
            needsWindowRebuild = true
        } else {
            rebuildWindow()
        }
    }

    private func enqueue(_ payload: NotchNotificationPayload) {
        pendingNotifications.append(payload)
        if pendingNotifications.count > maxPendingNotifications {
            pendingNotifications.removeFirst(pendingNotifications.count - maxPendingNotifications)
            fputs("cicada sentinel notification queue overflow, dropped oldest notifications\n", stderr)
        }
    }

    private func present(_ payload: NotchNotificationPayload) {
        presentationGeneration &+= 1
        let generation = presentationGeneration
        isNotificationInFlight = true
        presenter.presentNotification(payload) { [weak self] in
            guard let self, self.presentationGeneration == generation else { return }
            self.isNotificationInFlight = false
            if self.needsWindowRebuild {
                self.needsWindowRebuild = false
                self.rebuildWindow()
            }
            self.playNextIfPossible()
        }
    }

    private func playNextIfPossible() {
        guard !isNotificationInFlight else { return }
        while !pendingNotifications.isEmpty {
            let next = pendingNotifications.removeFirst()
            if let request = next.pairingRequest,
               request.expiresAtMs <= Int64(Date().timeIntervalSince1970 * 1000) || !canDecidePairing
            {
                continue
            }
            present(next)
            break
        }
    }

    private func rebuildWindow() {
        windowController?.destroy()
        windowController = nil
        guard let screen = findScreen() else { return }
        windowController = NotchNotificationWindowController(screen: screen)
    }

    private func findScreen() -> NSScreen? {
        if let screen = NSScreen.builtIn, screen.notchSize != .zero {
            return screen
        }
        return .main
    }
}

@MainActor
private final class NotchNotificationWindowPresenter: NotchNotificationPresenting {
    weak var coordinator: NotchNotificationCoordinator?
    private var activeTimeoutWorkItem: DispatchWorkItem?

    func cancelActivePresentation() {
        activeTimeoutWorkItem?.cancel()
        activeTimeoutWorkItem = nil
    }

    func presentNotification(_ payload: NotchNotificationPayload, completion: @escaping () -> Void) {
        cancelActivePresentation()

        guard let controller = coordinator?.ensureWindowController(),
              let vm = controller.vm
        else {
            completion()
            return
        }

        var hasCompleted = false
        var timeoutItem: DispatchWorkItem?

        let finish: (Bool) -> Void = { [weak self, weak vm] clearViewModel in
            guard !hasCompleted else { return }
            hasCompleted = true
            timeoutItem?.cancel()
            timeoutItem = nil
            self?.activeTimeoutWorkItem = nil
            vm?.onDismiss = nil
            if clearViewModel {
                vm?.clearNotificationIfNeeded()
            }
            completion()
        }

        vm.onDismiss = {
            finish(false)
        }
        vm.onPairingDecision = { [weak coordinator] request, allow in
            coordinator?.decidePairing(request, allow: allow)
        }

        let workItem = DispatchWorkItem {
            finish(true)
        }
        timeoutItem = workItem
        activeTimeoutWorkItem = workItem

        vm.showNotification(payload)
        var durationMs = payload.durationMs
        if let request = payload.pairingRequest {
            let remaining = request.expiresAtMs - Int64(Date().timeIntervalSince1970 * 1000)
            durationMs = min(durationMs, max(0, Int(remaining)))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(durationMs), execute: workItem)
    }
}
