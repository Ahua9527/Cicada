//
//  ViewModel.swift
//  Sentry
//
//  P4.2：原 ContentView.swift 精简为 ViewModel.swift。
//  事件驱动状态机：空闲态 0 Hz（监听系统锁屏/解锁/会话通知），
//  仅在守护激活（非 `.welcome`）或隐私幕帘开启时启用带 `tolerance` 的 1s 兜底定时器。
//

import AppKit
import Foundation

/// 事件驱动状态机：驱动 welcome → running → activityDetected → completed。
///
/// `SentinelController.shared` 通过 `setTimerCallback` 注册 `handleTimerTick`；
/// 该接线在 `AppDelegate.applicationDidFinishLaunching` 完成。
final class ViewModel: NSObject, ObservableObject {
    static let shared = ViewModel()

    enum PanelStatus {
        case welcome
        case running
        case activityDetected
        case completed
    }

    @Published var status: PanelStatus = .welcome {
        didSet {
            if oldValue != status {
                updateActiveTimerOnMain()
            }
        }
    }

    private var callback = {}
    private var hasCallback = false
    private var activeTimer: Timer?
    private var externalActivityActive = false

    var isActiveTimerRunning: Bool {
        activeTimer != nil
    }

    override init() {
        super.init()
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(
            self,
            selector: #selector(handleSystemLockEvent),
            name: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        distributed.addObserver(
            self,
            selector: #selector(handleSystemLockEvent),
            name: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.sessionDidResignActiveNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
            NSWorkspace.didWakeNotification,
        ] {
            workspace.addObserver(self, selector: #selector(handleSystemLockEvent), name: name, object: nil)
        }
    }

    deinit {
        activeTimer?.invalidate()
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func setTimerCallback(_ cb: @escaping () -> Void) {
        callback = cb
        hasCallback = true
        updateActiveTimerOnMain()
    }

    /// 供隐私幕帘等外部活跃态通知：空闲时保持 0 Hz，仅在活跃期间启用带 tolerance 的 1s 兜底检查。
    func setExternalActivityActive(_ active: Bool) {
        guard externalActivityActive != active else { return }
        externalActivityActive = active
        updateActiveTimerOnMain()
    }

    @objc private func handleSystemLockEvent(_: Notification) {
        let invoke = { [weak self] in
            guard let self, self.hasCallback else { return }
            self.callback()
        }
        if Thread.isMainThread {
            invoke()
        } else {
            DispatchQueue.main.async(execute: invoke)
        }
    }

    private func updateActiveTimerOnMain() {
        let update = { [weak self] in
            guard let self else { return }
            let needsTimer = self.hasCallback && (self.status != .welcome || self.externalActivityActive)
            if needsTimer {
                self.startActiveTimerIfNeeded()
            } else {
                self.stopActiveTimer()
            }
        }
        if Thread.isMainThread {
            update()
        } else {
            DispatchQueue.main.async(execute: update)
        }
    }

    private func startActiveTimerIfNeeded() {
        guard activeTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.callback()
        }
        timer.tolerance = 0.25
        RunLoop.main.add(timer, forMode: .common)
        activeTimer = timer
    }

    private func stopActiveTimer() {
        activeTimer?.invalidate()
        activeTimer = nil
    }
}