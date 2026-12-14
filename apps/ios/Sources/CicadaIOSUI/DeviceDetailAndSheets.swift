#if canImport(UIKit)
import CicadaClientCore
import UIKit

/// 单台 Mac 深度控制页（支持流体开关防休眠、哨兵守护、Privacy Shield 材质、屏幕唤醒/息屏、Headless Test 日志入口与熔岩琥珀滑动锁屏）。
public final class DeviceDetailViewController: UIViewController {
    private let deviceId: String
    private let client: CicadaControlClient
    private let pairingManager: PairingManager?

    private let stackView = UIStackView()
    private let lidGuardSwitch = CicadaFluidToggleView()
    private let sentrySwitch = CicadaFluidToggleView()
    private let shieldThemeSegment = GallerySegmentedControl(
        items: [
            GallerySegmentItem(title: "日照白纱", symbolName: "sun.horizon.fill"),
            GallerySegmentItem(title: "长虹玻璃", symbolName: "rectangle.split.3x1"),
            GallerySegmentItem(title: "擦雾雨窗", symbolName: "cloud.rain.fill"),
        ],
        height: 52
    )
    private let slideToLockView = SlideToLockView()
    private let statusBannerLabel = UILabel()
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    public init(deviceId: String, client: CicadaControlClient, pairingManager: PairingManager? = nil) {
        self.deviceId = deviceId
        self.client = client
        self.pairingManager = pairingManager
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = GalleryPalette.canvas
        navigationController?.setNavigationBarHidden(false, animated: true)
        title = client.directory.device(for: deviceId)?.displayName ?? "Mac 控制"
        buildUI()
        syncState()
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        syncState()
        syncLiveStatusSilently()
    }

    private func syncLiveStatusSilently() {
        let req = ControlCommandRequest(deviceId: deviceId, command: "status")
        Task { [weak self] in
            guard let self else { return }
            let result = await self.client.execute(req)
            await MainActor.run {
                guard case let .success(output) = result, output.response.ok, let data = output.response.data else {
                    return
                }
                self.client.directory.update(deviceId: self.deviceId) { record in
                    record.isOnline = true
                    record.activeRoute = output.route.channel
                    record.latencyMs = output.route.latencyMs
                    if let lid = data["lid_guard_active"] {
                        record.lidCloseGuardEnabled = (lid == "true")
                    }
                    if let sentry = data["sentry_state"] {
                        record.sentryArmed = (sentry == "running" || sentry == "warning")
                    }
                    if let rawTheme = data["shield_theme"], let theme = ShieldMaterialTheme(rawValue: rawTheme) {
                        record.shieldTheme = theme
                    }
                    if let mode = data["away_mode"], let parsed = ProtectionVisualMode(rawValue: mode) {
                        record.protectionMode = parsed
                    }
                }
                self.syncState()
            }
        }
    }

