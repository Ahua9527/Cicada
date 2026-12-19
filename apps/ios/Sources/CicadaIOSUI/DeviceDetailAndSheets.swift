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
    private let statusBannerContainer = UIView()
    private let statusBannerDot = UIView()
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
        title = client.directory.device(for: deviceId)?.displayName ?? "电脑控制"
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
        stackView.spacing = GalleryMetrics.Spacing.s3
        stackView.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stackView)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stackView.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: GalleryMetrics.Spacing.s4),
            stackView.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: GalleryMetrics.screenMargin),
            stackView.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -GalleryMetrics.screenMargin),
            stackView.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -GalleryMetrics.Spacing.s8),
        ])

        statusBannerContainer.backgroundColor = GalleryPalette.recessedTrack
        statusBannerContainer.layer.cornerRadius = GalleryMetrics.Radius.sm
        statusBannerContainer.layer.cornerCurve = .continuous
        statusBannerContainer.isHidden = true

        statusBannerDot.layer.cornerRadius = 3.5
        statusBannerDot.translatesAutoresizingMaskIntoConstraints = false
        statusBannerDot.widthAnchor.constraint(equalToConstant: 7).isActive = true
        statusBannerDot.heightAnchor.constraint(equalToConstant: 7).isActive = true

        statusBannerLabel.font = GalleryTypography.caption
        statusBannerLabel.textColor = GalleryPalette.inkSecondary
        statusBannerLabel.numberOfLines = 0

        let bannerRow = UIStackView(arrangedSubviews: [statusBannerDot, statusBannerLabel])
        bannerRow.axis = .horizontal
        bannerRow.alignment = .center
        bannerRow.spacing = GalleryMetrics.Spacing.s2
        bannerRow.translatesAutoresizingMaskIntoConstraints = false
        statusBannerContainer.addSubview(bannerRow)
        NSLayoutConstraint.activate([
            bannerRow.topAnchor.constraint(equalTo: statusBannerContainer.topAnchor, constant: 10),
            bannerRow.leadingAnchor.constraint(equalTo: statusBannerContainer.leadingAnchor, constant: 14),
            bannerRow.trailingAnchor.constraint(equalTo: statusBannerContainer.trailingAnchor, constant: -14),
            bannerRow.bottomAnchor.constraint(equalTo: statusBannerContainer.bottomAnchor, constant: -10),
        ])
        stackView.addArrangedSubview(statusBannerContainer)

        let formFactor = client.directory.device(for: deviceId)?.formFactor ?? .macBookPro
        let isDesktop = (formFactor == .macStudio || formFactor == .macMini)
        let lidRow = makeToggleRow(
            title: isDesktop ? "防休眠" : "防合盖",
            subtitle: isDesktop ? "熄屏后继续运行任务，不断网" : "合盖后继续运行任务，不断网",
            control: lidGuardSwitch
        )
        let sentryRow = makeToggleRow(
            title: "离席守护",
            subtitle: "立即锁屏并监测合盖、断电与断网异常",
            control: sentrySwitch
        )
        stackView.addArrangedSubview(lidRow)
        stackView.addArrangedSubview(sentryRow)
        stackView.setCustomSpacing(GalleryMetrics.Spacing.s6, after: sentryRow)

        let shieldHeader = makeSectionHeader("幕帘材质")
        stackView.addArrangedSubview(shieldHeader)
        stackView.setCustomSpacing(GalleryMetrics.Spacing.s2, after: shieldHeader)
        stackView.addArrangedSubview(shieldThemeSegment)
        stackView.setCustomSpacing(GalleryMetrics.Spacing.s6, after: shieldThemeSegment)

        let displayHeader = makeSectionHeader("屏幕控制")
        stackView.addArrangedSubview(displayHeader)
        stackView.setCustomSpacing(GalleryMetrics.Spacing.s2, after: displayHeader)

        let displayRow = UIStackView(arrangedSubviews: [
            makeActionButton(title: "点亮屏幕", symbol: "sun.max.fill") { [weak self] in
                self?.triggerCommand("wake")
            },
            makeActionButton(title: "熄灭屏幕", symbol: "moon.zzz.fill") { [weak self] in
                self?.triggerCommand("sleep_displays")
            },
        ])
        displayRow.axis = .horizontal
        displayRow.distribution = .fillEqually
        displayRow.spacing = GalleryMetrics.Spacing.s3
        stackView.addArrangedSubview(displayRow)
        stackView.setCustomSpacing(GalleryMetrics.Spacing.s6, after: displayRow)

        let testHeader = makeSectionHeader("远程测试")
        stackView.addArrangedSubview(testHeader)
        stackView.setCustomSpacing(GalleryMetrics.Spacing.s2, after: testHeader)

        let testRow = UIStackView(arrangedSubviews: [
            makeActionButton(title: "快速测试", symbol: "terminal.fill") { [weak self] in
                self?.startHeadlessTest(profile: "swiftpm")
            },
            makeActionButton(title: "完整测试", symbol: "hammer.fill") { [weak self] in
                self?.startHeadlessTest(profile: "xcodebuild")
            },
        ])
        testRow.axis = .horizontal
        testRow.distribution = .fillEqually
        testRow.spacing = GalleryMetrics.Spacing.s3
        stackView.addArrangedSubview(testRow)

        let logCard = makeLiveLogEntryCard()
        stackView.addArrangedSubview(logCard)
        stackView.setCustomSpacing(GalleryMetrics.Spacing.s6, after: logCard)

        stackView.addArrangedSubview(slideToLockView)
        stackView.setCustomSpacing(GalleryMetrics.Spacing.s6, after: slideToLockView)

        if pairingManager != nil {
            var revokeConfig = UIButton.Configuration.filled()
            var attr = AttributedString("移除设备")
            attr.font = .systemFont(ofSize: 14.5, weight: .semibold)
            revokeConfig.attributedTitle = attr
            revokeConfig.baseForegroundColor = GalleryPalette.crimson
            revokeConfig.baseBackgroundColor = GalleryPalette.crimson.withAlphaComponent(0.10)
            revokeConfig.cornerStyle = .fixed
            revokeConfig.background.cornerRadius = GalleryMetrics.Radius.md
            let revokeButton = UIButton(configuration: revokeConfig, primaryAction: UIAction { [weak self] _ in
                self?.confirmRevokeDevice()
            })
            revokeButton.heightAnchor.constraint(equalToConstant: 48).isActive = true
            revokeButton.layer.cornerRadius = GalleryMetrics.Radius.md
            revokeButton.layer.cornerCurve = .continuous
            let updateRevokeBorder: (UIButton) -> Void = { btn in
                let traits = btn.traitCollection
                btn.layer.borderWidth = 1
                btn.layer.borderColor = GalleryPalette.crimson.resolvedColor(with: traits).withAlphaComponent(0.24).cgColor
            }
            updateRevokeBorder(revokeButton)
            revokeButton.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (btn: UIButton, _) in
                updateRevokeBorder(btn)
            }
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
        GalleryStyle.applyCardElevation(card, cornerRadius: GalleryMetrics.Radius.lg)

        let iconWell = UIView()
        iconWell.backgroundColor = GalleryPalette.jadeMid.withAlphaComponent(0.12)
        iconWell.layer.cornerRadius = GalleryMetrics.Radius.sm
        iconWell.layer.cornerCurve = .continuous
        iconWell.translatesAutoresizingMaskIntoConstraints = false
        iconWell.widthAnchor.constraint(equalToConstant: 36).isActive = true
        iconWell.heightAnchor.constraint(equalToConstant: 36).isActive = true

        let icon = UIImageView(
            image: UIImage(systemName: "doc.text.magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        )
        icon.tintColor = GalleryPalette.jadeText
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconWell.addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: iconWell.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),
        ])

        let titleLbl = UILabel()
        titleLbl.text = "运行日志"
        titleLbl.font = GalleryTypography.cardTitle
        titleLbl.textColor = GalleryPalette.inkPrimary

        let subLbl = UILabel()
        subLbl.text = "实时查看远程测试进度与输出"
        subLbl.font = GalleryTypography.caption
        subLbl.textColor = GalleryPalette.inkSecondary

        let textCol = UIStackView(arrangedSubviews: [titleLbl, subLbl])
        textCol.axis = .vertical
        textCol.spacing = 2

        let chevron = UIImageView(
            image: UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        )
        chevron.tintColor = GalleryPalette.inkTertiary

        let row = UIStackView(arrangedSubviews: [iconWell, textCol, UIView(), chevron])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = GalleryMetrics.Spacing.s3
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: GalleryMetrics.Spacing.s4),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: GalleryMetrics.Spacing.s4),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -GalleryMetrics.Spacing.s4),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -GalleryMetrics.Spacing.s4),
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
        label.font = GalleryTypography.sectionHeader
        label.textColor = GalleryPalette.inkSecondary
        return label
    }

    private func makeToggleRow(title: String, subtitle: String, control: CicadaFluidToggleView) -> UIView {
        let card = UIView()
        GalleryStyle.applyCardElevation(card, cornerRadius: GalleryMetrics.Radius.lg)

        let titleLbl = UILabel()
        titleLbl.text = title
        titleLbl.font = GalleryTypography.cardTitle
        titleLbl.textColor = GalleryPalette.inkPrimary

        let subLbl = UILabel()
        subLbl.text = subtitle
        subLbl.font = GalleryTypography.caption
        subLbl.textColor = GalleryPalette.inkSecondary
        subLbl.numberOfLines = 0

        let textCol = UIStackView(arrangedSubviews: [titleLbl, subLbl])
        textCol.axis = .vertical
        textCol.spacing = 3

        let row = UIStackView(arrangedSubviews: [textCol, control])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = GalleryMetrics.Spacing.s3
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: GalleryMetrics.Spacing.s4),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: GalleryMetrics.Spacing.s4),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -GalleryMetrics.Spacing.s4),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -GalleryMetrics.Spacing.s4),
        ])
        return card
    }

    private func makeActionButton(title: String, symbol: String, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.filled()
        var attr = AttributedString(title)
        attr.font = GalleryTypography.bodyStrong
        config.attributedTitle = attr
        config.titleLineBreakMode = .byTruncatingTail
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold))
        config.imagePadding = 7
        config.cornerStyle = .fixed
        config.background.cornerRadius = GalleryMetrics.Radius.md
        config.baseBackgroundColor = GalleryPalette.elevatedCard
        config.baseForegroundColor = GalleryPalette.inkPrimary

        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            self?.haptic.impactOccurred()
            action()
        })
        button.heightAnchor.constraint(equalToConstant: 52).isActive = true
        GalleryStyle.applyCardElevation(button, cornerRadius: GalleryMetrics.Radius.md)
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
        guard on else {
            triggerCommand("sentry_stop", isHighRisk: true) { [weak self] in
                guard let self else { return }
                self.client.directory.update(deviceId: self.deviceId) { $0.sentryArmed = true }
                self.sentrySwitch.setOn(true, animated: true)
            }
            return
        }

        // 开启「离席守护」前先锁定电脑屏幕，再启动异常监测：
        // 避免电脑未锁屏时桌面直接弹出锁屏守护浮层，同时确保回到座位 Touch ID 解锁后自动解除守护。
        let needsLockFirst = client.directory.device(for: deviceId)?.protectionMode != .systemLock
        Task { [weak self] in
            guard let self else { return }
            if needsLockFirst {
                let lockRes = await self.client.execute(
                    ControlCommandRequest(deviceId: self.deviceId, command: "lock"),
                    isHighRisk: true
                )
                if case let .failure(err) = lockRes {
                    await MainActor.run {
                        self.client.directory.update(deviceId: self.deviceId) { $0.sentryArmed = false }
                        self.sentrySwitch.setOn(false, animated: true)
                        self.showBanner(err.localizedChineseDescription, isError: true)
                    }
                    return
                }
                if case let .success(output) = lockRes, !output.response.ok {
                    await MainActor.run {
                        self.client.directory.update(deviceId: self.deviceId) { $0.sentryArmed = false }
                        self.sentrySwitch.setOn(false, animated: true)
                        self.showBanner(output.response.error ?? output.response.message ?? "锁屏未成功", isError: true)
                    }
                    return
                }
            }

            let armRes = await self.client.execute(
                ControlCommandRequest(deviceId: self.deviceId, command: "sentry_start"),
                isHighRisk: false
            )
            await MainActor.run {
                switch armRes {
                case let .success(output):
                    if output.response.ok {
                        self.client.directory.update(deviceId: self.deviceId) {
                            $0.sentryArmed = true
                            $0.protectionMode = .systemLock
                        }
                        self.showBanner("已锁屏并开启离席守护", isError: false)
                    } else {
                        self.client.directory.update(deviceId: self.deviceId) { $0.sentryArmed = false }
                        self.sentrySwitch.setOn(false, animated: true)
                        self.showBanner(output.response.error ?? output.response.message ?? "开启离席守护失败", isError: true)
                    }
                case let .failure(err):
                    self.client.directory.update(deviceId: self.deviceId) { $0.sentryArmed = false }
                    self.sentrySwitch.setOn(false, animated: true)
                    self.showBanner(err.localizedChineseDescription, isError: true)
                }
            }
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
        let testLabel = (profile == "xcodebuild") ? "完整测试" : "快速测试"
        showBanner("正在启动\(testLabel)…", isError: false)
        Task { [weak self] in
            guard let self else { return }
            let res = await self.client.execute(req)
            await MainActor.run {
                switch res {
                case let .success(output):
                    if output.response.ok, let sessionId = output.response.data?["test_session_id"] {
                        self.showBanner("\(testLabel)已开始", isError: false)
                        self.presentLiveLogs(sessionId: sessionId)
                    } else {
                        self.showBanner(output.response.error ?? output.response.message ?? "测试启动未成功", isError: true)
                    }
                case let .failure(error):
                    self.showBanner(error.localizedChineseDescription, isError: true)
                }
            }
        }
    }

    private func confirmRevokeDevice() {
        let alert = UIAlertController(
            title: "移除设备",
            message: "移除后需重新扫码才能控制这台电脑。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "移除", style: .destructive) { [weak self] _ in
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
                        self.showBanner(output.response.message ?? "已完成", isError: false)
                    } else {
                        rollback?()
                        self.showBanner(output.response.error ?? output.response.message ?? "操作未成功", isError: true)
                    }
                case let .failure(error):
                    rollback?()
                    self.showBanner(error.localizedChineseDescription, isError: true)
                }
            }
        }
    }

    private func showBanner(_ text: String, isError: Bool) {
        statusBannerLabel.text = text
        let tint = isError ? GalleryPalette.crimson : GalleryPalette.jadeText
        statusBannerLabel.textColor = tint
        statusBannerDot.backgroundColor = tint
        statusBannerContainer.backgroundColor = tint.withAlphaComponent(0.10)
        statusBannerContainer.isHidden = false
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
        pairingClient: LocalHTTPPairingClient? = nil,
        prefilledURI: String? = nil,
        onPaired: @escaping () -> Void
    ) {
        self.pairingManager = pairingManager
        self.pairingClient = pairingClient ?? LocalHTTPPairingClient(
            clientId: LocalHTTPPairingClient.persistentClientId(),
            clientName: UIDevice.current.name
        )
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
        title = "添加电脑"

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
        note.text = "扫描电脑二维码，或选择附近电脑输入配对码。"
        stack.addArrangedSubview(note)

        let scanBtn = GalleryStyle.makePrimaryJadeButton(title: "扫码连接", symbol: "qrcode.viewfinder", height: 52) { [weak self] in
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
        var advTitle = AttributedString("粘贴链接")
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
        uriField.font = GalleryTypography.code
        uriField.autocapitalizationType = .none
        uriField.autocorrectionType = .no
        GalleryStyle.applyInputWell(uriField, cornerRadius: GalleryMetrics.Radius.sm, height: 44)
        advancedContainer.addArrangedSubview(uriField)

        var btnConfig = UIButton.Configuration.filled()
        var pairTitle = AttributedString("连接电脑")
        pairTitle.font = GalleryTypography.bodyStrong
        btnConfig.attributedTitle = pairTitle
        btnConfig.cornerStyle = .fixed
        btnConfig.background.cornerRadius = GalleryMetrics.Radius.md
        btnConfig.baseBackgroundColor = GalleryPalette.elevatedCard
        btnConfig.baseForegroundColor = GalleryPalette.inkPrimary
        let pairBtn = UIButton(configuration: btnConfig, primaryAction: UIAction { [weak self] _ in
            self?.submitPairingURI()
        })
        pairBtn.heightAnchor.constraint(equalToConstant: 46).isActive = true
        GalleryStyle.applyCardElevation(pairBtn, cornerRadius: GalleryMetrics.Radius.md)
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
        GalleryStyle.applyCardElevation(otpCard, cornerRadius: GalleryMetrics.Radius.lg, emphasized: true)

        otpTargetLabel.font = GalleryTypography.bodyStrong
        otpTargetLabel.textColor = GalleryPalette.inkPrimary
        otpTargetLabel.numberOfLines = 0

        otpField.placeholder = "6 位配对码"
        otpField.keyboardType = .numberPad
        otpField.textAlignment = .center
        otpField.font = .monospacedDigitSystemFont(ofSize: 24, weight: .bold)
        otpField.textColor = GalleryPalette.inkPrimary
        otpField.tintColor = GalleryPalette.jadeMid
        otpField.backgroundColor = GalleryPalette.recessedTrack
        otpField.layer.cornerRadius = GalleryMetrics.Radius.sm
        otpField.layer.cornerCurve = .continuous
        otpField.heightAnchor.constraint(equalToConstant: 52).isActive = true

        let submitBtn = GalleryStyle.makePrimaryJadeButton(title: "请求连接", height: 46) { [weak self] in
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
        sectionTitle.text = "附近电脑"
        sectionTitle.font = .systemFont(ofSize: 12.5, weight: .semibold)
        sectionTitle.textColor = GalleryPalette.inkSecondary
        discoveredStack.addArrangedSubview(sectionTitle)

        for item in discovered {
            let card = UIControl()
            let isSelected = selectedDiscoveredDevice?.deviceId == item.deviceId
            GalleryStyle.applyCardElevation(card, cornerRadius: GalleryMetrics.Radius.md, emphasized: isSelected)

            let nameLbl = UILabel()
            nameLbl.text = item.displayName
            nameLbl.font = GalleryTypography.cardTitle
            nameLbl.textColor = GalleryPalette.inkPrimary

            let authorized = pairingManager.isAuthorized(deviceId: item.deviceId)
            let subLbl = UILabel()
            subLbl.text = "同网直连 · \(item.lanEndpoint.host ?? "附近")"
            subLbl.font = GalleryTypography.caption
            subLbl.textColor = GalleryPalette.inkSecondary

            let badge = UILabel()
            badge.text = authorized ? "已连接" : "可配对"
            badge.font = GalleryTypography.tabularCaption
            badge.textColor = authorized ? GalleryPalette.jadeText : GalleryPalette.inkSecondary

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
                self.otpTargetLabel.text = "输入「\(item.displayName)」上的 6 位配对码"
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
            statusLabel.text = "请输入完整的 6 位配对码"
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
            statusLabel.text = "配对链接无效，请重新扫码"
            statusLabel.textColor = GalleryPalette.crimson
            return
        }
        let discoveredEndpoint = pairingManager.discoveredDevices.first(where: { $0.deviceId == pass.deviceId })?.lanEndpoint
        executePairing(pass: pass, fallbackEndpoint: discoveredEndpoint)
    }

    private func executePairing(pass: PairingPassPayload, fallbackEndpoint: URL?) {
        statusLabel.text = "请在电脑上点击「允许连接」…"
        statusLabel.textColor = GalleryPalette.inkPrimary

        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.pairingManager.completePairing(pass: pass) { payload in
                await self.pairingClient.confirm(pass: payload, fallbackEndpoint: fallbackEndpoint)
            }
            switch result {
            case let .success(record):
                self.statusLabel.text = "已连接 \(record.displayName)"
                self.statusLabel.textColor = GalleryPalette.jadeText
                self.otpCard.isHidden = true
                self.reloadDiscoveredList()
                self.onPaired()
            case let .failure(error):
                self.statusLabel.text = error.localizedChineseDescription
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
        title = "连接方式"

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
        policy.text = "同网优先高速直连，外出自动切换远程连接。"
        stack.addArrangedSubview(policy)

        channelsStack.axis = .vertical
        channelsStack.spacing = 10
        stack.addArrangedSubview(channelsStack)

        let reprobeBtn = GalleryStyle.makePrimaryJadeButton(title: "检测连接", symbol: "arrow.clockwise", height: 48) { [weak self] in
            self?.reprobeActiveDevice()
        }
        stack.addArrangedSubview(reprobeBtn)

        probeStatusLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        probeStatusLabel.textColor = GalleryPalette.inkSecondary
        probeStatusLabel.numberOfLines = 0
        stack.addArrangedSubview(probeStatusLabel)

        if let active = client.directory.activeDevice {
            let relayCard = UIView()
            GalleryStyle.applyCardElevation(relayCard, cornerRadius: GalleryMetrics.Radius.lg)

            let titleLbl = UILabel()
            titleLbl.text = "远程地址"
            titleLbl.font = GalleryTypography.sectionHeader
            titleLbl.textColor = GalleryPalette.inkPrimary

            relayField.placeholder = "https://your-relay.workers.dev"
            relayField.text = active.relayEndpoint?.absoluteString
            relayField.font = GalleryTypography.code
            relayField.autocapitalizationType = .none
            relayField.autocorrectionType = .no
            relayField.keyboardType = .URL
            relayField.returnKeyType = .done
            relayField.clearButtonMode = .whileEditing
            relayField.delegate = self
            relayField.inputAccessoryView = makeKeyboardAccessoryBar()
            relayField.addTarget(self, action: #selector(relayFieldDidBeginEditing), for: .editingDidBegin)
            GalleryStyle.applyInputWell(relayField, cornerRadius: GalleryMetrics.Radius.sm, height: 44)

            let saveBtn = GalleryStyle.makePrimaryJadeButton(title: "保存地址", height: 46) { [weak self] in
                self?.saveRelayEndpoint()
            }

            let cardStack = UIStackView(arrangedSubviews: [titleLbl, relayField, saveBtn])
            cardStack.axis = .vertical
            cardStack.spacing = GalleryMetrics.Spacing.s3
            cardStack.translatesAutoresizingMaskIntoConstraints = false
            relayCard.addSubview(cardStack)
            NSLayoutConstraint.activate([
                cardStack.topAnchor.constraint(equalTo: relayCard.topAnchor, constant: GalleryMetrics.Spacing.s4),
                cardStack.leadingAnchor.constraint(equalTo: relayCard.leadingAnchor, constant: GalleryMetrics.Spacing.s4),
                cardStack.trailingAnchor.constraint(equalTo: relayCard.trailingAnchor, constant: -GalleryMetrics.Spacing.s4),
                cardStack.bottomAnchor.constraint(equalTo: relayCard.bottomAnchor, constant: -GalleryMetrics.Spacing.s4),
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
        let dismissItem = UIBarButtonItem(title: "收起", style: .plain, target: self, action: #selector(dismissKeyboard))
        let flex = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
        let saveStyle: UIBarButtonItem.Style
        if #available(iOS 26.0, *) {
            saveStyle = .prominent
        } else {
            saveStyle = .done
        }
        let saveItem = UIBarButtonItem(title: "保存", style: saveStyle, target: self, action: #selector(saveRelayFromKeyboard))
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
            empty.text = "连接电脑后将显示可用连接方式。"
            empty.font = .systemFont(ofSize: 13)
            empty.textColor = GalleryPalette.inkSecondary
            empty.numberOfLines = 0
            channelsStack.addArrangedSubview(empty)
            return
        }

        var channels: [(title: String, endpoint: String, active: Bool, rtt: String)] = [
            ("同网直连", device.lanEndpoint?.host ?? "未发现", device.activeRoute == .lan && device.isOnline, device.activeRoute == .lan ? (device.latencyMs.map { "\($0)ms" } ?? "在线") : "待命"),
        ]
        if let vpnHost = device.vpnEndpoint?.host {
            channels.append(
                ("专网直连", vpnHost, device.activeRoute == .vpn && device.isOnline, device.activeRoute == .vpn ? (device.latencyMs.map { "\($0)ms" } ?? "在线") : "待命")
            )
        }
        channels.append(
            ("远程连接", device.relayEndpoint?.host ?? "未设置", device.activeRoute == .relay && device.isOnline, device.activeRoute == .relay ? (device.latencyMs.map { "\($0)ms" } ?? "在线") : "待命")
        )

        for ch in channels {
            let card = UIView()
            GalleryStyle.applyCardElevation(card, cornerRadius: GalleryMetrics.Radius.md, emphasized: ch.active)

            let titleLbl = UILabel()
            titleLbl.text = ch.title
            titleLbl.font = GalleryTypography.cardTitle
            titleLbl.textColor = GalleryPalette.inkPrimary

            let epLbl = UILabel()
            epLbl.text = ch.endpoint
            epLbl.font = GalleryTypography.code
            epLbl.textColor = GalleryPalette.inkSecondary
            epLbl.lineBreakMode = .byTruncatingMiddle

            let badge = UILabel()
            badge.text = ch.active ? "● \(ch.rtt)" : ch.rtt
            badge.font = GalleryTypography.tabularCaption
            badge.textColor = ch.active ? GalleryPalette.jadeText : GalleryPalette.inkSecondary

            let col = UIStackView(arrangedSubviews: [titleLbl, epLbl])
            col.axis = .vertical
            col.spacing = 3

            let row = UIStackView(arrangedSubviews: [col, UIView(), badge])
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = GalleryMetrics.Spacing.s3
            row.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(row)
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
                row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: GalleryMetrics.Spacing.s4),
                row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -GalleryMetrics.Spacing.s4),
                row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
            ])
            channelsStack.addArrangedSubview(card)
        }

        let trustLabel = UILabel()
        if device.authorizationExpired {
            trustLabel.text = "当前授权已失效，请返回主页重新扫码配对"
            trustLabel.textColor = GalleryPalette.crimson
        } else {
            trustLabel.text = "加密连接已开启，仅响应你的电脑"
            trustLabel.textColor = GalleryPalette.jadeText
        }
        trustLabel.font = GalleryTypography.caption
        trustLabel.numberOfLines = 0
        channelsStack.addArrangedSubview(trustLabel)
    }

    private func reprobeActiveDevice() {
        guard let device = client.directory.activeDevice else { return }
        probeStatusLabel.text = "正在检测连接…"
        probeStatusLabel.textColor = GalleryPalette.inkSecondary
        Task { [weak self] in
            guard let self else { return }
            let res = await self.client.execute(ControlCommandRequest(deviceId: device.deviceId, command: "status"))
            await MainActor.run {
                switch res {
                case let .success(output):
                    self.probeStatusLabel.text = "连接正常 · \(output.route.channel.label) \(output.route.latencyMs)ms"
                    self.probeStatusLabel.textColor = GalleryPalette.jadeText
                case let .failure(err):
                    self.probeStatusLabel.text = err.localizedChineseDescription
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
            probeStatusLabel.text = "已清除远程地址"
            probeStatusLabel.textColor = GalleryPalette.inkSecondary
        } else if let url = URL(string: raw), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
            client.directory.update(deviceId: device.deviceId) { $0.relayEndpoint = url }
            client.routeSelector.invalidateStickyRoute(deviceId: device.deviceId)
            probeStatusLabel.text = "远程地址已保存"
            probeStatusLabel.textColor = GalleryPalette.jadeText
        } else {
            probeStatusLabel.text = "请输入有效的 https:// 地址"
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
        title = "运行日志"

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "复制",
            style: .plain,
            target: self,
            action: #selector(copyLogs)
        )

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = GalleryTypography.caption
        statusLabel.textColor = GalleryPalette.inkSecondary
        view.addSubview(statusLabel)

        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.isEditable = false
        textView.font = GalleryTypography.code
        textView.backgroundColor = GalleryPalette.elevatedCard
        textView.textColor = GalleryPalette.inkPrimary
        textView.layer.cornerRadius = GalleryMetrics.Radius.lg
        textView.layer.cornerCurve = .continuous
        let updateLogBorder: (UITextView) -> Void = { tv in
            let traits = tv.traitCollection
            tv.layer.borderWidth = 1 / max(1, traits.displayScale)
            tv.layer.borderColor = GalleryPalette.hairline.resolvedColor(with: traits).cgColor
        }
        updateLogBorder(textView)
        textView.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (tv: UITextView, _) in
            updateLogBorder(tv)
        }
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        textView.text = "暂无测试输出，开始测试后在此实时显示。\n"
        view.addSubview(textView)

        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.addTarget(self, action: #selector(handlePrimaryAction), for: .touchUpInside)
        GalleryStyle.attachTactileFeedback(to: actionButton, pressedScale: 0.96, hapticStyle: .medium)
        view.addSubview(actionButton)

        NSLayoutConstraint.activate([
            statusLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: GalleryMetrics.Spacing.s3),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: GalleryMetrics.screenMargin),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -GalleryMetrics.screenMargin),

            textView.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: GalleryMetrics.Spacing.s3),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: GalleryMetrics.screenMargin),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -GalleryMetrics.screenMargin),
            textView.bottomAnchor.constraint(equalTo: actionButton.topAnchor, constant: -GalleryMetrics.Spacing.s4),

            actionButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: GalleryMetrics.screenMargin),
            actionButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -GalleryMetrics.screenMargin),
            actionButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -GalleryMetrics.Spacing.s4),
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
        config.cornerStyle = .fixed
        config.background.cornerRadius = GalleryMetrics.Radius.md
        if testSessionId != nil {
            statusLabel.text = "正在运行 · 实时同步中"
            var title = AttributedString("停止测试")
            title.font = .systemFont(ofSize: 14.5, weight: .semibold)
            config.attributedTitle = title
            config.baseForegroundColor = GalleryPalette.crimson
            config.baseBackgroundColor = GalleryPalette.crimson.withAlphaComponent(0.12)
        } else {
            statusLabel.text = "当前没有运行中的测试"
            var title = AttributedString("快速测试")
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
        statusLabel.text = "已复制全部日志"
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
            statusLabel.text = "请先添加电脑"
            return
        }
        statusLabel.text = "正在启动快速测试…"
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
                    self.statusLabel.text = output.response.error ?? output.response.message ?? "测试启动未成功"
                }
            case let .failure(err):
                self.statusLabel.text = err.localizedChineseDescription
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
                    self.statusLabel.text = "正在运行 · 实时同步中"
                    if state == "passed" || state == "failed" || state == "cancelled" {
                        self.testSessionId = nil
                        self.refreshActionButton()
                        let endText: String
                        switch state {
                        case "passed": endText = "测试已通过"
                        case "failed": endText = "测试未通过"
                        default: endText = "测试已停止"
                        }
                        self.statusLabel.text = endText
                        return
                    }
                case let .failure(error):
                    self.statusLabel.text = error.localizedChineseDescription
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
        statusLabel.text = "正在停止测试…"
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
                    self.statusLabel.text = output.response.message ?? "测试已停止"
                } else {
                    self.statusLabel.text = output.response.error ?? output.response.message ?? "停止未成功"
                }
            case let .failure(error):
                self.statusLabel.text = error.localizedChineseDescription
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
        configureGalleryNavigationAppearance()
    }

    private func configureGalleryNavigationAppearance() {
        navigationBar.tintColor = GalleryPalette.jadeMid
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = GalleryPalette.canvas
        appearance.shadowColor = .clear
        appearance.titleTextAttributes = [
            .foregroundColor: GalleryPalette.inkPrimary,
            .font: UIFont.systemFont(ofSize: 17, weight: .semibold),
        ]
        navigationBar.standardAppearance = appearance
        navigationBar.scrollEdgeAppearance = appearance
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
