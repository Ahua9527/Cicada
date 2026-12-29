import SwiftUI

/// 宿主可注入能力：保持 CicadaUI 不 import AppKit 系宿主依赖（NSWorkspace /
/// LaunchAtLogin），由宿主在 Scene 渲染处通过 `.environment(...)` 注入真实行为。
///
/// 三类注入：
/// 1. `folderActions`：维护页 `FolderGrid` 的 6 个按钮行为（默认空闭包，库独立可预览）。
/// 2. `launchAtLoginToggle`：维护页开机自启项（默认一个绑定 `@AppStorage` 的占位 Toggle，
///    库独立可预览；宿主注入真实 `LaunchAtLogin.Toggle` 才会注册开机自启）。
/// 3. `runStartupChecks`：维护页「运行启动检查」按钮行为（默认调 `appModel.refreshAll()`，
///    宿主可注入 `AppDelegate.runStartupChecks()` 走启动诊断链路）。

// MARK: - FolderActions

private struct FolderActionsKey: EnvironmentKey {
    /// 默认 6 个占位按钮，闭包全空，保持 CicadaUI 不依赖 AppKit。
    /// 标签与图标与设计稿一致；宿主注入时替换为真实 `NSWorkspace` 行为。
    static let defaultValue: [FolderAction] = [
        FolderAction(systemImage: "folder", label: "配置目录", isDanger: false, action: {}),
        FolderAction(systemImage: "doc.text", label: "运行日志", isDanger: false, action: {}),
        FolderAction(systemImage: "gearshape", label: "配置文件", isDanger: false, action: {}),
        FolderAction(systemImage: "arrow.triangle.2.circlepath", label: "重启服务", isDanger: false, action: {}),
        FolderAction(systemImage: "trash", label: "清理缓存", isDanger: false, action: {}),
        FolderAction(systemImage: "exclamationmark.triangle", label: "恢复默认", isDanger: true, action: {}),
    ]
}

extension EnvironmentValues {
    /// 维护页 `FolderGrid` 的按钮行为列表。宿主注入真实 NSWorkspace 行为。
    public var folderActions: [FolderAction] {
        get { self[FolderActionsKey.self] }
        set { self[FolderActionsKey.self] = newValue }
    }
}

// MARK: - LaunchAtLogin Toggle

/// 开机自启项的注入接口：返回一个 Toggle 视图。
/// 宿主注入真实 `LaunchAtLogin.Toggle`（写 SMLoginItemSetEnabled）；
/// 库默认返回绑定 `@AppStorage("launchAtLogin")` 的占位 Toggle（仅预览用，不真正注册自启）。
public struct LaunchAtLoginToggleProvider: Sendable {
    public let makeView: @MainActor @Sendable () -> AnyView

    public init(makeView: @MainActor @escaping @Sendable () -> AnyView) {
        self.makeView = makeView
    }

    /// 库默认占位：仅写入 `@AppStorage("launchAtLogin")` 的普通 Toggle。
    /// 不依赖 LaunchAtLogin 第三方库，供 CicadaUI 独立预览/单测用。
    public static let `default` = LaunchAtLoginToggleProvider {
        AnyView(PlaceholderLaunchAtLoginToggle())
    }
}

/// 库默认占位 Toggle：写 `@AppStorage("launchAtLogin")`，不注册真正自启。
private struct PlaceholderLaunchAtLoginToggle: View {
    @AppStorage("launchAtLogin") private var launchAtLogin: Bool = false

    var body: some View {
        Toggle("", isOn: $launchAtLogin)
            .labelsHidden()
            .tint(.cicadaAccent)
    }
}

private struct LaunchAtLoginToggleKey: EnvironmentKey {
    static let defaultValue: LaunchAtLoginToggleProvider = .default
}

extension EnvironmentValues {
    /// 维护页开机自启 Toggle 注入点。宿主注入真实 LaunchAtLogin.Toggle。
    public var launchAtLoginToggle: LaunchAtLoginToggleProvider {
        get { self[LaunchAtLoginToggleKey.self] }
        set { self[LaunchAtLoginToggleKey.self] = newValue }
    }
}

