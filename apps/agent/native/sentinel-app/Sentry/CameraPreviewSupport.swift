import AppKit
import AVFoundation
import CicadaUI
import SwiftUI

/// 在后台线程缓存并增量更新摄像头设备列表，避免在 `@MainActor` 同步调用
/// `AVCaptureDevice.DiscoverySession` 导致 400–990ms 冷启动/开页主线程冻结。
final class CameraDiscoveryCache: @unchecked Sendable {
    static let shared = CameraDiscoveryCache()

    private let discoveryQueue = DispatchQueue(label: "com.cicada.sentry.camera-discovery", qos: .utility)
    private let lock = NSLock()
    private var cachedDevices: [AVCaptureDevice] = []
    private var cachedCameraOptions: [CameraOption] = []
    private var hasPopulated = false
    private var isRefreshing = false
    private var needsRefreshAgain = false
    private var waiters: [([AVCaptureDevice]) -> Void] = []
    private var changeObservers: [UUID: ([AVCaptureDevice]) -> Void] = [:]
    private var notificationTokens: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            .AVCaptureDeviceWasConnected,
            .AVCaptureDeviceWasDisconnected,
        ]
        notificationTokens = names.map { name in
            center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.refreshAsync()
            }
        }
    }

    deinit {
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    func warmUp() {
        lock.lock()
        let shouldStart = !hasPopulated && !isRefreshing
        lock.unlock()
        if shouldStart {
            refreshAsync()
        }
    }

    /// 零阻塞返回已缓存的相机选项；若尚未预热则在后台异步拉取，绝不阻塞 `@MainActor`。
    func cachedOptions() -> [CameraOption] {
        lock.lock()
        let options = cachedCameraOptions
        let needsRefresh = !hasPopulated && !isRefreshing
        lock.unlock()
        if needsRefresh {
            refreshAsync()
        }
        return options
    }

    func discoverDevicesAsync() async -> [AVCaptureDevice] {
        await withCheckedContinuation { continuation in
            lock.lock()
            if hasPopulated {
                let devices = cachedDevices
                lock.unlock()
                continuation.resume(returning: devices)
                return
            }
            waiters.append { devices in
                continuation.resume(returning: devices)
            }
            let shouldDispatch = !isRefreshing
            if shouldDispatch {
                isRefreshing = true
            }
            lock.unlock()

            if shouldDispatch {
                enqueueDiscovery()
            }
        }
    }

    func addChangeObserver(_ observer: @escaping ([AVCaptureDevice]) -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        changeObservers[id] = observer
        lock.unlock()
        return id
    }

    func removeChangeObserver(_ id: UUID) {
        lock.lock()
        changeObservers.removeValue(forKey: id)
        lock.unlock()
    }

    func refreshAsync() {
        lock.lock()
        if isRefreshing {
            needsRefreshAgain = true
            lock.unlock()
            return
        }
        isRefreshing = true
        lock.unlock()
        enqueueDiscovery()
    }

    private func enqueueDiscovery() {
        discoveryQueue.async { [weak self] in
            guard let self else { return }
            let session = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInWideAngleCamera, .externalUnknown],
                mediaType: .video,
                position: .unspecified
            )
            let devices = session.devices
            let options = devices.map { CameraOption(id: $0.uniqueID, name: $0.localizedName) }

            self.lock.lock()
            self.cachedDevices = devices
            self.cachedCameraOptions = options
            self.hasPopulated = true
            let shouldRefreshAgain = self.needsRefreshAgain
            self.needsRefreshAgain = false
            self.isRefreshing = shouldRefreshAgain
            let pendingWaiters = self.waiters
            self.waiters.removeAll()
            let observers = Array(self.changeObservers.values)
            self.lock.unlock()

            for waiter in pendingWaiters {
                waiter(devices)
            }
            for observer in observers {
                observer(devices)
            }
            if shouldRefreshAgain {
                self.enqueueDiscovery()
            }
        }
    }
}