    private func buildUI() {
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.delaysContentTouches = false
        scroll.keyboardDismissMode = .interactive
        scroll.showsVerticalScrollIndicator = false
        view.addSubview(scroll)

        stackView.axis = .vertical
        stackView.spacing = 16
        stackView.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stackView)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stackView.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stackView.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 20),
            stackView.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -20),
            stackView.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -32),
        ])

        statusBannerLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        statusBannerLabel.textColor = GalleryPalette.inkSecondary
        statusBannerLabel.numberOfLines = 0
        statusBannerLabel.isHidden = true
        stackView.addArrangedSubview(statusBannerLabel)

        let formFactor = client.directory.device(for: deviceId)?.formFactor ?? .macBookPro
        let isDesktop = (formFactor == .macStudio || formFactor == .macMini)
        stackView.addArrangedSubview(
            makeToggleRow(
                title: isDesktop ? "熄屏防休眠" : "防合盖休眠",
                subtitle: isDesktop ? "熄屏后持续保持系统与远端服务活跃" : "通过 SleepHold 保持合盖运行构建与测试",
                control: lidGuardSwitch
            )
        )
        stackView.addArrangedSubview(
            makeToggleRow(
                title: "异常离席守护",
                subtitle: "监测电源/异动触发警戒并同步推送 Bark 通知",
                control: sentrySwitch
            )
        )

        stackView.addArrangedSubview(makeSectionHeader("Privacy Shield 物理光学材质"))
        stackView.addArrangedSubview(shieldThemeSegment)

        stackView.addArrangedSubview(makeSectionHeader("显示与 Headless Test"))

        let displayRow = UIStackView(arrangedSubviews: [
            makeActionButton(title: "唤醒屏幕", symbol: "sun.max") { [weak self] in
                self?.triggerCommand("wake")
            },
            makeActionButton(title: "熄灭屏幕", symbol: "moon.zzz") { [weak self] in
                self?.triggerCommand("sleep_displays")
            },
        ])
        displayRow.axis = .horizontal
        displayRow.distribution = .fillEqually
        displayRow.spacing = 12
        stackView.addArrangedSubview(displayRow)

        let testRow = UIStackView(arrangedSubviews: [
            makeActionButton(title: "swiftpm 测试", symbol: "terminal") { [weak self] in
                self?.startHeadlessTest(profile: "swiftpm")
            },
            makeActionButton(title: "xcodebuild", symbol: "hammer") { [weak self] in
                self?.startHeadlessTest(profile: "xcodebuild")
            },
        ])
        testRow.axis = .horizontal
        testRow.distribution = .fillEqually
        testRow.spacing = 12
        stackView.addArrangedSubview(testRow)

        stackView.addArrangedSubview(makeLiveLogEntryCard())

        stackView.addArrangedSubview(slideToLockView)

        if pairingManager != nil {
            var revokeConfig = UIButton.Configuration.filled()
            var attr = AttributedString("撤销此 Mac 授权")
            attr.font = .systemFont(ofSize: 14, weight: .semibold)
            revokeConfig.attributedTitle = attr
            revokeConfig.baseForegroundColor = GalleryPalette.crimson
            revokeConfig.baseBackgroundColor = GalleryPalette.crimson.withAlphaComponent(0.10)
            revokeConfig.cornerStyle = .large
            let revokeButton = UIButton(configuration: revokeConfig, primaryAction: UIAction { [weak self] _ in
                self?.confirmRevokeDevice()
            })
            revokeButton.heightAnchor.constraint(equalToConstant: 48).isActive = true
            GalleryStyle.attachTactileFeedback(to: revokeButton, pressedScale: 0.96)
            stackView.addArrangedSubview(revokeButton)
        }

        lidGuardSwitch.onValueChanged = { [weak self] on in
            self?.lidGuardChanged(on: on)
        }
        sentrySwitch.onValueChanged = { [weak self] on in
            self?.sentryChanged(on: on)
        }
        shieldThemeSegment.onSelectionChanged = { [weak self] index in
            self?.themeChanged(index)
        }
        slideToLockView.onConfirmed = { [weak self] in
            self?.triggerCommand("lock", isHighRisk: true)
        }
    }

    private func makeLiveLogEntryCard() -> UIView {
        let card = UIControl()
        GalleryStyle.applyCardElevation(card, cornerRadius: 20)

        let icon = UIImageView(
            image: UIImage(systemName: "doc.text.magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        )
        icon.tintColor = GalleryPalette.jadeMid
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 24).isActive = true

        let titleLbl = UILabel()
        titleLbl.text = "查看实时测试日志"
        titleLbl.font = .systemFont(ofSize: 14.5, weight: .semibold)
        titleLbl.textColor = GalleryPalette.inkPrimary

        let subLbl = UILabel()
        subLbl.text = "增量追踪 swiftpm / xcodebuild 构建输出"
        subLbl.font = .systemFont(ofSize: 12)
        subLbl.textColor = GalleryPalette.inkSecondary

        let textCol = UIStackView(arrangedSubviews: [titleLbl, subLbl])
        textCol.axis = .vertical
        textCol.spacing = 2

        let chevron = UIImageView(
            image: UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        )
        chevron.tintColor = GalleryPalette.inkSecondary

        let row = UIStackView(arrangedSubviews: [icon, textCol, UIView(), chevron])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 15),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -15),
        ])

        GalleryStyle.attachTactileFeedback(to: card, pressedScale: 0.97)
        card.addAction(UIAction { [weak self] _ in
            self?.presentLiveLogs(sessionId: self?.client.directory.device(for: self?.deviceId ?? "")?.activeTestSessionId)
        }, for: .touchUpInside)
        return card
    }

    private func makeSectionHeader(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = GalleryPalette.inkSecondary
        return label
    }

    private func makeToggleRow(title: String, subtitle: String, control: CicadaFluidToggleView) -> UIView {
        let card = UIView()
        GalleryStyle.applyCardElevation(card, cornerRadius: 22)

        let titleLbl = UILabel()
        titleLbl.text = title
        titleLbl.font = .systemFont(ofSize: 15.5, weight: .semibold)
        titleLbl.textColor = GalleryPalette.inkPrimary

        let subLbl = UILabel()
        subLbl.text = subtitle
        subLbl.font = .systemFont(ofSize: 12.5)
        subLbl.textColor = GalleryPalette.inkSecondary
        subLbl.numberOfLines = 0

        let textCol = UIStackView(arrangedSubviews: [titleLbl, subLbl])
        textCol.axis = .vertical
        textCol.spacing = 3

        let row = UIStackView(arrangedSubviews: [textCol, control])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
        ])
        return card
    }

    private func makeActionButton(title: String, symbol: String, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.filled()
        var attr = AttributedString(title)
        attr.font = .systemFont(ofSize: 13.5, weight: .semibold)
        config.attributedTitle = attr
        config.titleLineBreakMode = .byTruncatingTail
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold))
        config.imagePadding = 7
        config.cornerStyle = .large
        config.baseBackgroundColor = GalleryPalette.elevatedCard
        config.baseForegroundColor = GalleryPalette.inkPrimary

        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            self?.haptic.impactOccurred()
            action()
        })
        button.heightAnchor.constraint(equalToConstant: 52).isActive = true
        button.layer.cornerRadius = 18
        button.layer.cornerCurve = .continuous
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOpacity = 0.055
        button.layer.shadowRadius = 12
        button.layer.shadowOffset = CGSize(width: 0, height: 5)
        GalleryStyle.attachTactileFeedback(to: button, pressedScale: 0.96)
        return button
    }

    private func syncState() {
        guard let device = client.directory.device(for: deviceId) else { return }
        lidGuardSwitch.setOn(device.lidCloseGuardEnabled, animated: false)
        sentrySwitch.setOn(device.sentryArmed, animated: false)
        let idx = ShieldMaterialTheme.allCases.firstIndex(of: device.shieldTheme) ?? 0
        shieldThemeSegment.setSelectedIndex(idx, animated: false)
    }

    private func lidGuardChanged(on: Bool) {
        client.directory.update(deviceId: deviceId) { $0.lidCloseGuardEnabled = on }
        triggerCommand(
            on ? "work_session_start" : "work_session_stop",
            params: on ? [:] : ["disable_privacy_shield": "false"]
        ) { [weak self] in
            guard let self else { return }
            self.client.directory.update(deviceId: self.deviceId) { $0.lidCloseGuardEnabled = !on }
            self.lidGuardSwitch.setOn(!on, animated: true)
        }
    }

    private func sentryChanged(on: Bool) {
        client.directory.update(deviceId: deviceId) { $0.sentryArmed = on }
        triggerCommand(on ? "sentry_start" : "sentry_stop", isHighRisk: !on) { [weak self] in
            guard let self else { return }
            self.client.directory.update(deviceId: self.deviceId) { $0.sentryArmed = !on }
            self.sentrySwitch.setOn(!on, animated: true)
        }
    }

    private func themeChanged(_ index: Int) {
        let themes = ShieldMaterialTheme.allCases
        guard index >= 0, index < themes.count else { return }
        let previous = client.directory.device(for: deviceId)?.shieldTheme ?? .sheerSilk
        let theme = themes[index]
        client.directory.update(deviceId: deviceId) { $0.shieldTheme = theme }
        triggerCommand("privacy_shield_enable", params: ["theme": theme.rawValue]) { [weak self] in
            guard let self else { return }
            self.client.directory.update(deviceId: self.deviceId) { $0.shieldTheme = previous }
            let prevIdx = themes.firstIndex(of: previous) ?? 0
            self.shieldThemeSegment.setSelectedIndex(prevIdx, animated: true)
        }
    }

    private func presentLiveLogs(sessionId: String?) {
        let logSheet = LiveLogSheetViewController(client: client, testSessionId: sessionId)
        let nav = UINavigationController(rootViewController: logSheet)
        nav.modalPresentationStyle = .pageSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 30
        }
        present(nav, animated: true)
    }

    private func startHeadlessTest(profile: String) {
        let req = ControlCommandRequest(deviceId: deviceId, command: "test_run_start", params: ["profile": profile])
        showBanner("正在启动 \(profile) 测试...", isError: false)
        Task { [weak self] in
            guard let self else { return }
            let res = await self.client.execute(req)
            await MainActor.run {
                switch res {
                case let .success(output):
                    if output.response.ok, let sessionId = output.response.data?["test_session_id"] {
                        self.showBanner("测试已启动：\(sessionId)", isError: false)
                        self.presentLiveLogs(sessionId: sessionId)
                    } else {
                        self.showBanner(output.response.error ?? output.response.message ?? "测试启动失败", isError: true)
                    }
                case let .failure(error):
                    self.showBanner("无法启动测试：\(error.localizedChineseDescription)", isError: true)
                }
            }
        }
    }

    private func confirmRevokeDevice() {
        let name = client.directory.device(for: deviceId)?.displayName ?? deviceId
        let alert = UIAlertController(
            title: "撤销 \(name) 授权？",
            message: "将清除本地 Keychain 凭证并从工作台移除该设备，后续如需控制需重新扫码配对。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "撤销", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.client.routeSelector.invalidateStickyRoute(deviceId: self.deviceId)
            try? self.pairingManager?.revokeDevice(deviceId: self.deviceId)
            self.navigationController?.popViewController(animated: true)
        })
        present(alert, animated: true)
    }

    private func triggerCommand(
        _ command: String,
        params: [String: String] = [:],
        isHighRisk: Bool = false,
        rollback: (() -> Void)? = nil
    ) {
        let req = ControlCommandRequest(deviceId: deviceId, command: command, params: params)
        Task { [weak self] in
            guard let self else { return }
            let result = await self.client.execute(req, isHighRisk: isHighRisk)
            await MainActor.run {
                switch result {
                case let .success(output):
                    if output.response.ok {
                        self.showBanner(output.response.message ?? "指令已执行", isError: false)
                    } else {
                        rollback?()
                        self.showBanner(output.response.error ?? output.response.message ?? "指令被拒绝", isError: true)
                    }
                case let .failure(error):
                    rollback?()
                    self.showBanner("指令失败：\(error.localizedChineseDescription)", isError: true)
                }
            }
        }
    }

    private func showBanner(_ text: String, isError: Bool) {
        statusBannerLabel.text = text
        statusBannerLabel.textColor = isError ? GalleryPalette.crimson : GalleryPalette.jadeMid
        statusBannerLabel.isHidden = false
    }
}

