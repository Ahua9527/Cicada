import AppKit
import Foundation

@MainActor
final class NotchNotificationCoordinator: ObservableObject, SentinelNotificationRendering {
    static let shared = NotchNotificationCoordinator()

    private let presenter: any NotchNotificationPresenting
    private let defaultPresenter: NotchNotificationWindowPresenter?
    private var screenObserver: NSObjectProtocol?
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

    func start() {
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
        guard !isNotificationInFlight, !pendingNotifications.isEmpty else { return }
        let next = pendingNotifications.removeFirst()
        present(next)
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

        let workItem = DispatchWorkItem {
            finish(true)
        }
        timeoutItem = workItem
        activeTimeoutWorkItem = workItem

        vm.showNotification(payload)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(payload.durationMs), execute: workItem)
    }
}
