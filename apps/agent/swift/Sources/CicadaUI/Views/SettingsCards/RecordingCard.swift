import SwiftUI

/// 录像设置卡：录像 Toggle + 相机权限引导 + 预览占位。
///
/// 授权状态经 `cameraAuthorizationStatus` 注入查询；`.notDetermined` 时显示
/// 「请求相机权限」按钮（`requestCameraPermission` 注入），且开启录像 Toggle 时
/// 自动触发授权请求——否则 `Sentry.startRecording()` 会因未授权静默返回，
/// 录像永远不可用。
struct RecordingCard: View {
    @ObservedObject var model: ConfigModel
    @Environment(\.cameraAuthorizationStatus) private var cameraAuthorizationStatus
    @Environment(\.requestCameraPermission) private var requestCameraPermission
    @Environment(\.cameraOptions) private var cameraOptions
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme

    @State private var authStatus: CameraAuthorizationStatus?
    @State private var isRequestingPermission = false
    @State private var cameras: [CameraOption] = []
    @State private var cameraRefreshTask: Task<Void, Never>?

    var body: some View {
        let isDark = colorScheme == .dark
        Card(title: "异常抓拍") {
            VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s4) {
                SettingRow(title: "自动抓拍", desc: "检测到异常时录制现场画面", showDivider: false) {
                    CicadaFluidToggle(
                        isOn: recordingEnabledBinding,
                        isDark: isDark,
                        width: 48,
                        height: 26
                    )
                }
                cameraContent
                    .frame(height: 200)
                    .id(permissionPhase)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: permissionPhase)
        .onAppear {
            refreshAuthorizationStateAsync()
        }
        .onDisappear {
            cameraRefreshTask?.cancel()
            cameraRefreshTask = nil
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                refreshAuthorizationStateAsync()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: CameraDeviceNotifications.wasConnected)) { _ in
            refreshAuthorizationStateAsync()
        }
        .onReceive(NotificationCenter.default.publisher(for: CameraDeviceNotifications.wasDisconnected)) { _ in
            refreshAuthorizationStateAsync()
        }
    }

    private var recordingEnabledBinding: Binding<Bool> {
        Binding(
            get: { model.sentry.sentryRecordingEnabled },
            set: { newValue in
                model.sentry.sentryRecordingEnabled = newValue
                if newValue, authStatus == .notDetermined {
                    requestPermission()
                }
            }
        )
    }

    @ViewBuilder
    private var cameraContent: some View {
        switch permissionPhase {
        case .checking:
            CameraPreviewPlaceholder(
                title: "检查权限",
                subtitle: "正在读取相机权限状态"
            )
        case .requesting:
            CameraPreviewPlaceholder(
                title: "等待允许",
                subtitle: "请在系统弹窗中点击允许"
            )
        case .status(.notDetermined):
            CameraPreviewPlaceholder(
                title: "需要相机",
                subtitle: "允许使用相机后才能自动抓拍"
            ) {
                if requestCameraPermission != nil {
                    Button("开启相机") { requestPermission() }
                        .buttonStyle(PrimaryButtonStyle())
                        .padding(.top, DesignMetrics.Spacing.s1)
                }
            }
        case .status(.restricted), .status(.denied):
            CameraPreviewPlaceholder()
        case .status(.authorized):
            CameraPreviewPlaceholder(
                title: "相机就绪",
                subtitle: "检测到异常时将自动录制画面"
            ) {
                if cameras.count > 1 {
                    Picker(selection: $model.sentry.sentryRecordingDevice) {
                        Text("默认").tag(String?.none)
                        ForEach(cameras) { camera in
                            Text(camera.name).tag(Optional(camera.id))
                        }
                    } label: {
                        Text("选择相机")
                    }
                    .pickerStyle(.menu)
                } else {
                    EmptyView()
                }
            }
        }
    }

    private func requestPermission() {
        guard let requestCameraPermission else { return }
        isRequestingPermission = true
        let optionsBox = UncheckedSendableBox(value: cameraOptions)
        Task { @MainActor in
            let nextStatus = await requestCameraPermission()
            let nextCameras = await Task.detached(priority: .utility) {
                optionsBox.value()
            }.value
            if authStatus != nextStatus { authStatus = nextStatus }
            if cameras != nextCameras { cameras = nextCameras }
            isRequestingPermission = false
        }
    }

    private func refreshAuthorizationStateAsync() {
        cameraRefreshTask?.cancel()
        let authBox = UncheckedSendableBox(value: cameraAuthorizationStatus)
        let optionsBox = UncheckedSendableBox(value: cameraOptions)
        cameraRefreshTask = Task { @MainActor in
            let (nextStatus, nextCameras) = await Task.detached(priority: .utility) {
                (authBox.value(), optionsBox.value())
            }.value
            guard !Task.isCancelled else { return }
            if authStatus != nextStatus { authStatus = nextStatus }
            if cameras != nextCameras { cameras = nextCameras }
            cameraRefreshTask = nil
        }
    }

    private var permissionPhase: PermissionPhase {
        if isRequestingPermission { return .requesting }
        guard let authStatus else { return .checking }
        return .status(authStatus)
    }

    private enum PermissionPhase: Hashable {
        case checking
        case requesting
        case status(CameraAuthorizationStatus)
    }
}

#Preview {
    RecordingCard(model: ConfigModel())
        .padding()
        .background(.cicadaBgSurface)
        .frame(width: 500)
}