// MARK: - 局域网发现雷达与 6 位数字码配对 Sheet

public final class PairingRadarSheetViewController: UIViewController {
    private let pairingManager: PairingManager
    private let pairingClient: LocalHTTPPairingClient
    private let prefilledURI: String?
    private let onPaired: () -> Void

    private var selectedDiscoveredDevice: BonjourDiscoveredDevice?
    private let otpCard = UIView()
    private let otpTargetLabel = UILabel()
    private let otpField = UITextField()
    private let advancedContainer = UIStackView()
    private let uriField = UITextField()
    private let statusLabel = UILabel()
    private let discoveredStack = UIStackView()
    private var browser: BonjourDeviceBrowser?

    public init(
        pairingManager: PairingManager,
        pairingClient: LocalHTTPPairingClient = LocalHTTPPairingClient(),
        prefilledURI: String? = nil,
        onPaired: @escaping () -> Void
    ) {
        self.pairingManager = pairingManager
        self.pairingClient = pairingClient
        self.prefilledURI = prefilledURI
        self.onPaired = onPaired
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = GalleryPalette.canvas
        title = "添加并配对 Mac"

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.delaysContentTouches = false
        scroll.keyboardDismissMode = .interactive
        scroll.showsVerticalScrollIndicator = false
        view.addSubview(scroll)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        let note = UILabel()
        note.numberOfLines = 0
        note.font = .systemFont(ofSize: 13)
        note.textColor = GalleryPalette.inkSecondary
        note.text = "自动发现附近局域网 Mac，绝不自动信任。可直接扫描 Mac 二维码，或点选下方已发现设备并输入 6 位一次性配对码。"
        stack.addArrangedSubview(note)

        let scanBtn = GalleryStyle.makePrimaryJadeButton(title: "扫描 Mac 配对二维码", symbol: "qrcode.viewfinder", height: 52) { [weak self] in
            self?.presentQRScanner()
        }
        stack.addArrangedSubview(scanBtn)

        buildOTPCard()
        otpCard.isHidden = true
        stack.addArrangedSubview(otpCard)

        statusLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        statusLabel.textColor = GalleryPalette.inkSecondary
        statusLabel.numberOfLines = 0
        stack.addArrangedSubview(statusLabel)

        discoveredStack.axis = .vertical
        discoveredStack.spacing = 10
        stack.addArrangedSubview(discoveredStack)
        reloadDiscoveredList()

        var toggleAdvConfig = UIButton.Configuration.plain()
        var advTitle = AttributedString("手动粘贴配对链接")
        advTitle.font = .systemFont(ofSize: 12.5, weight: .semibold)
        toggleAdvConfig.attributedTitle = advTitle
        toggleAdvConfig.baseForegroundColor = GalleryPalette.inkSecondary
        let toggleAdvBtn = UIButton(configuration: toggleAdvConfig, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            UIView.animate(withDuration: 0.22) {
                self.advancedContainer.isHidden.toggle()
            }
        })
        GalleryStyle.attachTactileFeedback(to: toggleAdvBtn, pressedScale: 0.96)
        stack.addArrangedSubview(toggleAdvBtn)

