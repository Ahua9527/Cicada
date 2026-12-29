//
//  main.swift
//  Sentry
//
//  Created by 秋星桥 on 5/24/25.
//

import AppKit
import Darwin
import Foundation

// 防止任一 UDS/本地连接对端提前断开时触发默认 SIGPIPE 直接杀掉 GUI 进程。
signal(SIGPIPE, SIG_IGN)

let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
let isManagedLaunch = StartupRegistrationPolicy.isManagedLaunch(
    environment: ProcessInfo.processInfo.environment
)

if !isRunningTests, !SingleInstanceLaunchCoordinator.shouldLaunch(isManagedLaunch: isManagedLaunch) {
    exit(EXIT_SUCCESS)
}

#if DEBUG
    let isDebugBuild = true
#else
    let isDebugBuild = false
#endif

#if !DEBUG && !CICADA_DISABLE_SIGNATURE_VALIDATION
    fclose(stdout)
    fclose(stderr)

    Security.removeDebugger()
    guard Security.validateAppSignature() else {
        Security.crashOut()
    }
#endif

#if CICADA_DISABLE_SIGNATURE_VALIDATION
    let allowsLocalUnsignedLaunch = true
#else
    let allowsLocalUnsignedLaunch = false
#endif

// Cicada.app 以 Hardened Runtime 非沙箱方式分发，以便通过 SMAppService 注册非沙箱
// cicada-agent / cicada-sleephold 守护进程（macOS BTM 禁止沙箱 App 注册非沙箱 SMAppService 目标）。
// `isSandboxEnabled` 为 `@autoclosure`，当 `requiresSandbox == false` 时不会触发 `/tmp/sandbox.test.*` 磁盘探测。
let startupLaunchDecision = StartupLaunchPolicy.evaluate(
    isRunningTests: isRunningTests,
    isDebugBuild: isDebugBuild,
    isSandboxEnabled: SandboxEnvironmentProbe().isSandboxEnabled(),
    allowsLocalUnsignedLaunch: allowsLocalUnsignedLaunch,
    requiresSandbox: false
)

switch startupLaunchDecision {
case .allow:
    break
case let .allowWithDiagnostics(diagnostics):
    PendingStartupDiagnostics.publish(diagnostics)
case let .block(message):
    fatalError(message)
}

let documentDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
let videoClipDir = documentDir.appendingPathComponent("VideoClip")

// 禁用 AppKit 崩溃后“是否重新打开窗口”模态恢复弹窗，避免后台自启时阻塞 applicationDidFinishLaunching 与 SentinelIPCServer。
UserDefaults.standard.set(true, forKey: "ApplePersistenceIgnoreState")
UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")

CicadaApp.main()