// MARK: - Run Startup Checks

private struct RunStartupChecksKey: EnvironmentKey {
    /// 默认 `nil`：MaintenancePane 回退到 `appModel.refreshAll()` 刷新 IPC 快照
    /// （库独立可用，无宿主 AppDelegate 依赖）。
    /// 宿主注入非空闭包时走 `AppDelegate.runStartupChecks()` 启动诊断链路。
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    /// 维护页「运行启动检查」按钮行为。`nil` 时回退到 `appModel.refreshAll()`；
    /// 宿主注入非空闭包（如 `AppDelegate.runStartupChecks()`）走启动诊断链路。
    public var runStartupChecks: (() -> Void)? {
        get { self[RunStartupChecksKey.self] }
        set { self[RunStartupChecksKey.self] = newValue }
    }
}

// MARK: - SleepHold Manual Install

private struct SleepHoldInstallCommandKey: EnvironmentKey {
    /// 库默认：假定 `cicada` 已在 PATH。宿主注入包内 helper 的绝对路径版本。
    /// 库默认：假定 `cicada` 已在 PATH。宿主注入包内 helper 的绝对路径版本。
    /// 不加 sudo 前缀：install 内部按需调用 sudo 并提示密码；整体加 sudo 会让
    /// 进程以 root 运行，路径/属主解析需依赖 SUDO_* 还原（已兼容，但直接运行为正路径）。
    static let defaultValue = "cicada advanced sleep install"
}

private struct CopyTextToPasteboardKey: EnvironmentKey {
    /// 默认 `nil`：仅展示可选中命令文本，不显示复制按钮（库独立预览无 AppKit 依赖）。
    static let defaultValue: ((String) -> Void)? = nil
}

/// 后台服务（进程内控制服务或 SMAppService.daemon）启动与注册结果。
public enum DaemonServiceInstallOutcome: Equatable, Sendable {
    case enabled
    case requiresApproval
    case failed(String)
}

private struct DaemonInstallCommandKey: EnvironmentKey {
    /// 默认假设 `cicada` 在 PATH；宿主注入包内 `Contents/Helpers/cicada` 绝对路径。
    static let defaultValue = "cicada advanced daemon install"
}

private struct LaunchDaemonInstallerKey: EnvironmentKey {
    /// 宿主注入的本机控制服务启动闭包（由主程序进程内托管，无需手动后台授权）。
    static let defaultValue: (() -> DaemonServiceInstallOutcome)? = nil
}

private struct LaunchSleepHoldInstallerKey: EnvironmentKey {
    /// 宿主注入的原生 SMAppService.daemon 合盖防休眠守护注册闭包。
    static let defaultValue: (() -> DaemonServiceInstallOutcome)? = nil
}

private struct SetSleepGuardKey: EnvironmentKey {
    static let defaultValue: (@MainActor (AppModel, Bool) async -> Void)? = nil
}

private struct OpenSetupGuideKey: EnvironmentKey {
    /// 宿主注入的统一安装与权限引导弹窗入口（由 jaywcjlove/PermissionFlow 驱动）。
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    /// 维护页 SleepHold 手动安装命令（可复制）。
    /// 沙箱应用无法自动注册 root LaunchDaemon（见 issue #9），入口退化为命令行指引。
    public var sleepHoldInstallCommand: String {
        get { self[SleepHoldInstallCommandKey.self] }
        set { self[SleepHoldInstallCommandKey.self] = newValue }
    }

    /// 首次启动本机后台控制服务（cicada-agent）的终端安装/启动命令。
    public var daemonInstallCommand: String {
        get { self[DaemonInstallCommandKey.self] }
        set { self[DaemonInstallCommandKey.self] = newValue }
    }

    /// 启动/恢复本机控制服务（由主程序进程内托管）。
    public var launchDaemonInstaller: (() -> DaemonServiceInstallOutcome)? {
        get { self[LaunchDaemonInstallerKey.self] }
        set { self[LaunchDaemonInstallerKey.self] = newValue }
    }