        advancedContainer.axis = .vertical
        advancedContainer.spacing = 10
        advancedContainer.isHidden = (prefilledURI == nil)

        uriField.placeholder = "cicada://pair?..."
        uriField.text = prefilledURI
        uriField.borderStyle = .none
        uriField.backgroundColor = GalleryPalette.elevatedCard
        uriField.layer.cornerRadius = 14
        uriField.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        uriField.autocapitalizationType = .none
        uriField.autocorrectionType = .no
        uriField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1))
        uriField.leftViewMode = .always
        uriField.heightAnchor.constraint(equalToConstant: 44).isActive = true
        advancedContainer.addArrangedSubview(uriField)

        var btnConfig = UIButton.Configuration.filled()
        var pairTitle = AttributedString("发起配对请求")
        pairTitle.font = .systemFont(ofSize: 14, weight: .semibold)
        btnConfig.attributedTitle = pairTitle
        btnConfig.cornerStyle = .large
        btnConfig.baseBackgroundColor = GalleryPalette.elevatedCard
        btnConfig.baseForegroundColor = GalleryPalette.inkPrimary
        let pairBtn = UIButton(configuration: btnConfig, primaryAction: UIAction { [weak self] _ in
            self?.submitPairingURI()
        })
        pairBtn.heightAnchor.constraint(equalToConstant: 46).isActive = true
        GalleryStyle.attachTactileFeedback(to: pairBtn, pressedScale: 0.96)
        advancedContainer.addArrangedSubview(pairBtn)
        stack.addArrangedSubview(advancedContainer)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),

            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -28),
        ])

        let liveBrowser = BonjourDeviceBrowser(pairingManager: pairingManager) { [weak self] _ in
            DispatchQueue.main.async {
                self?.reloadDiscoveredList()
            }
        }
        browser = liveBrowser
        liveBrowser.start()
    }

    private func buildOTPCard() {
        GalleryStyle.applyCardElevation(otpCard, cornerRadius: 22, emphasized: true)

        otpTargetLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        otpTargetLabel.textColor = GalleryPalette.inkPrimary
        otpTargetLabel.numberOfLines = 0

        otpField.placeholder = "输入 6 位配对码"
        otpField.keyboardType = .numberPad
        otpField.textAlignment = .center
        otpField.font = .monospacedDigitSystemFont(ofSize: 24, weight: .bold)
        otpField.textColor = GalleryPalette.inkPrimary
        otpField.backgroundColor = GalleryPalette.recessedTrack
        otpField.layer.cornerRadius = 14
        otpField.layer.cornerCurve = .continuous
        otpField.heightAnchor.constraint(equalToConstant: 52).isActive = true

        let submitBtn = GalleryStyle.makePrimaryJadeButton(title: "发送配对码并等待 Mac 确认", height: 46) { [weak self] in
            self?.submitOTPForSelectedDevice()
        }

        let vbox = UIStackView(arrangedSubviews: [otpTargetLabel, otpField, submitBtn])
        vbox.axis = .vertical
        vbox.spacing = 12
        vbox.translatesAutoresizingMaskIntoConstraints = false
        otpCard.addSubview(vbox)

        NSLayoutConstraint.activate([
            vbox.topAnchor.constraint(equalTo: otpCard.topAnchor, constant: 16),
            vbox.leadingAnchor.constraint(equalTo: otpCard.leadingAnchor, constant: 16),
            vbox.trailingAnchor.constraint(equalTo: otpCard.trailingAnchor, constant: -16),
            vbox.bottomAnchor.constraint(equalTo: otpCard.bottomAnchor, constant: -16),
        ])
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        browser?.stop()
    }

    private func reloadDiscoveredList() {
        discoveredStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let discovered = pairingManager.discoveredDevices
        guard !discovered.isEmpty else { return }

        let sectionTitle = UILabel()
        sectionTitle.text = "附近局域网 Mac（点选输入 6 位码）"
        sectionTitle.font = .systemFont(ofSize: 12.5, weight: .semibold)
        sectionTitle.textColor = GalleryPalette.inkSecondary
        discoveredStack.addArrangedSubview(sectionTitle)

        for item in discovered {
            let card = UIControl()
            let isSelected = selectedDiscoveredDevice?.deviceId == item.deviceId
            GalleryStyle.applyCardElevation(card, cornerRadius: 18, emphasized: isSelected)

            let nameLbl = UILabel()
            nameLbl.text = item.displayName
            nameLbl.font = .systemFont(ofSize: 15, weight: .semibold)
            nameLbl.textColor = GalleryPalette.inkPrimary

            let authorized = pairingManager.isAuthorized(deviceId: item.deviceId)
            let subLbl = UILabel()
            subLbl.text = "局域网直连 · \(item.lanEndpoint.host ?? "LAN")"
            subLbl.font = .systemFont(ofSize: 12, weight: .medium)
            subLbl.textColor = GalleryPalette.inkSecondary

            let badge = UILabel()
            badge.text = authorized ? "已授权" : "待配对"
            badge.font = .systemFont(ofSize: 11.5, weight: .semibold)
            badge.textColor = authorized ? GalleryPalette.jadeMid : GalleryPalette.inkSecondary

            let leftCol = UIStackView(arrangedSubviews: [nameLbl, subLbl])
            leftCol.axis = .vertical
            leftCol.spacing = 3

            let row = UIStackView(arrangedSubviews: [leftCol, UIView(), badge])
            row.axis = .horizontal
            row.alignment = .center
            row.isUserInteractionEnabled = false
            row.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(row)
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
                row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
                row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
                row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
            ])

            GalleryStyle.attachTactileFeedback(to: card, pressedScale: 0.97)
            card.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.selectedDiscoveredDevice = item
                self.otpTargetLabel.text = "配对「\(item.displayName)」\n请输入 Mac 屏幕上的 6 位一次性短码"
                self.otpField.text = ""
                UIView.animate(withDuration: 0.24) {
                    self.otpCard.isHidden = false
                }
                self.otpField.becomeFirstResponder()
                self.reloadDiscoveredList()
            }, for: .touchUpInside)

            discoveredStack.addArrangedSubview(card)
        }
    }

    private func submitOTPForSelectedDevice() {
        guard let item = selectedDiscoveredDevice else { return }
        let digits = (otpField.text ?? "").filter(\.isNumber)
        guard digits.count == 6 else {
            statusLabel.text = "请输入完整的 6 位数字配对码"
            statusLabel.textColor = GalleryPalette.crimson
            return
        }
        otpField.resignFirstResponder()
        let pass = PairingPassPayload(
            deviceId: item.deviceId,
            displayName: item.displayName,
            formFactor: .macBookPro,
            publicKeyFingerprint: item.publicKeyFingerprint,
            pairingCode: digits,
            lanEndpoint: item.lanEndpoint
        )
        executePairing(pass: pass, fallbackEndpoint: item.lanEndpoint)
    }

    private func presentQRScanner() {
        let scanner = QRScannerViewController { [weak self] scannedURI in
            guard let self else { return }
            self.uriField.text = scannedURI
            self.submitPairingURI()
        }
        let nav = UINavigationController(rootViewController: scanner)
        nav.modalPresentationStyle = .fullScreen
        present(nav, animated: true)
    }

    private func submitPairingURI() {
        guard let text = uriField.text?.trimmingCharacters(in: .whitespacesAndNewlines),
              let pass = PairingPassPayload.parse(uri: text)
        else {
            statusLabel.text = "无效的配对链接"
            statusLabel.textColor = GalleryPalette.crimson
            return
        }
        let discoveredEndpoint = pairingManager.discoveredDevices.first(where: { $0.deviceId == pass.deviceId })?.lanEndpoint
        executePairing(pass: pass, fallbackEndpoint: discoveredEndpoint)
    }

    private func executePairing(pass: PairingPassPayload, fallbackEndpoint: URL?) {
        statusLabel.text = "已提交至 \(pass.displayName)（配对码 \(pass.pairingCode)），等待 Mac 本机点击「确认授权」..."
        statusLabel.textColor = GalleryPalette.inkPrimary

        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.pairingManager.completePairing(pass: pass) { payload in
                await self.pairingClient.confirm(pass: payload, fallbackEndpoint: fallbackEndpoint)
            }
            switch result {
            case let .success(record):
                self.statusLabel.text = "已完成安全配对：\(record.displayName)"
                self.statusLabel.textColor = GalleryPalette.jadeMid
                self.otpCard.isHidden = true
                self.reloadDiscoveredList()
                self.onPaired()
            case let .failure(error):
                self.statusLabel.text = "配对未完成：\(error.localizedChineseDescription)"
                self.statusLabel.textColor = GalleryPalette.crimson
            }
        }
    }
}

