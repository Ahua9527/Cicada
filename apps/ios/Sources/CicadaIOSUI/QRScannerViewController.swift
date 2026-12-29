#if canImport(UIKit)
import AVFoundation
import UIKit

private final class QRDeliveryGate: @unchecked Sendable {
    private let lock = NSLock()
    private var delivered = false
    private var lastInvalidUptimeNs: UInt64 = 0

    func tryClaimDelivery() -> Bool {
        lock.withLock {
            guard !delivered else { return false }
            delivered = true
            return true
        }
    }

    func shouldEmitInvalidWarning(nowNs: UInt64, minIntervalNs: UInt64 = 2_000_000_000) -> Bool {
        lock.withLock {
            guard !delivered else { return false }
            let elapsed = nowNs >= lastInvalidUptimeNs ? (nowNs - lastInvalidUptimeNs) : 0
            guard lastInvalidUptimeNs == 0 || elapsed >= minIntervalNs else { return false }
            lastInvalidUptimeNs = nowNs
            return true
        }
    }
}

/// 原生 AVFoundation 二维码扫描器（仅用于扫描 Mac 端展示的 `cicada://pair?...` 配对码）。
/// 采用暗场挖空遮罩 + 蝉翼翡翠青精密四角取景框 + 磨砂提示胶囊，聚焦扫码区域。
public final class QRScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private let onScanned: (String) -> Void
    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.cicada.ios.qr.session")
    private let metadataQueue = DispatchQueue(label: "com.cicada.ios.qr.metadata", qos: .userInitiated)
    private var isSessionConfigured = false
    private var metadataOutput: AVCaptureMetadataOutput?
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private let dimMaskLayer = CAShapeLayer()
    private let cornerBracketLayer = CAShapeLayer()
    private let reticleGuideView = UIView()
    private let statusPill = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterialDark))
    private let statusLabel = UILabel()
    private let settingsButton = UIButton(type: .system)
    private var foregroundObserver: NSObjectProtocol?
    private let deliveryGate = QRDeliveryGate()
    private var didDeliver = false

    public init(onScanned: @escaping (String) -> Void) {
        self.onScanned = onScanned
        super.init(nibName: nil, bundle: nil)
    }

    deinit {
        if let foregroundObserver {
            NotificationCenter.default.removeObserver(foregroundObserver)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        title = "扫码连接"

        let navAppearance = UINavigationBarAppearance()
        navAppearance.configureWithTransparentBackground()
        navAppearance.titleTextAttributes = [.foregroundColor: UIColor.white]
        navigationItem.standardAppearance = navAppearance
        navigationItem.scrollEdgeAppearance = navAppearance
        navigationController?.navigationBar.tintColor = .white

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "取消",
            style: .plain,
            target: self,
            action: #selector(closeTapped)
        )
        setupOverlayUI()
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, !self.didDeliver else { return }
            self.configureCaptureSession()
        }
        configureCaptureSession()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        updatePreviewOrientation()
        updateReticleOverlayPaths()
        updateMetadataRectOfInterest()
    }

    private func updatePreviewOrientation() {
        guard let connection = previewLayer?.connection else { return }
        let orientation = view.window?.windowScene?.interfaceOrientation ?? .portrait
        let angle: CGFloat
        switch orientation {
        case .landscapeLeft:
            angle = 180
        case .landscapeRight:
            angle = 0
        case .portraitUpsideDown:
            angle = 270
        default:
            angle = 90
        }
        if connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopCapture()
    }

    private func setupOverlayUI() {
        dimMaskLayer.fillRule = .evenOdd
        dimMaskLayer.fillColor = UIColor.black.withAlphaComponent(0.54).cgColor
        view.layer.addSublayer(dimMaskLayer)

        cornerBracketLayer.fillColor = UIColor.clear.cgColor
        cornerBracketLayer.strokeColor = GalleryPalette.jadeBright.cgColor
        cornerBracketLayer.lineWidth = 3.5
        cornerBracketLayer.lineCap = .round
        cornerBracketLayer.lineJoin = .round
        view.layer.addSublayer(cornerBracketLayer)

        reticleGuideView.translatesAutoresizingMaskIntoConstraints = false
        reticleGuideView.backgroundColor = .clear
        reticleGuideView.layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
        reticleGuideView.layer.borderWidth = 1
        reticleGuideView.layer.cornerRadius = GalleryMetrics.Radius.xl
        reticleGuideView.layer.cornerCurve = .continuous
        view.addSubview(reticleGuideView)

        statusPill.translatesAutoresizingMaskIntoConstraints = false
        statusPill.clipsToBounds = true
        statusPill.layer.cornerRadius = 20
        statusPill.layer.cornerCurve = .continuous
        statusPill.layer.borderColor = UIColor.white.withAlphaComponent(0.16).cgColor
        statusPill.layer.borderWidth = 1
        view.addSubview(statusPill)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.text = "对准电脑「配对」页上的二维码"
        statusLabel.font = GalleryTypography.bodyStrong
        statusLabel.textColor = .white
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusPill.contentView.addSubview(statusLabel)

        var settingsConfig = UIButton.Configuration.filled()
        var settingsTitle = AttributedString("前往系统设置")
        settingsTitle.font = GalleryTypography.bodyStrong
        settingsConfig.attributedTitle = settingsTitle
        settingsConfig.baseBackgroundColor = GalleryPalette.jadeMid
        settingsConfig.baseForegroundColor = .white
        settingsConfig.cornerStyle = .capsule
        settingsButton.configuration = settingsConfig
        settingsButton.translatesAutoresizingMaskIntoConstraints = false
        settingsButton.isHidden = true
        settingsButton.addTarget(self, action: #selector(openSystemSettings), for: .touchUpInside)
        view.addSubview(settingsButton)

        NSLayoutConstraint.activate([
            reticleGuideView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            reticleGuideView.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -28),
            reticleGuideView.widthAnchor.constraint(equalToConstant: 244),
            reticleGuideView.heightAnchor.constraint(equalToConstant: 244),

            statusPill.topAnchor.constraint(equalTo: reticleGuideView.bottomAnchor, constant: GalleryMetrics.Spacing.s6),
            statusPill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusPill.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -48),

            statusLabel.topAnchor.constraint(equalTo: statusPill.contentView.topAnchor, constant: 10),
            statusLabel.leadingAnchor.constraint(equalTo: statusPill.contentView.leadingAnchor, constant: 18),
            statusLabel.trailingAnchor.constraint(equalTo: statusPill.contentView.trailingAnchor, constant: -18),
            statusLabel.bottomAnchor.constraint(equalTo: statusPill.contentView.bottomAnchor, constant: -10),

            settingsButton.topAnchor.constraint(equalTo: statusPill.bottomAnchor, constant: GalleryMetrics.Spacing.s4),
            settingsButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            settingsButton.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    private func updateReticleOverlayPaths() {
        let holeRect = reticleGuideView.frame
        guard holeRect.width > 0 else { return }

        let maskPath = UIBezierPath(rect: view.bounds)
        let cutoutPath = UIBezierPath(roundedRect: holeRect, cornerRadius: GalleryMetrics.Radius.xl)
        maskPath.append(cutoutPath)
        dimMaskLayer.frame = view.bounds
        dimMaskLayer.path = maskPath.cgPath

        let r: CGFloat = GalleryMetrics.Radius.xl
        let arm: CGFloat = 24
        let brackets = UIBezierPath()

        // 左上角
        brackets.move(to: CGPoint(x: holeRect.minX, y: holeRect.minY + r + arm))
        brackets.addLine(to: CGPoint(x: holeRect.minX, y: holeRect.minY + r))
        brackets.addArc(
            withCenter: CGPoint(x: holeRect.minX + r, y: holeRect.minY + r),
            radius: r,
            startAngle: .pi,
            endAngle: 1.5 * .pi,
            clockwise: true
        )
        brackets.addLine(to: CGPoint(x: holeRect.minX + r + arm, y: holeRect.minY))

        // 右上角
        brackets.move(to: CGPoint(x: holeRect.maxX - r - arm, y: holeRect.minY))
        brackets.addLine(to: CGPoint(x: holeRect.maxX - r, y: holeRect.minY))
        brackets.addArc(
            withCenter: CGPoint(x: holeRect.maxX - r, y: holeRect.minY + r),
            radius: r,
            startAngle: 1.5 * .pi,
            endAngle: 0,
            clockwise: true
        )
        brackets.addLine(to: CGPoint(x: holeRect.maxX, y: holeRect.minY + r + arm))

        // 右下角
        brackets.move(to: CGPoint(x: holeRect.maxX, y: holeRect.maxY - r - arm))
        brackets.addLine(to: CGPoint(x: holeRect.maxX, y: holeRect.maxY - r))
        brackets.addArc(
            withCenter: CGPoint(x: holeRect.maxX - r, y: holeRect.maxY - r),
            radius: r,
            startAngle: 0,
            endAngle: 0.5 * .pi,
            clockwise: true
        )
        brackets.addLine(to: CGPoint(x: holeRect.maxX - r - arm, y: holeRect.maxY))

        // 左下角
        brackets.move(to: CGPoint(x: holeRect.minX + r + arm, y: holeRect.maxY))
        brackets.addLine(to: CGPoint(x: holeRect.minX + r, y: holeRect.maxY))
        brackets.addArc(
            withCenter: CGPoint(x: holeRect.minX + r, y: holeRect.maxY - r),
            radius: r,
            startAngle: 0.5 * .pi,
            endAngle: .pi,
            clockwise: true
        )
        brackets.addLine(to: CGPoint(x: holeRect.minX, y: holeRect.maxY - r - arm))

        cornerBracketLayer.frame = view.bounds
        cornerBracketLayer.path = brackets.cgPath
    }

    private func updateMetadataRectOfInterest() {
        guard let previewLayer,
              previewLayer.bounds.width > 0,
              previewLayer.bounds.height > 0,
              reticleGuideView.frame.width > 0,
              reticleGuideView.frame.height > 0
        else {
            return
        }
        let converted = previewLayer.metadataOutputRectConverted(fromLayerRect: reticleGuideView.frame)
        guard !converted.isEmpty,
              converted.origin.x.isFinite, converted.origin.y.isFinite,
              converted.size.width.isFinite, converted.size.height.isFinite,
              converted.width > 0, converted.height > 0
        else {
            return
        }
        sessionQueue.async { [weak self] in
            guard let self, let output = self.metadataOutput else { return }
            if output.rectOfInterest != converted {
                output.rectOfInterest = converted
            }
        }
    }

    private func configureCaptureSession() {
        guard !didDeliver else { return }
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            settingsButton.isHidden = true
            statusLabel.text = "对准电脑「配对」页上的二维码"
            startCapturePipeline()
        case .notDetermined:
            settingsButton.isHidden = true
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self, !self.didDeliver else { return }
                    if granted {
                        self.settingsButton.isHidden = true
                        self.statusLabel.text = "对准电脑「配对」页上的二维码"
                        self.startCapturePipeline()
                    } else {
                        self.statusLabel.text = "请在系统设置中开启相机权限"
                        self.settingsButton.isHidden = false
                    }
                }
            }
        default:
            statusLabel.text = "请在系统设置中开启相机权限"
            settingsButton.isHidden = false
        }
    }

    @objc private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private func startCapturePipeline() {
        guard !didDeliver else { return }
        if previewLayer == nil {
            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.insertSublayer(layer, at: 0)
            previewLayer = layer
            updatePreviewOrientation()
        }

        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.isSessionConfigured {
                guard let device = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: device),
                      self.session.canAddInput(input)
                else {
                    DispatchQueue.main.async {
                        self.statusLabel.text = "当前设备无可用相机，请返回粘贴链接"
                    }
                    return
                }

                let output = AVCaptureMetadataOutput()
                guard self.session.canAddOutput(output) else {
                    DispatchQueue.main.async {
                        self.statusLabel.text = "相机暂不可用，请返回粘贴配对链接"
                    }
                    return
                }

                self.session.beginConfiguration()
                if self.session.canSetSessionPreset(.hd1280x720) {
                    self.session.sessionPreset = .hd1280x720
                }
                self.session.addInput(input)
                self.session.addOutput(output)
                output.setMetadataObjectsDelegate(self, queue: self.metadataQueue)
                if output.availableMetadataObjectTypes.contains(.qr) {
                    output.metadataObjectTypes = [.qr]
                }
                self.session.commitConfiguration()
                self.metadataOutput = output
                self.isSessionConfigured = true
            }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            DispatchQueue.main.async { [weak self] in
                self?.updateMetadataRectOfInterest()
            }
        }
    }

    private func stopCapture() {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    public nonisolated func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let first = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let raw = first.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else {
            return
        }

        if !raw.hasPrefix("cicada://pair") {
            let nowNs = DispatchTime.now().uptimeNanoseconds
            if deliveryGate.shouldEmitInvalidWarning(nowNs: nowNs) {
                Task { @MainActor [weak self] in
                    guard let self, !self.didDeliver else { return }
                    self.statusLabel.text = "非 Cicada 配对二维码，请对准电脑配对页二维码"
                    UINotificationFeedbackGenerator().notificationOccurred(.warning)
                }
            }
            return
        }

        guard deliveryGate.tryClaimDelivery() else { return }

        Task { @MainActor [weak self] in
            guard let self, !self.didDeliver else { return }
            self.didDeliver = true
            self.stopCapture()
            let feedback = UINotificationFeedbackGenerator()
            feedback.notificationOccurred(.success)
            self.dismiss(animated: true) { [onScanned = self.onScanned] in
                onScanned(raw)
            }
        }
    }

    @objc private func closeTapped() {
        stopCapture()
        dismiss(animated: true)
    }
}
#endif