    /// 原生启用合盖防休眠特权守护（SMAppService.daemon）。
    public var launchSleepHoldInstaller: (() -> DaemonServiceInstallOutcome)? {
        get { self[LaunchSleepHoldInstallerKey.self] }
        set { self[LaunchSleepHoldInstallerKey.self] = newValue }
    }

    /// 点击保护开关后，由宿主按需注册服务并在用户批准后继续这次请求。
    public var setSleepGuard: (@MainActor (AppModel, Bool) async -> Void)? {
        get { self[SetSleepGuardKey.self] }
        set { self[SetSleepGuardKey.self] = newValue }
    }

    /// 打开统一「服务安装与权限引导中心」（PermissionFlow）。
    public var openSetupGuide: (() -> Void)? {
        get { self[OpenSetupGuideKey.self] }
        set { self[OpenSetupGuideKey.self] = newValue }
    }

    /// 「复制命令」按钮行为。宿主注入 NSPasteboard 实现；nil 时隐藏按钮，仅保留可选中文本。
    public var copyTextToPasteboard: ((String) -> Void)? {
        get { self[CopyTextToPasteboardKey.self] }
        set { self[CopyTextToPasteboardKey.self] = newValue }
    }
}

// MARK: - Camera Permission

/// 相机授权状态的包内镜像（避免 CicadaUI 依赖 AVFoundation）。
public enum CameraAuthorizationStatus: Equatable {
    case notDetermined
    case restricted
    case denied
    case authorized
}

private struct CameraAuthorizationStatusKey: EnvironmentKey {
    /// 默认 `.authorized`：库独立预览/单测时不显示权限引导。
    static let defaultValue: () -> CameraAuthorizationStatus = { .authorized }
}

private struct RequestCameraPermissionKey: EnvironmentKey {
    static let defaultValue: (() async -> CameraAuthorizationStatus)? = nil
}

extension EnvironmentValues {
    /// 查询当前相机授权状态。宿主注入 `AVCaptureDevice.authorizationStatus(for: .video)` 映射。
    public var cameraAuthorizationStatus: () -> CameraAuthorizationStatus {
        get { self[CameraAuthorizationStatusKey.self] }
        set { self[CameraAuthorizationStatusKey.self] = newValue }
    }

    /// 请求相机授权并返回系统最终状态。`nil` 时 RecordingCard 不显示请求按钮；
    /// 宿主注入 `AVCaptureDevice.requestAccess(for: .video)` 的异步结果。
    public var requestCameraPermission: (() async -> CameraAuthorizationStatus)? {
        get { self[RequestCameraPermissionKey.self] }
        set { self[RequestCameraPermissionKey.self] = newValue }
    }
}

// MARK: - Camera Options

/// 可选相机设备（包内值类型，避免 CicadaUI 依赖 AVFoundation）。
public struct CameraOption: Identifiable, Hashable {
    public let id: String
    public let name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

private struct CameraOptionsKey: EnvironmentKey {
    /// 默认空列表：库独立预览/单测时不显示设备选择器。
    static let defaultValue: () -> [CameraOption] = { [] }
}

extension EnvironmentValues {
    /// 可用相机列表。宿主注入 `AVCaptureDevice.DiscoverySession` 映射；
    /// 多摄像头 Mac 在授权态下用此列表渲染设备选择器（绑定 `sentryRecordingDevice`）。
    public var cameraOptions: () -> [CameraOption] {
        get { self[CameraOptionsKey.self] }
        set { self[CameraOptionsKey.self] = newValue }
    }
}

// MARK: - Interface Language

@MainActor
public final class InterfaceLanguageStore: ObservableObject {
    @Published public var interfaceLanguage: String {
        didSet { onChange(interfaceLanguage) }
    }

    private let onChange: (String) -> Void