// MARK: - 连接状态与外网转发配置 Sheet

public final class RouteSheetViewController: UIViewController, UITextFieldDelegate {
    private let client: CicadaControlClient
    private let onUpdated: (() -> Void)?
    private let scrollView = UIScrollView()
    private let channelsStack = UIStackView()
    private let relayField = UITextField()
    private let probeStatusLabel = UILabel()
    private var relayCardView: UIView?
    private var keyboardWillChangeObserver: NSObjectProtocol?
    private var keyboardWillHideObserver: NSObjectProtocol?

    public init(client: CicadaControlClient, onUpdated: (() -> Void)? = nil) {
        self.client = client
        self.onUpdated = onUpdated
        super.init(nibName: nil, bundle: nil)
    }

    deinit {
        if let keyboardWillChangeObserver {
            NotificationCenter.default.removeObserver(keyboardWillChangeObserver)
        }
        if let keyboardWillHideObserver {
            NotificationCenter.default.removeObserver(keyboardWillHideObserver)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = GalleryPalette.canvas
        title = "连接通道与远程转发"

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.keyboardDismissMode = .interactive
        view.addSubview(scrollView)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)

        let policy = UILabel()
        policy.numberOfLines = 0
        policy.font = .systemFont(ofSize: 13)
        policy.textColor = GalleryPalette.inkSecondary
        policy.text = "优先使用局域网直连，离开同网后自动切换至 VPN 或自建转发通道，全程端到端身份校验。"
        stack.addArrangedSubview(policy)

        channelsStack.axis = .vertical
        channelsStack.spacing = 10
        stack.addArrangedSubview(channelsStack)

        let reprobeBtn = GalleryStyle.makePrimaryJadeButton(title: "重新检测连接状态", symbol: "arrow.clockwise", height: 48) { [weak self] in
            self?.reprobeActiveDevice()
        }
        stack.addArrangedSubview(reprobeBtn)

        probeStatusLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        probeStatusLabel.textColor = GalleryPalette.inkSecondary
        probeStatusLabel.numberOfLines = 0
        stack.addArrangedSubview(probeStatusLabel)

        if let active = client.directory.activeDevice {
            let relayCard = UIView()
            GalleryStyle.applyCardElevation(relayCard, cornerRadius: 20)

            let titleLbl = UILabel()
            titleLbl.text = "外网自建 Relay 地址（离开局域网自动切换）"
            titleLbl.font = .systemFont(ofSize: 13, weight: .semibold)
            titleLbl.textColor = GalleryPalette.inkPrimary

            relayField.placeholder = "https://your-relay.workers.dev"
            relayField.text = active.relayEndpoint?.absoluteString
            relayField.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
            relayField.backgroundColor = GalleryPalette.recessedTrack
            relayField.layer.cornerRadius = 12
            relayField.autocapitalizationType = .none
            relayField.autocorrectionType = .no
            relayField.keyboardType = .URL
            relayField.returnKeyType = .done
            relayField.clearButtonMode = .whileEditing
            relayField.delegate = self
            relayField.inputAccessoryView = makeKeyboardAccessoryBar()
            relayField.addTarget(self, action: #selector(relayFieldDidBeginEditing), for: .editingDidBegin)
            relayField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1))
            relayField.leftViewMode = .always
            relayField.heightAnchor.constraint(equalToConstant: 42).isActive = true

            let saveBtn = GalleryStyle.makePrimaryJadeButton(title: "保存 Relay 地址", height: 44) { [weak self] in
                self?.saveRelayEndpoint()
            }

            let cardStack = UIStackView(arrangedSubviews: [titleLbl, relayField, saveBtn])
            cardStack.axis = .vertical
            cardStack.spacing = 10
            cardStack.translatesAutoresizingMaskIntoConstraints = false
            relayCard.addSubview(cardStack)
            NSLayoutConstraint.activate([
                cardStack.topAnchor.constraint(equalTo: relayCard.topAnchor, constant: 16),
                cardStack.leadingAnchor.constraint(equalTo: relayCard.leadingAnchor, constant: 16),
                cardStack.trailingAnchor.constraint(equalTo: relayCard.trailingAnchor, constant: -16),
                cardStack.bottomAnchor.constraint(equalTo: relayCard.bottomAnchor, constant: -16),
            ])
            relayCardView = relayCard
            stack.addArrangedSubview(relayCard)
        }

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -28),
        ])

        let dismissTap = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))
        dismissTap.cancelsTouchesInView = false
        scrollView.addGestureRecognizer(dismissTap)

        keyboardWillChangeObserver = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillChangeFrameNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            self?.handleKeyboardFrameChange(note)
        }
        keyboardWillHideObserver = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillHideNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.resetKeyboardInset()
        }

        renderChannels()
    }

    private func makeKeyboardAccessoryBar() -> UIToolbar {
        let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: UIScreen.main.bounds.width, height: 44))
        let dismissItem = UIBarButtonItem(title: "收起键盘", style: .plain, target: self, action: #selector(dismissKeyboard))
        let flex = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
        let saveStyle: UIBarButtonItem.Style
        if #available(iOS 26.0, *) {
            saveStyle = .prominent
        } else {
            saveStyle = .done
        }
        let saveItem = UIBarButtonItem(title: "保存 Relay 地址", style: saveStyle, target: self, action: #selector(saveRelayFromKeyboard))
        saveItem.tintColor = GalleryPalette.jadeMid
        bar.items = [dismissItem, flex, saveItem]
        bar.sizeToFit()
        return bar
    }

    @objc private func saveRelayFromKeyboard() {
        saveRelayEndpoint()
    }

    @objc private func dismissKeyboard() {
        view.endEditing(true)
    }

    @objc private func relayFieldDidBeginEditing() {
        if let sheet = navigationController?.sheetPresentationController {
            sheet.animateChanges {
                sheet.selectedDetentIdentifier = .large
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.scrollToBottom(animated: true)
        }
    }

    private func handleKeyboardFrameChange(_ notification: Notification) {
        guard let endFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let localEnd = view.convert(endFrame, from: nil)
        let overlap = max(0, view.bounds.maxY - localEnd.minY)
        let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? TimeInterval) ?? 0.25

        UIView.animate(withDuration: duration) {
            self.scrollView.contentInset.bottom = overlap + 20
            self.scrollView.verticalScrollIndicatorInsets.bottom = overlap
            if overlap > 0 {
                self.scrollToBottom(animated: false)
            }
        }
    }

    private func resetKeyboardInset() {
        UIView.animate(withDuration: 0.25) {
            self.scrollView.contentInset.bottom = 0
            self.scrollView.verticalScrollIndicatorInsets.bottom = 0
        }
    }

    private func scrollToBottom(animated: Bool) {
        scrollView.layoutIfNeeded()
        let contentHeight = scrollView.contentSize.height + scrollView.contentInset.bottom
        let visibleHeight = scrollView.bounds.height - scrollView.adjustedContentInset.top
        let targetY = max(-scrollView.adjustedContentInset.top, contentHeight - visibleHeight)
        scrollView.setContentOffset(CGPoint(x: 0, y: targetY), animated: animated)
    }

    public func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        saveRelayEndpoint()
        return true
    }

    private func renderChannels() {
        channelsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let device = client.directory.activeDevice else {
            let empty = UILabel()
            empty.text = "尚未配对 Mac，配对后将自动展示可用通道状态。"
            empty.font = .systemFont(ofSize: 13)
            empty.textColor = GalleryPalette.inkSecondary
            empty.numberOfLines = 0
            channelsStack.addArrangedSubview(empty)
            return
        }

        let channels: [(title: String, endpoint: String, active: Bool, rtt: String)] = [
            ("LAN 局域网直连", device.lanEndpoint?.host ?? "未发现", device.activeRoute == .lan && device.isOnline, device.activeRoute == .lan ? (device.latencyMs.map { "\($0)ms" } ?? "在线") : "待命"),
            ("VPN 内网隧道", device.vpnEndpoint?.host ?? "未配置", device.activeRoute == .vpn && device.isOnline, device.activeRoute == .vpn ? (device.latencyMs.map { "\($0)ms" } ?? "在线") : "待命"),
            ("自建 Relay 中继", device.relayEndpoint?.host ?? "未配置", device.activeRoute == .relay && device.isOnline, device.activeRoute == .relay ? (device.latencyMs.map { "\($0)ms" } ?? "在线") : "待命"),
        ]

        for ch in channels {
            let card = UIView()
            GalleryStyle.applyCardElevation(card, cornerRadius: 18, emphasized: ch.active)

            let titleLbl = UILabel()
            titleLbl.text = ch.title
            titleLbl.font = .systemFont(ofSize: 14.5, weight: .semibold)
            titleLbl.textColor = GalleryPalette.inkPrimary

            let epLbl = UILabel()
            epLbl.text = ch.endpoint
            epLbl.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
            epLbl.textColor = GalleryPalette.inkSecondary
            epLbl.lineBreakMode = .byTruncatingMiddle

            let badge = UILabel()
            badge.text = ch.active ? "● \(ch.rtt)" : ch.rtt
            badge.font = .monospacedSystemFont(ofSize: 12, weight: .semibold)
            badge.textColor = ch.active ? GalleryPalette.jadeMid : GalleryPalette.inkSecondary

            let col = UIStackView(arrangedSubviews: [titleLbl, epLbl])
            col.axis = .vertical
            col.spacing = 3

            let row = UIStackView(arrangedSubviews: [col, UIView(), badge])
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = 10
            row.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(row)
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
                row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
                row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
                row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
            ])
            channelsStack.addArrangedSubview(card)
        }

        let trustLabel = UILabel()
        trustLabel.text = "已通过本机端到端身份校验，仅响应已授权 Mac"
        trustLabel.font = .systemFont(ofSize: 12, weight: .medium)
        trustLabel.textColor = GalleryPalette.jadeMid
        channelsStack.addArrangedSubview(trustLabel)
    }

    private func reprobeActiveDevice() {
        guard let device = client.directory.activeDevice else { return }
        probeStatusLabel.text = "正在检测连接状态..."
        probeStatusLabel.textColor = GalleryPalette.inkSecondary
        Task { [weak self] in
            guard let self else { return }
            let res = await self.client.execute(ControlCommandRequest(deviceId: device.deviceId, command: "status"))
            await MainActor.run {
                switch res {
                case let .success(output):
                    self.probeStatusLabel.text = "连接正常：\(output.route.channel.label) · \(output.route.latencyMs)ms"
                    self.probeStatusLabel.textColor = GalleryPalette.jadeMid
                case let .failure(err):
                    self.probeStatusLabel.text = "连接检测失败：\(err.localizedChineseDescription)"
                    self.probeStatusLabel.textColor = GalleryPalette.crimson
                }
                self.renderChannels()
                self.onUpdated?()
            }
        }
    }

    private func saveRelayEndpoint() {
        guard let device = client.directory.activeDevice else { return }
        let raw = (relayField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            client.directory.update(deviceId: device.deviceId) { $0.relayEndpoint = nil }
            client.routeSelector.invalidateStickyRoute(deviceId: device.deviceId)
            probeStatusLabel.text = "已清除自建 Relay 地址"
            probeStatusLabel.textColor = GalleryPalette.inkSecondary
        } else if let url = URL(string: raw), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
            client.directory.update(deviceId: device.deviceId) { $0.relayEndpoint = url }
            client.routeSelector.invalidateStickyRoute(deviceId: device.deviceId)
            probeStatusLabel.text = "已保存自建 Relay 地址：\(url.absoluteString)"
            probeStatusLabel.textColor = GalleryPalette.jadeMid
        } else {
            probeStatusLabel.text = "请输入合法的 https:// Relay 地址"
            probeStatusLabel.textColor = GalleryPalette.crimson
            return
        }
        relayField.resignFirstResponder()
        renderChannels()
        onUpdated?()
    }
}

