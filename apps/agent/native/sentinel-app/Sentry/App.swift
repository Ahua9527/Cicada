//
//  App.swift
//  Sentry
//
//  Created by 秋星桥 on 5/24/25.
//

import AppKit
import CicadaUI
import SwiftUI

struct CicadaApp: SwiftUI.App {
    @NSApplicationDelegateAdaptor var appDelegate: AppDelegate
    @ObservedObject private var updateController = AppUpdateController.shared
    // 只在启动时决定首屏。授权状态在引导中变化时，仍由用户决定何时进入主界面。
    @State private var showInitialSetup = !isRunningTests && OnboardingCompletionPolicy.shouldAutoPresent()

    var body: some Scene {
        WindowGroup(id: "main") {
            Group {
                if showInitialSetup {
                    OnboardingPermissionsSheet(appModel: .shared) {
                        showInitialSetup = false
                    }
                } else {
                    ControlCenterRoot()
                }
            }
            .environmentObject(appDelegate)
            .environmentObject(AppModel.shared)
            .environmentObject(ControlCenterRouter.shared)
            .hostMaintenanceInjections(appDelegate: appDelegate)
            .background(MainWindowOpenBridge().frame(width: 0, height: 0))
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button(String(localized: "Check for Updates…")) {
                    updateController.checkForUpdates()
                }
                .disabled(!updateController.canCheckForUpdates)
            }
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .appSettings) {
                Button(String(localized: "Settings")) {
                    _ = ControlCenterRouter.shared.open(.settings)
                }
                .keyboardShortcut(",", modifiers: [.command])
            }
            CommandMenu(String(localized: "Cicada")) {
                Button(String(localized: "Main Window")) {
                    _ = ControlCenterRouter.shared.open(.overview)
                }

                Divider()

                Button(String(localized: "This Mac")) {
                    _ = ControlCenterRouter.shared.open(.overview)
                }

                Button(String(localized: "Pairing")) {
                    _ = ControlCenterRouter.shared.open(.maintenance)
                }

                Button(String(localized: "Settings")) {
                    _ = ControlCenterRouter.shared.open(.settings)
                }
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 920, height: 600)
        .windowResizability(.contentMinSize)
    }
}

/// 原生 AppKit 菜单栏眼睛图标控制器（替代 `MenuBarExtra(isInserted:)`，避免 SwiftUI 场景图在 macOS 27 下重建主菜单崩溃，并支持彻底隐藏/恢复顶部图标）。
@MainActor
final class MenuBarStatusItemController: NSObject, NSPopoverDelegate {
    static let shared = MenuBarStatusItemController()

    private var statusItem: NSStatusItem?
    private let popover: NSPopover = {
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        return pop
    }()

    private override init() {
        super.init()
        popover.delegate = self
    }

    func popoverDidClose(_ notification: Notification) {
        // 释放关闭后的 SwiftUI hosting 树，避免弹窗隐藏期间仍订阅 5 个模型每 3s 轮询重算。
        popover.contentViewController = nil
    }

    func setVisible(_ visible: Bool) {
        if visible {
            installIfNeeded()
        } else {
            remove()
        }
    }

    private func installIfNeeded() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "eye", accessibilityDescription: "Cicada")
            button.image?.isTemplate = true
            button.target = self
            button.action = #selector(togglePopover(_:))
        }
        statusItem = item
    }

    private func remove() {
        popover.performClose(nil)
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(sender)
            return
        }
        let dropdown = MenuBarDropdown(
            onDismissPopover: { [weak self] in
                self?.popover.performClose(nil)
            },
            onQuit: { NSApp.terminate(nil) }
        )
            .environmentObject(AppModel.shared)
            .environmentObject(ControlCenterRouter.shared)
            .environment(\.openControlCenter) { [weak self] section in
                Task { @MainActor in
                    self?.popover.performClose(nil)
                    _ = ControlCenterRouter.shared.open(section)
                }
            }
        let hosting = NSHostingController(rootView: dropdown)
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }
}

private struct MainWindowOpenBridge: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                let openWindow = openWindow
                SentinelController.shared.registerMainWindowOpener {
                    openWindow(id: "main")
                }
            }
    }
}