    public init(
        interfaceLanguage: String,
        onChange: @escaping (String) -> Void
    ) {
        self.interfaceLanguage = interfaceLanguage
        self.onChange = onChange
    }
}

private struct InterfaceLanguageStoreKey: EnvironmentKey {
    static let defaultValue: InterfaceLanguageStore? = nil
}

extension EnvironmentValues {
    public var interfaceLanguageStore: InterfaceLanguageStore? {
        get { self[InterfaceLanguageStoreKey.self] }
        set { self[InterfaceLanguageStoreKey.self] = newValue }
    }
}

// MARK: - Menu Bar Icon Visibility

/// 菜单栏眼睛图标显示状态存储（避免在 `SwiftUI.App` 上直接放 `@AppStorage` 触发 `AppGraph` 菜单循环重建）。
@MainActor
public final class MenuBarIconStore: ObservableObject {
    @Published public var isVisible: Bool {
        didSet {
            guard oldValue != isVisible else { return }
            onChange(isVisible)
        }
    }

    private let onChange: (Bool) -> Void

    public init(
        isVisible: Bool = true,
        onChange: @escaping (Bool) -> Void = { _ in }
    ) {
        self.isVisible = isVisible
        self.onChange = onChange
    }
}

private struct MenuBarIconStoreKey: EnvironmentKey {
    static let defaultValue: MenuBarIconStore? = nil
}

extension EnvironmentValues {
    public var menuBarIconStore: MenuBarIconStore? {
        get { self[MenuBarIconStoreKey.self] }
        set { self[MenuBarIconStoreKey.self] = newValue }
    }
}

// MARK: - App Updates (Sparkle)

@MainActor
public final class AppUpdateStore: ObservableObject {
    @Published public var canCheckForUpdates: Bool
    @Published public var automaticallyChecksForUpdates: Bool {
        didSet {
            guard oldValue != automaticallyChecksForUpdates else { return }
            onAutomaticChecksChange(automaticallyChecksForUpdates)
        }
    }

    public let currentVersion: String
    private let onCheckForUpdates: () -> Void
    private let onAutomaticChecksChange: (Bool) -> Void

    public init(
        currentVersion: String,
        canCheckForUpdates: Bool = false,
        automaticallyChecksForUpdates: Bool = true,
        onCheckForUpdates: @escaping () -> Void = {},
        onAutomaticChecksChange: @escaping (Bool) -> Void = { _ in }
    ) {
        self.currentVersion = currentVersion
        self.canCheckForUpdates = canCheckForUpdates
        self.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        self.onCheckForUpdates = onCheckForUpdates
        self.onAutomaticChecksChange = onAutomaticChecksChange
    }

    public func checkForUpdates() {
        onCheckForUpdates()
    }
}

private struct AppUpdateStoreKey: EnvironmentKey {
    static let defaultValue: AppUpdateStore? = nil
}

extension EnvironmentValues {
    public var appUpdateStore: AppUpdateStore? {
        get { self[AppUpdateStoreKey.self] }
        set { self[AppUpdateStoreKey.self] = newValue }
    }
}

// MARK: - Open Control Center

private struct OpenControlCenterKey: EnvironmentKey {
    /// 默认 `nil`:MenuBarDropdown 回退为仅切 `router.selection`(库独立可预览)。
    /// 宿主注入 `ControlCenterRouter.shared.open(_:)` 走完整开窗口链路
    /// (activate + 置前 + 去重)。
    static let defaultValue: ((NavSection) -> Void)? = nil
}

extension EnvironmentValues {
    /// 菜单栏「打开控制中心/设置…/维护…」按钮的宿主注入。
    /// 统一走 `SentinelController.openMainWindow()` 单一 opener——openWindow(id:)
    /// 若存在多个环境来源(label bridge / MenuBarExtra content),各自首调会各建一窗,
    /// 用户看到两个控制中心重叠。
    public var openControlCenter: ((NavSection) -> Void)? {
        get { self[OpenControlCenterKey.self] }
        set { self[OpenControlCenterKey.self] = newValue }
    }
}