@MainActor
final class CameraManager: NSObject, ObservableObject {
    private let vm = SentryConfigurationManager.shared
    private let cameraController = CameraSessionController()
    private var discoveryObserverID: UUID?
    private var bootstrapTask: Task<Void, Never>?

    @Published var isAuthorized = false
    @Published var authorizationStatus: AVAuthorizationStatus = .notDetermined
    @Published var availableCameras: [AVCaptureDevice] = []
    @Published var selectedCamera: AVCaptureDevice?

    var captureSession: AVCaptureSession {
        cameraController.captureSession
    }

    override init() {
        super.init()
        discoveryObserverID = CameraDiscoveryCache.shared.addChangeObserver { [weak self] devices in
            DispatchQueue.main.async {
                self?.applyDiscoveredCameras(devices)
            }
        }
        bootstrapTask = Task { @MainActor [weak self] in
            async let discoveredDevices = CameraDiscoveryCache.shared.discoverDevicesAsync()
            async let authStatus = Task.detached(priority: .userInitiated) {
                AVCaptureDevice.authorizationStatus(for: .video)
            }.value
            let (devices, status) = await (discoveredDevices, authStatus)
            guard !Task.isCancelled, let self else { return }
            // 先完成摄像头发现与选定，再按授权状态启动预览，修复 init 时 selectedCamera 为 nil 导致预览不启动的问题。
            self.applyDiscoveredCameras(devices, startPreviewIfAuthorized: false)
            self.authorizationStatus = status
            self.isAuthorized = (status == .authorized)
            if self.isAuthorized {
                self.setupCamera()
            }
        }
    }

    private func applyDiscoveredCameras(
        _ devices: [AVCaptureDevice],
        startPreviewIfAuthorized: Bool = true
    ) {
        let previousID = selectedCamera?.uniqueID
        availableCameras = devices
        selectedCamera = preferredCamera(from: devices)
        if startPreviewIfAuthorized, isAuthorized, selectedCamera?.uniqueID != previousID {
            setupCamera()
        }
    }

    func requestPermission() {
        guard authorizationStatus == .notDetermined else {
            return
        }

        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                self?.applyAuthorization(granted: granted)
            }
        }
    }

    private func setupCamera() {
        guard let videoDevice = selectedCamera else { return }
        cameraController.startPreview(device: videoDevice)
    }

    func switchCamera(to device: AVCaptureDevice) {
        selectedCamera = device
        vm.cfg.sentryRecordingDevice = device.uniqueID
        guard isAuthorized else { return }
        setupCamera()
    }

    private func preferredCamera(from cameras: [AVCaptureDevice]) -> AVCaptureDevice? {
        let persistedID = vm.cfg.sentryRecordingDevice
        if let persisted = cameras.first(where: { $0.uniqueID == persistedID }) {
            return persisted
        }
        if let frontCamera = cameras.first(where: { $0.position == .front }) {
            return frontCamera
        }
        return cameras.first
    }

    private func applyAuthorization(granted: Bool) {
        authorizationStatus = granted ? .authorized : .denied
        isAuthorized = granted
        if granted { setupCamera() }
    }

    deinit {
        bootstrapTask?.cancel()
        if let discoveryObserverID {
            CameraDiscoveryCache.shared.removeChangeObserver(discoveryObserverID)
        }
        cameraController.stop()
    }
}

struct CameraPreviewView: NSViewRepresentable {
    let captureSession: AVCaptureSession

    func makeNSView(context _: Context) -> NSView {
        let view = NSView()

        let previewLayer = AVCaptureVideoPreviewLayer(session: captureSession)
        previewLayer.videoGravity = .resizeAspectFill

        view.layer = previewLayer
        view.wantsLayer = true

        return view
    }

    func updateNSView(_ nsView: NSView, context _: Context) {
        if let layer = nsView.layer as? AVCaptureVideoPreviewLayer {
            layer.session = captureSession
        }
    }
}
