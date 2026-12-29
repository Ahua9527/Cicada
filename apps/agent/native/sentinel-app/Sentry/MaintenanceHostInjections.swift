//
//  MaintenanceHostInjections.swift
//  Sentry
//
//  P4.2 宿主接入：为 CicadaUI 维护页注入真实宿主行为。
//
//  - `folderActions`：FolderGrid 4 个按钮的真实 NSWorkspace / SentinelController 行为。
//  - `launchAtLoginToggle`：真实 `LaunchAtLogin.Toggle`（写 SMLoginItemSetEnabled）。
//  - `runStartupChecks`：`AppDelegate.runStartupChecks()` 走启动诊断链路。
//  - `setSleepGuard`：控制中心与首次引导共用的防合盖、常亮开关。
//
//  通过 ViewModifier `hostMaintenanceInjections(appDelegate:)` 一次性注入，
//  在 App.swift 的 WindowGroup 上应用。CicadaUI 库默认占位保持库独立可预览/单测。
//

import AppKit
import AVFoundation
import CicadaCore
import CicadaUI
import CoreLocation
import Darwin
import LaunchAtLogin
import ServiceManagement
import SwiftUI

/// 首启引导自动弹出与持久化策略（可单测纯逻辑）：
/// - 用户完成引导或所有核心授权均已就绪后持久化标记，后续开机/重启永不再自动弹出；
/// - 仍可通过「设置 → 系统 → 权限与初始引导」手动重新打开。
enum OnboardingCompletionPolicy {
    static let completedDefaultsKey = "cicada.onboarding.completed.v1"

    static func isCompleted(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: completedDefaultsKey)
    }

    static func markCompleted(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: completedDefaultsKey)
    }

    static func hasAllRequiredAuthorizations(
        isDaemonReady: Bool,
        isDesktop: Bool,
        isSleepHoldReady: Bool,
        isLocationAuthorized: Bool,
        isCameraAuthorized: Bool
    ) -> Bool {
        guard isDaemonReady else { return false }
        let sleepReady = isDesktop || isSleepHoldReady
        return sleepReady && isLocationAuthorized && isCameraAuthorized
    }

    static func shouldAutoPresent(
        hasCompletedOnboarding: Bool,
        isDaemonReady: Bool,
        isDesktop: Bool,
        isSleepHoldReady: Bool,
        isLocationAuthorized: Bool,
        isCameraAuthorized: Bool
    ) -> Bool {
        if hasCompletedOnboarding {
            return false
        }
        if hasAllRequiredAuthorizations(
            isDaemonReady: isDaemonReady,
            isDesktop: isDesktop,
            isSleepHoldReady: isSleepHoldReady,
            isLocationAuthorized: isLocationAuthorized,
            isCameraAuthorized: isCameraAuthorized
        ) {
            return false
        }
        return !isDaemonReady
    }
}

enum MaintenanceHostInjections {
    /// 构建维护页 FolderGrid 的 4 个按钮行为：
    /// - 打开录像文件夹 → `SentinelController.shared.openSavedClips()`
    /// - 打开 ~/.cicada → NSWorkspace 打开 cicada 主目录
    /// - 打开配置 → NSWorkspace 在 Finder 中显示 config.json
    /// - 打开数据目录 → NSWorkspace 打开应用数据目录
    ///
    /// 「运行启动检查」不在 FolderGrid，在诊断 Card（见 `runStartupChecks` 注入）。
    ///
    /// 注：`SentinelController` 是 `@MainActor` 类，其 `openSavedClips` 为 main-actor 隔离。
    /// `FolderAction.action: () -> Void` 闭包是 nonisolated，故用 `Task { @MainActor in ... }`
    /// 异步派发到主线程执行（fire-and-forget）。另 3 个直接调 `NSWorkspace` 的闭包无需此处理。
    static func makeFolderActions() -> [FolderAction] {
        [
            FolderAction(systemImage: "film", label: String(localized: "Open Recording Folder"), isDanger: false) {
                Task { @MainActor in
                    SentinelController.shared.openSavedClips()
                }
            },
            FolderAction(systemImage: "folder", label: String(localized: "Open ~/.cicada"), isDanger: false) {
                openDirectory(cicadaHomeURL())
            },
            FolderAction(systemImage: "gearshape", label: String(localized: "Open Config"), isDanger: false) {
                revealInFinder(URL(fileURLWithPath: CicadaSentinelPaths.configPath()))
            },
            FolderAction(systemImage: "externaldrive", label: String(localized: "Open Data Directory"), isDanger: false) {
                openDirectory(appDataDirectoryURL())
            },
        ]
    }

