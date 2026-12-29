//
//  AppDelegate.swift
//  Sentry
//
//  Created by 秋星桥 on 5/24/25.
//

import Cocoa
import CicadaUI
import Combine
import CoreAudio
import Foundation
import IOKit
import IOKit.pwr_mgt
import LaunchAtLogin
import PermissionFlowCameraStatus
import SwiftUI

@MainActor
final class AppDelegate: NSObject, ObservableObject, NSApplicationDelegate {
    private var sleepAssertionID: IOPMAssertionID = 0
    private var displayAssertionID: IOPMAssertionID = 0
    private let startupCheckProvider: StartupCheckProviding
    private let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    private var windowCloseObserver: NSObjectProtocol?
    private var privacyShieldActivityCancellable: AnyCancellable?
    private var startupCheckTask: Task<Void, Never>?

    @Published private(set) var startupDiagnostics: [StartupDiagnostic] = []
    private var launchDiagnostics: [StartupDiagnostic] = []

    override init() {
        startupCheckProvider = DeviceStartupCheckProvider()
        super.init()
        print("[*] AppDelegate initialized")
    }

    init(startupCheckProvider: StartupCheckProviding) {
        self.startupCheckProvider = startupCheckProvider
        super.init()
        print("[*] AppDelegate initialized")
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            _ = SentinelController.shared.openMainWindow()
        }
        return true
    }

    func applicationDidFinishLaunching(_: Notification) {
        let showMenuBarIcon = UserDefaults.standard.object(forKey: "cicada.ui.showMenuBarIcon") as? Bool ?? true
        // 启动时若会打开主窗口或引导页，保持 .regular 策略，确保跳转系统设置授权后仍可通过 Dock / ⌘Tab 切回引导页；
        // 当所有控制中心窗口关闭后自动恢复 .accessory 菜单栏常驻模式。
        if isRunningTests {
            NSApp.setActivationPolicy(showMenuBarIcon ? .accessory : .regular)
        } else {
            NSApp.setActivationPolicy(.regular)
            windowCloseObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                guard let closingWindow = note.object as? NSWindow,
                      SentinelController.isControlCenterWindow(closingWindow)
                else { return }
                Task { @MainActor [weak self] in
                    guard self != nil else { return }
                    let menuBarMode = UserDefaults.standard.object(forKey: "cicada.ui.showMenuBarIcon") as? Bool ?? true
                    guard menuBarMode, !AppModel.shared.privacyShield.isEngaged else { return }
                    let hasOtherControlWindow = NSApp.windows.contains {
                        $0 !== closingWindow && $0.isVisible && SentinelController.isControlCenterWindow($0)
                    }
                    if !hasOtherControlWindow {
                        NSApp.setActivationPolicy(.accessory)
                    }
                }
            }
        }
        let registrationAction = StartupRegistrationPolicy.action(
            isRunningTests: isRunningTests,
            environment: ProcessInfo.processInfo.environment,
            isLoginItemEnabled: { LaunchAtLogin.isEnabled }
        )
        if registrationAction == .disableLoginItem {
            LaunchAtLogin.isEnabled = false
        }
        launchDiagnostics = PendingStartupDiagnostics.consume()
        startupDiagnostics = launchDiagnostics
        syncStartupDiagnosticsToAppModel()
        PermissionFlowCameraStatus.register()
        PrivacyShieldWindowController.shared.bind(to: AppModel.shared.privacyShield)
        // 事件驱动状态机接线：空闲态 0 Hz（监听锁屏/解锁通知），仅在守护运行或幕帘开启时启用带 tolerance 的 1s 兜底定时器。
        ViewModel.shared.setTimerCallback {
            PrivacyShieldWindowController.shared.checkSession()
            SentinelController.shared.handleTimerTick()
        }
        privacyShieldActivityCancellable = AppModel.shared.privacyShield.$isEngaged
            .removeDuplicates()
            .sink { isEngaged in
                ViewModel.shared.setExternalActivityActive(isEngaged)
            }
        if !isRunningTests {
            MenuBarStatusItemController.shared.setVisible(showMenuBarIcon)
            // 先拉起本机 IPC 服务，再启动进程内控制服务，确保远程指令能立即访问 Sentinel/通知通道。
            NotchNotificationCoordinator.shared.start()
            SentinelIPCServer.shared.start()
            SentinelNotifierServer.shared.start()
            CameraDiscoveryCache.shared.warmUp()
            Task.detached(priority: .userInitiated) {
                _ = EmbeddedDaemonHost.shared.ensureRunning()
                await MainActor.run {
                    let deviceId = AppModel.shared.config.draft.deviceId
                    Task {
                        await AppModel.shared.localInstrument.refreshFromHostAsync(deviceId: deviceId)
                    }
                }
            }
            scheduleStartupChecks()
        }
        // ⭐ P4 新增：启动 AppModel 3s 轮询（sentinels / sleepHold / localInstrument）
        AppModel.shared.startPolling()
    }

    func applicationWillTerminate(_: Notification) {
        // ⭐ P4 新增：退出前同步刷盘未落盘的 Sentry 配置（防抖窗口内退出不丢失改动）。
        AppModel.shared.config.flushPendingSentrySave()
        // ⭐ P4 新增：停止 AppModel 轮询
        AppModel.shared.stopPolling()
        startupCheckTask?.cancel()
        startupCheckTask = nil
        privacyShieldActivityCancellable?.cancel()
        privacyShieldActivityCancellable = nil
        ViewModel.shared.setExternalActivityActive(false)
        if let observer = windowCloseObserver {
            NotificationCenter.default.removeObserver(observer)
            windowCloseObserver = nil
        }
        PrivacyShieldWindowController.shared.dismissAllScreens()
        if !isRunningTests {
            EmbeddedDaemonHost.shared.stop()
        }
        SentinelNotifierServer.shared.stop()
        SentinelIPCServer.shared.stop()
        NotchNotificationCoordinator.shared.stop()
        SentryConfigurationManager.shared.disconnectFromSleepHold()
    }

    private func preventSleep() {
        createAssertion(
            type: kIOPMAssertionTypeNoIdleSleep,
            name: "Cicada app is monitoring system",
            storedIn: &sleepAssertionID,
            logPrefix: "failed to create sleep assertion",
            diagnosticID: "sleep-assertion"
        )
    }

    private func allowSleep() {
        releaseAssertion(&sleepAssertionID)
    }

    private func preventDisplaySleep() {
        createAssertion(
            type: kIOPMAssertionTypeNoDisplaySleep,
            name: "Cicada app is monitoring display",
            storedIn: &displayAssertionID,
            logPrefix: "failed to create display assertion",
            diagnosticID: "display-assertion"
        )
    }

    private func allowDisplaySleep() {
        releaseAssertion(&displayAssertionID)
    }

    func runStartupChecks() {
        applyStartupSnapshot(startupCheckProvider.snapshot())
    }

    func scheduleStartupChecks() {
        startupCheckTask?.cancel()
        let provider = startupCheckProvider
        startupCheckTask = Task { @MainActor [weak self] in
            let snapshot = await Task.detached(priority: .utility) {
                provider.snapshot()
            }.value
            guard !Task.isCancelled else { return }
            self?.applyStartupSnapshot(snapshot)
        }
    }

    func runStartupChecksAsync() async {
        startupCheckTask?.cancel()
        let provider = startupCheckProvider
        let snapshot = await Task.detached(priority: .utility) {
            provider.snapshot()
        }.value
        guard !Task.isCancelled else { return }
        applyStartupSnapshot(snapshot)
    }

    private func applyStartupSnapshot(_ snapshot: StartupCheckSnapshot) {
        logStartupSnapshot(snapshot)
        // 用最新检查结果替换上次检查项（同时保留启动期持久告警），确保修复问题后点击「立即检查」可清除已解决的告警。
        let freshCheckDiagnostics = StartupDiagnosticsEvaluator.evaluate(snapshot)
        var merged = launchDiagnostics
        for diag in freshCheckDiagnostics where !merged.contains(where: { $0.id == diag.id }) {
            merged.append(diag)
        }
        startupDiagnostics = merged
        syncStartupDiagnosticsToAppModel()
    }

    private func syncStartupDiagnosticsToAppModel() {
        let messages = startupDiagnostics.map(\.message).joined(separator: "\n")
        AppModel.shared.setStartupDiagnostic(message: messages.isEmpty ? nil : messages)
    }

    private func recordStartupDiagnostic(_ diagnostic: StartupDiagnostic) {
        if !launchDiagnostics.contains(where: { $0.id == diagnostic.id }) {
            launchDiagnostics.append(diagnostic)
        }
        if !startupDiagnostics.contains(where: { $0.id == diagnostic.id }) {
            startupDiagnostics.append(diagnostic)
            syncStartupDiagnosticsToAppModel()
        }
    }

    private func recordAssertionFailure(
        _ result: IOReturn,
        logPrefix: String,
        diagnosticID: String
    ) {
        guard result != kIOReturnSuccess else { return }
        print("[*] \(logPrefix): \(result)")
        recordStartupDiagnostic(.startupFailure(id: diagnosticID))
    }

    private func createAssertion(
        type: String,
        name: String,
        storedIn assertionID: inout IOPMAssertionID,
        logPrefix: String,
        diagnosticID: String
    ) {
        let result = IOPMAssertionCreateWithName(
            type as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            name as CFString,
            &assertionID
        )
        recordAssertionFailure(
            result,
            logPrefix: logPrefix,
            diagnosticID: diagnosticID
        )
    }

    private func releaseAssertion(_ assertionID: inout IOPMAssertionID) {
        guard assertionID != 0 else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
    }

    private func logStartupSnapshot(_ snapshot: StartupCheckSnapshot) {
        logOptionalStartupValue(snapshot.clamshellClosed, success: "device check reporting clamshell closed", failure: "failed to get clamshell state")
        logOptionalStartupValue(snapshot.screenLocked, success: "device check reporting screen locked", failure: "failed to get screen lock state")
        logStartupValue(snapshot.wifiConnected, prefix: "device check reporting wifi connected")
        logStartupValue(snapshot.powerConnected, prefix: "device check reporting power connected")
        logOptionalStartupValue(snapshot.batteryLevel, success: "device check reporting battery level", failure: "failed to get battery level")
        if !snapshot.hasDefaultSpeaker {
            print("[*] no default speaker device found")
        }
        logStartupValue(snapshot.systemVolume?.description ?? "???", prefix: "current system volume")
    }

    private func logStartupValue<T>(_ value: T, prefix: String) {
        print("[*] \(prefix): \(value)")
    }

    private func logOptionalStartupValue<T>(
        _ value: T?,
        success: String,
        failure: String
    ) {
        guard let value else {
            print("[*] \(failure)")
            return
        }
        logStartupValue(value, prefix: success)
    }
}