// MARK: - Headless Test 实时增量日志 Sheet

public final class LiveLogSheetViewController: UIViewController {
    private let client: CicadaControlClient
    private var testSessionId: String?
    private let textView = UITextView()
    private let statusLabel = UILabel()
    private let actionButton = UIButton(type: .system)
    private var cursor = 0
    private var pollTask: Task<Void, Never>?

    public init(client: CicadaControlClient, testSessionId: String? = nil) {
        self.client = client
        self.testSessionId = testSessionId
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = GalleryPalette.canvas
        title = "Headless Test 实时日志"

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "复制",
            style: .plain,
            target: self,
            action: #selector(copyLogs)
        )

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .monospacedSystemFont(ofSize: 12, weight: .semibold)
        statusLabel.textColor = GalleryPalette.inkSecondary
        view.addSubview(statusLabel)

        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.isEditable = false
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.backgroundColor = GalleryPalette.elevatedCard
        textView.textColor = GalleryPalette.inkPrimary
        textView.layer.cornerRadius = 20
        textView.layer.cornerCurve = .continuous
        textView.layer.borderWidth = 1 / UIScreen.main.scale
        textView.layer.borderColor = GalleryPalette.hairline.cgColor
        textView.textContainerInset = UIEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        textView.text = "等待 Headless Test 会话输出（支持 swiftpm / xcodebuild 固定配置）...\n"
        view.addSubview(textView)

        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.addTarget(self, action: #selector(handlePrimaryAction), for: .touchUpInside)
        GalleryStyle.attachTactileFeedback(to: actionButton, pressedScale: 0.96, hapticStyle: .medium)
        view.addSubview(actionButton)

        NSLayoutConstraint.activate([
            statusLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),

            textView.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 10),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            textView.bottomAnchor.constraint(equalTo: actionButton.topAnchor, constant: -14),

            actionButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            actionButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            actionButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14),
            actionButton.heightAnchor.constraint(equalToConstant: 48),
        ])

        refreshActionButton()
        if testSessionId != nil {
            startPollingLogs()
        } else {
            attachLatestSessionIfPresent()
        }
    }

    private func attachLatestSessionIfPresent() {
        guard let deviceId = client.directory.activeDevice?.deviceId else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let res = await self.client.execute(ControlCommandRequest(deviceId: deviceId, command: "status"))
            guard case let .success(output) = res,
                  output.response.ok,
                  let sid = output.response.data?["active_test_session_id"],
                  !sid.isEmpty
            else {
                return
            }
            self.testSessionId = sid
            self.cursor = 0
            self.textView.text = ""
            self.refreshActionButton()
            self.startPollingLogs()
        }
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pollTask?.cancel()
        pollTask = nil
    }

    private func refreshActionButton() {
        var config = UIButton.Configuration.filled()
        config.cornerStyle = .large
        if let sid = testSessionId {
            statusLabel.text = "会话 \(sid) · 拉取中"
            var title = AttributedString("取消测试会话")
            title.font = .systemFont(ofSize: 14.5, weight: .semibold)
            config.attributedTitle = title
            config.baseForegroundColor = GalleryPalette.crimson
            config.baseBackgroundColor = GalleryPalette.crimson.withAlphaComponent(0.12)
        } else {
            statusLabel.text = "当前无运行中的测试会话"
            var title = AttributedString("立即运行 swiftpm 测试")
            title.font = .systemFont(ofSize: 14.5, weight: .semibold)
            config.attributedTitle = title
            config.image = UIImage(systemName: "play.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
            config.imagePadding = 8
            config.baseForegroundColor = .white
            config.baseBackgroundColor = GalleryPalette.jadeMid
        }
        actionButton.configuration = config
    }

    @objc private func copyLogs() {
        UIPasteboard.general.string = textView.text
        statusLabel.text = "已复制全部日志到剪贴板"
    }

    @objc private func handlePrimaryAction() {
        if testSessionId != nil {
            cancelActiveSession()
        } else {
            quickStartSwiftPM()
        }
    }

    private func quickStartSwiftPM() {
        guard let deviceId = client.directory.activeDevice?.deviceId else {
            statusLabel.text = "请先配对一台 Mac"
            return
        }
        statusLabel.text = "正在启动 swiftpm 测试..."
        Task { @MainActor [weak self] in
            guard let self else { return }
            let res = await self.client.execute(ControlCommandRequest(deviceId: deviceId, command: "test_run_start", params: ["profile": "swiftpm"]))
            switch res {
            case let .success(output):
                if output.response.ok, let sid = output.response.data?["test_session_id"] {
                    self.testSessionId = sid
                    self.cursor = 0
                    self.textView.text = ""
                    self.refreshActionButton()
                    self.startPollingLogs()
                } else {
                    self.statusLabel.text = output.response.error ?? output.response.message ?? "启动失败"
                }
            case let .failure(err):
                self.statusLabel.text = "启动失败：\(err.localizedChineseDescription)"
            }
        }
    }

    private func startPollingLogs() {
        guard let sessionId = testSessionId,
              let deviceId = client.directory.activeDevice?.deviceId
        else { return }

        pollTask?.cancel()
        pollTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                let req = ControlCommandRequest(
                    deviceId: deviceId,
                    command: "test_run_logs",
                    params: [
                        "test_session_id": sessionId,
                        "cursor": String(self.cursor),
                        "limit": "80",
                    ]
                )
                let res = await self.client.execute(req)
                switch res {
                case let .success(output):
                    if let next = output.response.data?["next_cursor"].flatMap(Int.init) {
                        self.cursor = next
                    }
                    if let chunk = output.response.data?["logs"], !chunk.isEmpty {
                        self.textView.text += chunk + "\n"
                        let bottom = NSRange(location: max(0, self.textView.text.count - 1), length: 1)
                        self.textView.scrollRangeToVisible(bottom)
                    }
                    let state = output.response.data?["state"] ?? "running"
                    self.statusLabel.text = "会话 \(sessionId) · \(state) · cursor \(self.cursor)"
                    if state == "passed" || state == "failed" || state == "cancelled" {
                        self.testSessionId = nil
                        self.refreshActionButton()
                        self.statusLabel.text = "会话 \(sessionId) · 已结束（\(state)）"
                        return
                    }
                case let .failure(error):
                    self.statusLabel.text = "拉取中断：\(error.localizedChineseDescription)"
                    return
                }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    private func cancelActiveSession() {
        guard let sessionId = testSessionId,
              let deviceId = client.directory.activeDevice?.deviceId
        else { return }
        statusLabel.text = "正在取消 · \(sessionId)..."
        Task { @MainActor [weak self] in
            guard let self else { return }
            let res = await self.client.execute(
                ControlCommandRequest(
                    deviceId: deviceId,
                    command: "test_run_cancel",
                    params: ["test_session_id": sessionId]
                )
            )
            switch res {
            case let .success(output):
                if output.response.ok {
                    self.statusLabel.text = output.response.message ?? "已发送取消指令 · \(sessionId)"
                } else {
                    self.statusLabel.text = output.response.error ?? output.response.message ?? "取消失败"
                }
            case let .failure(error):
                self.statusLabel.text = "取消失败：\(error.localizedChineseDescription)"
            }
        }
    }
}

/// iOS App 顶层导航入口（可直接作为 UIWindow.rootViewController）。
public final class CicadaIOSRootViewController: UINavigationController {
    private let workbench: WorkbenchViewController

    public init(client: CicadaControlClient, pairingManager: PairingManager) {
        let workbench = WorkbenchViewController(client: client, pairingManager: pairingManager)
        self.workbench = workbench
        super.init(rootViewController: workbench)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 处理通过系统相机或深链打开的 `cicada://pair?...` 配对链接。
    public func handlePairingDeepLink(_ url: URL) {
        guard url.scheme == "cicada", url.host == "pair" else { return }
        popToRootViewController(animated: false)
        if presentedViewController != nil {
            dismiss(animated: false) { [weak self] in
                self?.workbench.presentPairingSheet(prefilledURI: url.absoluteString)
            }
        } else {
            workbench.presentPairingSheet(prefilledURI: url.absoluteString)
        }
    }
}
#endif