    /// 真实 LaunchAtLogin.Toggle，写 SMLoginItemSetEnabled。
    static func makeLaunchAtLoginToggle() -> LaunchAtLoginToggleProvider {
        LaunchAtLoginToggleProvider {
            AnyView(
                LaunchAtLogin.Toggle {
                    Text(String(localized: "Start Cicada at Login"))
                }
                .labelsHidden()
            )
        }
    }

    /// 当前相机授权状态（AVFoundation → CicadaUI 包内镜像枚举）。
    static func cameraAuthorizationStatus() -> CameraAuthorizationStatus {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .authorized: return .authorized
        @unknown default: return .denied
        }
    }

    /// 等待系统相机授权弹窗结束并返回最终权限状态。
    static func requestCameraPermission() async -> CameraAuthorizationStatus {
        _ = await AVCaptureDevice.requestAccess(for: .video)
        return cameraAuthorizationStatus()
    }

    /// 可用相机列表（映射 AVCaptureDevice.DiscoverySession → 包内 CameraOption）。
    /// 与 `CameraManager.discoverCameras` 同源，供 RecordingCard 设备选择器。
    static func availableCameraOptions() -> [CameraOption] {
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .externalUnknown],
            mediaType: .video,
            position: .unspecified
        )
        return session.devices.map { CameraOption(id: $0.uniqueID, name: $0.localizedName) }
    }

    /// 维护页 SleepHold 手动安装命令（沙箱下 App 无法自动注册 root LaunchDaemon，
    /// 退化为可复制的终端命令，见 issue #9）。路径取当前运行包内的 CLI helper，
    /// 无论 App 装在哪都正确。不加 sudo 前缀：install 内部按需 sudo 并提示密码。
    static var sleepHoldInstallCommand: String {
        "\"\(Bundle.main.bundlePath)/Contents/Helpers/cicada\" advanced sleep install"
    }

    /// 首次启动本机后台控制服务（cicada-agent）的终端安装/启动命令。
    static var daemonInstallCommand: String {
        "\"\(Bundle.main.bundlePath)/Contents/Helpers/cicada\" advanced daemon install"
    }

    /// 优先通过 macOS 13+ 原生 `SMAppService.agent` 注册并拉起包内 `Contents/Helpers/cicada-agent`；
    /// 注册前先卸载清理可能残留的旧版用户级 LaunchAgent plist，避免双 com.cicada.agent 抢锁死循环。
    /// 若因旧版沙箱 App 在 macOS BTM 中残留 `[ sandboxed ]` 缓存或签名上下文导致 `SMAppService` 失败，
    /// 自动回退为直接调用包内 `Contents/Helpers/cicada advanced daemon install` 安装并拉起用户级 LaunchAgent。
    static func launchDaemonInstaller() -> DaemonServiceInstallOutcome {
        requestApprovalIfNeeded(registerAgent(repair: true))
    }

    private static func registerAgent(repair: Bool) -> DaemonServiceInstallOutcome {
        let service = SMAppService.agent(plistName: "com.cicada.agent.plist")
        if repair || service.status == .notRegistered {
            unloadLegacyDaemonLaunchAgentIfPresent()
        }
        let smOutcome = registerSMService(service, repair: repair)
        switch smOutcome {
        case .enabled, .requiresApproval:
            return smOutcome
        case let .failed(smReason):
            return installDaemonViaBundledCLI(smReason: smReason)
        }
    }

    private static func unloadLegacyDaemonLaunchAgentIfPresent() {
        let plistPath = RuntimePaths.daemonPlistPath
        guard FileManager.default.fileExists(atPath: plistPath) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["unload", plistPath]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try? process.run()
        process.waitUntilExit()
        try? FileManager.default.removeItem(atPath: plistPath)
    }

    private static func installDaemonViaBundledCLI(smReason: String) -> DaemonServiceInstallOutcome {
        let cliPath = "\(Bundle.main.bundlePath)/Contents/Helpers/cicada"
        guard FileManager.default.isExecutableFile(atPath: cliPath) else {
            return .failed(smReason)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cliPath)
        process.arguments = ["advanced", "daemon", "install"]
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        do {
            try process.run()
            var outData = Data()
            var errData = Data()
            let group = DispatchGroup()
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
            process.waitUntilExit()
            group.wait()
            if process.terminationStatus == 0 {
                return .enabled
            }
            let errText = String(data: errData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let outText = String(data: outData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let detail = errText.isEmpty ? outText : errText
            if detail.isEmpty {
                return .failed("\(smReason)（备用安装器退出码 \(process.terminationStatus)）")
            }
            return .failed(detail)
        } catch {
            return .failed("\(smReason)（\(error.localizedDescription)）")
        }
    }

    /// 覆盖安装新版 Cicada.app 后，若后台仍在运行旧版 cicada-agent（早于当前包内 helper 或路径不匹配），
    /// 自动平滑终止旧进程并重新拉起包内最新版，避免旧进程持续发出过期通知或连接不到新版 sleephold socket。
    static func refreshStaleDaemonIfNeeded() {
        let bundledAgentPath = "\(Bundle.main.bundlePath)/Contents/Helpers/cicada-agent"
        guard FileManager.default.isExecutableFile(atPath: bundledAgentPath),
              let bundledAttrs = try? FileManager.default.attributesOfItem(atPath: bundledAgentPath),
              let bundledModDate = bundledAttrs[.modificationDate] as? Date
        else { return }

        let lockPath = RuntimePaths.daemonSocketPath + ".lock"
        guard let pidText = try? String(contentsOfFile: lockPath, encoding: .utf8),
              let pid = pid_t(pidText.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 1,
              kill(pid, 0) == 0
        else { return }

        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let pathLen = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        let runningPath = pathLen > 0 ? String(cString: pathBuffer) : ""
        guard runningPath.hasSuffix("/cicada-agent") || runningPath.contains("cicada-agent") else { return }

        var bsdInfo = proc_bsdinfo()
        let infoSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let readBytes = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, infoSize)
        var isStale = runningPath != bundledAgentPath
        if readBytes == infoSize {
            let procStart = Date(timeIntervalSince1970: Double(bsdInfo.pbi_start_tvsec))
            if procStart.addingTimeInterval(2) < bundledModDate {
                isStale = true
            }
        }
        guard isStale else { return }

        _ = kill(pid, SIGTERM)
        for _ in 0 ..< 10 {
            if kill(pid, 0) != 0 { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        _ = launchDaemonInstaller()
    }

    /// 通过 macOS 13+ 原生 `SMAppService.daemon` 注册包内 `Contents/Helpers/cicada-sleephold`，
    /// 实现免终端命令安装合盖防休眠特权守护。
    static func launchSleepHoldInstaller() -> DaemonServiceInstallOutcome {
        let service = SMAppService.daemon(plistName: "com.cicada.sleephold.plist")
        return requestApprovalIfNeeded(registerSMService(service, repair: true))
    }

    private static func requestApprovalIfNeeded(_ outcome: DaemonServiceInstallOutcome) -> DaemonServiceInstallOutcome {
        if outcome == .requiresApproval {
            Task { @MainActor in SMAppService.openSystemSettingsLoginItems() }
        }
        return outcome
    }

    private static func registerSMService(_ service: SMAppService, repair: Bool) -> DaemonServiceInstallOutcome {
        // 仅在更新旧版本或用户主动修复时重装，正常开启保护复用已有授权。
        do {
            switch service.status {
            case .enabled:
                guard repair else { return .enabled }
                try service.unregister()
            case .requiresApproval:
                return .requiresApproval
            default:
                break
            }
            try service.register()
        } catch {
            if service.status == .requiresApproval { return .requiresApproval }
            return .failed(error.localizedDescription)
        }
        switch service.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        default: return .failed("服务状态为 \(service.status.rawValue)")
        }
    }

    /// 控制中心和首次引导共用该开关。关闭保护时不安装服务，也不请求授权。
    @MainActor
    static func setSleepGuard(_ appModel: AppModel, _ enabled: Bool) async {
        let requireSleepHold = !MacHardwareProfile.current.isDesktop
        if enabled {
            guard await prepareSleepServices(appModel, requireSleepHold: requireSleepHold) else { return }
        }
        guard !Task.isCancelled else { return }

        let instrument = appModel.localInstrument
        let outcome = await instrument.toggleLidSleepPreventionAsync(enabled: enabled, requireSleepHold: requireSleepHold)
        await appModel.refreshSleepHold()
        if requireSleepHold && outcome == .activated && !appModel.isSleepHoldActive {
            instrument.toastMessage = "暂未确认防合盖已生效，请检查后台服务"
        }
    }

    @MainActor
    private static func prepareSleepServices(_ appModel: AppModel, requireSleepHold: Bool) async -> Bool {
        let instrument = appModel.localInstrument
        if !instrument.isLocalDaemonReady {
            await instrument.refreshFromHostAsync(deviceId: appModel.config.draft.deviceId)
        }
        if requireSleepHold { await appModel.refreshSleepHold() }
        let needsAgent = !instrument.isLocalDaemonReady
        let needsSleepHold = requireSleepHold && !appModel.isSleepHoldReady
        guard needsAgent || needsSleepHold else { return true }
        guard !Task.isCancelled else { return false }

        // 两个服务都缺失时先一起注册，只打开一次系统设置。
        let outcome = await Task.detached(priority: .userInitiated) {
            let agent = needsAgent ? registerAgent(repair: false) : .enabled
            if case .failed = agent { return agent }
            guard needsSleepHold else { return agent }
            let service = SMAppService.daemon(plistName: "com.cicada.sleephold.plist")
            let sleep = registerSMService(service, repair: false)
            return sleep == .enabled ? agent : sleep
        }.value
        guard !Task.isCancelled else { return false }
        switch outcome {
        case .failed(let reason):
            instrument.toastMessage = "后台服务启动失败：\(reason)"
            return false
        case .requiresApproval:
            instrument.toastMessage = "请允许 Cicada 在后台运行，授权后将自动开启保护"
            let services = [
                needsAgent ? SMAppService.agent(plistName: "com.cicada.agent.plist") : nil,
                needsSleepHold ? SMAppService.daemon(plistName: "com.cicada.sleephold.plist") : nil,
            ].compactMap { $0 }
            SMAppService.openSystemSettingsLoginItems()
            // 只在当前页面等待本次授权。未批准就切回 Cicada 时结束，不留待以后自动开启。
            let deadline = ContinuousClock.now + .seconds(90)
            var leftApp = false
            while services.contains(where: { $0.status == .requiresApproval }) {
                guard !Task.isCancelled else { return false }
                if !NSApp.isActive { leftApp = true }
                if (leftApp && NSApp.isActive) || ContinuousClock.now >= deadline {
                    instrument.toastMessage = "未允许后台运行，保护未开启"
                    return false
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
        case .enabled:
            break
        }

        // 已批准只代表允许启动，等待服务实际响应后再发出保护指令。
        let deadline = ContinuousClock.now + .seconds(3)
        while !Task.isCancelled && ContinuousClock.now < deadline {
            if !instrument.isLocalDaemonReady {
                await instrument.refreshFromHostAsync(deviceId: appModel.config.draft.deviceId)
            }
            if requireSleepHold && !appModel.isSleepHoldReady { await appModel.refreshSleepHold() }
            if instrument.isLocalDaemonReady && (!requireSleepHold || appModel.isSleepHoldReady) { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        if !Task.isCancelled { instrument.toastMessage = "后台服务未响应，请在设置中修复" }
        return false
    }

    /// 「复制命令」按钮行为：写入系统剪贴板。
    static func copyTextToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: - Path Helpers

    /// ~/.cicada 主目录。
    private static func cicadaHomeURL() -> URL {
        CicadaSentinelPaths.cicadaHomeDirectory()
    }

    /// 应用数据目录（VideoClip 父目录，与 `openSavedClips` 同根）。
    /// `videoClipDir` 在 main.swift 定义为 `Documents/VideoClip`，
    /// 录像实际写入此目录，故「打开数据目录」打开其父目录（即 Documents）。
    private static func appDataDirectoryURL() -> URL {
        videoClipDir.deletingLastPathComponent()
    }

    /// 在 Finder 中打开目录（不存在则先创建）。
    private static func openDirectory(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    /// 在 Finder 中显示并选中文件。
    private static func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

/// 一次性注入维护页三项宿主行为的 ViewModifier。
/// 在 App.swift 的 `WindowGroup(id:"main")` 上应用：
/// `.modifier(hostMaintenanceInjections(appDelegate: appDelegate))`。
struct HostMaintenanceInjectionsModifier: ViewModifier {
    @ObservedObject var appDelegate: AppDelegate
    @State private var showSetupGuide = false
    @State private var didEvaluateAutoOnboarding = false

    private var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    private func applyingHostEnvironment<V: View>(to view: V) -> some View {
        view
            .environment(\.folderActions, MaintenanceHostInjections.makeFolderActions())
            .environment(\.launchAtLoginToggle, MaintenanceHostInjections.makeLaunchAtLoginToggle())
            .environment(\.cameraAuthorizationStatus, MaintenanceHostInjections.cameraAuthorizationStatus)
            .environment(\.interfaceLanguageStore, .shared)
            .environment(\.menuBarIconStore, .shared)
            .environment(\.requestCameraPermission) {
                await MaintenanceHostInjections.requestCameraPermission()
            }
            .environment(\.sleepHoldInstallCommand, MaintenanceHostInjections.sleepHoldInstallCommand)
            .environment(\.daemonInstallCommand, MaintenanceHostInjections.daemonInstallCommand)
            .environment(\.launchDaemonInstaller, MaintenanceHostInjections.launchDaemonInstaller)
            .environment(\.launchSleepHoldInstaller, MaintenanceHostInjections.launchSleepHoldInstaller)
            .environment(\.setSleepGuard, MaintenanceHostInjections.setSleepGuard)
            .environment(\.openSetupGuide) {
                Task { @MainActor in
                    showSetupGuide = true
                }
            }
            .environment(\.copyTextToPasteboard, MaintenanceHostInjections.copyTextToPasteboard)
            .environment(\.cameraOptions) {
                MaintenanceHostInjections.availableCameraOptions()
            }
            .environment(\.runStartupChecks) {
                // `AppDelegate` 是 `@MainActor` 类，`runStartupChecks()` main-actor 隔离。
                // `runStartupChecks` 环境值类型是 `(() -> Void)?` nonisolated 闭包，
                // 用 `Task { @MainActor in ... }` 异步派发到主线程执行（fire-and-forget）。
                Task { @MainActor in
                    appDelegate.runStartupChecks()
                    // 把启动检查失败项映射为诊断写回 AppModel，供维护页诊断卡展示
                    // （否则失败项只留在 AppDelegate.startupDiagnostics，UI 无任何读取者）。
                    let messages = appDelegate.startupDiagnostics.map(\.message).joined(separator: "\n")
                    AppModel.shared.setStartupDiagnostic(message: messages.isEmpty ? nil : messages)
                }
            }
    }

    func body(content: Content) -> some View {
        applyingHostEnvironment(
            to: content
                .sheet(isPresented: $showSetupGuide) {
                    applyingHostEnvironment(
                        to: OnboardingPermissionsSheet(appModel: AppModel.shared) { didComplete in
                            if didComplete {
                                OnboardingCompletionPolicy.markCompleted()
                            }
                            showSetupGuide = false
                        }
                    )
                }
                .task {
                    guard !isRunningTests, !didEvaluateAutoOnboarding else { return }
                    didEvaluateAutoOnboarding = true
                    guard !OnboardingCompletionPolicy.isCompleted() else { return }

                    // 仅在轮询前加载一次配置，避免重试窗口内反复覆写用户已开始编辑的草稿；并真正 await 首轮探测结果。
                    AppModel.shared.config.load()
                    var isDaemonReady = false
                    for attempt in 0 ..< 8 {
                        await AppModel.shared.localInstrument.refreshFromHostAsync(deviceId: AppModel.shared.config.draft.deviceId)
                        if AppModel.shared.localInstrument.isLocalDaemonReady {
                            isDaemonReady = true
                            break
                        }
                        if attempt < 7 {
                            try? await Task.sleep(nanoseconds: 350_000_000)
                        }
                    }

                    await AppModel.shared.refreshSleepHold()
                    let isDesktop = MacHardwareProfile.current.isDesktop
                    let isSleepHoldReady = AppModel.shared.isSleepHoldReady
                    let isLocationAuthorized = (CLLocationManager().authorizationStatus == .authorizedAlways)
                    let isCameraAuthorized = AVCaptureDevice.authorizationStatus(for: .video) == .authorized

                    if OnboardingCompletionPolicy.hasAllRequiredAuthorizations(
                        isDaemonReady: isDaemonReady,
                        isDesktop: isDesktop,
                        isSleepHoldReady: isSleepHoldReady,
                        isLocationAuthorized: isLocationAuthorized,
                        isCameraAuthorized: isCameraAuthorized
                    ) || (isDaemonReady && (isDesktop || isSleepHoldReady)) {
                        OnboardingCompletionPolicy.markCompleted()
                        return
                    }

                    if OnboardingCompletionPolicy.shouldAutoPresent(
                        hasCompletedOnboarding: OnboardingCompletionPolicy.isCompleted(),
                        isDaemonReady: isDaemonReady,
                        isDesktop: isDesktop,
                        isSleepHoldReady: isSleepHoldReady,
                        isLocationAuthorized: isLocationAuthorized,
                        isCameraAuthorized: isCameraAuthorized
                    ) {
                        showSetupGuide = true
                    }
                }
        )
    }
}

/// 便捷构造器：`.hostMaintenanceInjections(appDelegate:)`。
extension View {
    func hostMaintenanceInjections(appDelegate: AppDelegate) -> some View {
        modifier(HostMaintenanceInjectionsModifier(appDelegate: appDelegate))
    }
}

// MARK: - InterfaceLanguageStore 宿主桥

@MainActor
extension InterfaceLanguageStore {
    /// 宿主共享桥：初值读 `AppLanguageStore.shared`，用户切换语言后持久化并调用
    /// `Language.apply()` 更新 `AppleLanguages` 与弹出重启提示。
    static let shared = InterfaceLanguageStore(
        interfaceLanguage: AppLanguageStore.shared.currentLanguage.interfaceTag
    ) { tag in
        guard let language = Language(interfaceTag: tag),
              language != AppLanguageStore.shared.currentLanguage
        else {
            return
        }
        AppLanguageStore.shared.save(language)
        language.apply()
    }
}

// MARK: - MenuBarIconStore 宿主桥

@MainActor
extension MenuBarIconStore {
    static let defaultsKey = "cicada.ui.showMenuBarIcon"

    static let shared: MenuBarIconStore = {
        let initial = UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true
        return MenuBarIconStore(isVisible: initial) { visible in
            UserDefaults.standard.set(visible, forKey: defaultsKey)
            MenuBarStatusItemController.shared.setVisible(visible)
            if !visible {
                NSApp.setActivationPolicy(.regular)
            }
        }
    }()
}
