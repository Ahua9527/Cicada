#if canImport(UIKit)
import AVFoundation
import UIKit

/// 原生 AVFoundation 二维码扫描器（仅用于扫描 Mac 端展示的 `cicada://pair?...` 配对码）。
public final class QRScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private let onScanned: (String) -> Void
    private let session = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private let statusLabel = UILabel()
    private var didDeliver = false

    public init(onScanned: @escaping (String) -> Void) {
        self.onScanned = onScanned
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        title = "扫描 Mac 配对二维码"
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "取消",
            style: .plain,
            target: self,
            action: #selector(closeTapped)
        )
        setupOverlayUI()
        configureCaptureSession()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopCapture()
    }

    private func setupOverlayUI() {
        let reticle = UIView()
        reticle.translatesAutoresizingMaskIntoConstraints = false
        reticle.layer.borderColor = UIColor.white.withAlphaComponent(0.88).cgColor
        reticle.layer.borderWidth = 2
        reticle.layer.cornerRadius = 24
        reticle.backgroundColor = .clear
        view.addSubview(reticle)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.text = "请对准 Mac「配对」页的二维码"
        statusLabel.font = .systemFont(ofSize: 13, weight: .medium)
        statusLabel.textColor = .white
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        view.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            reticle.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            reticle.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -24),
            reticle.widthAnchor.constraint(equalToConstant: 240),
            reticle.heightAnchor.constraint(equalToConstant: 240),

            statusLabel.topAnchor.constraint(equalTo: reticle.bottomAnchor, constant: 22),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
        ])
    }

    private func configureCaptureSession() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            startCapturePipeline()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted {
                        self?.startCapturePipeline()
                    } else {
                        self?.statusLabel.text = "未授予相机权限，请返回手动粘贴 cicada://pair 链接或前往设置开启相机。"
                    }
                }
            }
        default:
            statusLabel.text = "未授予相机权限，请返回手动粘贴 cicada://pair 链接或在系统设置中开启。"
        }
    }

    private func startCapturePipeline() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input)
        else {
            statusLabel.text = "当前设备无可用摄像头（如 Simulator），请返回粘贴 cicada://pair 链接。"
            return
        }

        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            statusLabel.text = "无法初始化二维码识别通道，请返回粘贴配对链接。"
            return
        }

        session.beginConfiguration()
        session.addInput(input)
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        if output.availableMetadataObjectTypes.contains(.qr) {
            output.metadataObjectTypes = [.qr]
        }
        session.commitConfiguration()

        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.insertSublayer(layer, at: 0)
        previewLayer = layer

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.session.startRunning()
        }
    }

    private func stopCapture() {
        guard session.isRunning else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.session.stopRunning()
        }
    }

    public func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !didDeliver,
              let first = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let raw = first.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.hasPrefix("cicada://pair")
        else {
            return
        }
        didDeliver = true
        stopCapture()
        let feedback = UINotificationFeedbackGenerator()
        feedback.notificationOccurred(.success)
        dismiss(animated: true) { [onScanned] in
            onScanned(raw)
        }
    }

    @objc private func closeTapped() {
        stopCapture()
        dismiss(animated: true)
    }
}
#endif
