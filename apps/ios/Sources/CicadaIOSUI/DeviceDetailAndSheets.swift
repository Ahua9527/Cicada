#if canImport(UIKit)
import CicadaClientCore
import UIKit

/// 单台 Mac 深度控制页（支持流体开关防休眠、哨兵守护、远程消警、Privacy Shield 材质、屏幕唤醒/息屏与熔岩琥珀滑动锁屏）。
public final class DeviceDetailViewController: UIViewController {
    private let deviceId: String
    private let client: CicadaControlClient
    private let pairingManager: PairingManager?

    private let stackView = UIStackView()
    private let lidGuardSwitch = CicadaFluidToggleView()
    private let sentrySwitch = CicadaFluidToggleView()
    private let unlockAlarmButton = UIButton(type: .system)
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
    private var foregroundObserver: NSObjectProtocol?
    private var isSentryTransitionInFlight = false
    private var isShowingAlarmBanner = false
    private var statusSyncTask: Task<Void, Never>?
    private var mutationEpoch: UInt64 = 0
    private var domainEpochs: [String: UInt64] = [:]

    public init(deviceId: String, client: CicadaControlClient, pairingManager: PairingManager? = nil) {
        self.deviceId = deviceId
        self.client = client
        self.pairingManager = pairingManager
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
        view.backgroundColor = GalleryPalette.canvas
        navigationController?.setNavigationBarHidden(false, animated: true)
        title = client.directory.device(for: deviceId)?.displayName ?? "电脑控制"
        buildUI()
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.syncLiveStatusSilently()
        }
        syncState()
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        syncState()
        syncLiveStatusSilently()
    }

    private func syncLiveStatusSilently() {
        statusSyncTask?.cancel()
        let startEpoch = mutationEpoch
        let req = ControlCommandRequest(deviceId: deviceId, command: "status")
        statusSyncTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.client.execute(req)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.mutationEpoch == startEpoch else { return }
                switch result {
                case let .success(output) where output.response.ok:
                    if let data = output.response.data {
                        self.client.directory.update(deviceId: self.deviceId) { record in
                            record.isOnline = true
                            record.activeRoute = output.route.channel
                            record.latencyMs = output.response.latencyMs ?? output.route.latencyMs
                            if let lid = data["lid_guard_active"] {
                                record.lidCloseGuardEnabled = (lid == "true")
                            }
                            if let sentry = data["sentry_state"] {
                                record.sentryArmed = (sentry == "running" || sentry == "warning")
                                record.sentryAlarming = (sentry == "warning")
                            }
                            if let rawTheme = data["shield_theme"], let theme = ShieldMaterialTheme(rawValue: rawTheme) {
                                record.shieldTheme = theme
                            }
                            if let mode = data["away_mode"], let parsed = ProtectionVisualMode(rawValue: mode) {
                                record.protectionMode = parsed
                            }
                        }
                    }
                    self.syncState()
                case let .failure(err):
                    self.syncState()
                    if err == .unauthorizedDevice {
                        self.showBanner(err.localizedChineseDescription, isError: true)
                    }
                default:
                    self.syncState()
                }
            }
        }
    }

    private func buildUI() {
        statusBannerContainer.translatesAutoresizingMaskIntoConstraints = false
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

        let topBannerHost = UIStackView(arrangedSubviews: [statusBannerContainer])
        topBannerHost.axis = .vertical
        topBannerHost.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topBannerHost)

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
            topBannerHost.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: GalleryMetrics.Spacing.s2),
            topBannerHost.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: GalleryMetrics.screenMargin),
            topBannerHost.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -GalleryMetrics.screenMargin),

            scroll.topAnchor.constraint(equalTo: topBannerHost.bottomAnchor, constant: GalleryMetrics.Spacing.s2),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stackView.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: GalleryMetrics.Spacing.s2),
            stackView.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: GalleryMetrics.screenMargin),
            stackView.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -GalleryMetrics.screenMargin),
            stackView.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -GalleryMetrics.Spacing.s8),
        ])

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
        var unlockConfig = UIButton.Configuration.filled()
        var unlockTitle = AttributedString("解除离席告警")
        unlockTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        unlockConfig.attributedTitle = unlockTitle
        unlockConfig.image = UIImage(systemName: "bell.slash.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
        unlockConfig.imagePadding = 8
        unlockConfig.baseForegroundColor = .white
        unlockConfig.baseBackgroundColor = GalleryPalette.crimson
        unlockConfig.cornerStyle = .fixed
        unlockConfig.background.cornerRadius = GalleryMetrics.Radius.md
        unlockAlarmButton.configuration = unlockConfig
        unlockAlarmButton.heightAnchor.constraint(equalToConstant: 48).isActive = true
        unlockAlarmButton.isHidden = true
        unlockAlarmButton.addAction(UIAction { [weak self] _ in
            self?.confirmUnlockAlarm()
        }, for: .touchUpInside)
        GalleryStyle.attachTactileFeedback(to: unlockAlarmButton, pressedScale: 0.96, hapticStyle: .medium)

        stackView.addArrangedSubview(lidRow)
        stackView.addArrangedSubview(sentryRow)
        stackView.addArrangedSubview(unlockAlarmButton)
        stackView.setCustomSpacing(GalleryMetrics.Spacing.s6, after: unlockAlarmButton)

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
            guard let self else { return }
            let previousMode = self.client.directory.device(for: self.deviceId)?.protectionMode ?? .awake
            self.triggerCommand(
                "lock",
                domain: "protection",
                isHighRisk: true,
                onSuccess: { [weak self] in
                    guard let self else { return }
                    self.client.directory.update(deviceId: self.deviceId) { $0.protectionMode = .systemLock }
                },
                onComplete: { [weak self] in
                    self?.slideToLockView.setPending(false)
                },
                rollback: { [weak self] in
                    guard let self else { return }
                    self.client.directory.update(deviceId: self.deviceId) { $0.protectionMode = previousMode }
                }
            )
        }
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

        control.accessibilityLabel = title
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
        unlockAlarmButton.isHidden = !device.sentryAlarming
        if device.sentryAlarming {
            isShowingAlarmBanner = true
            showBanner("电脑正在触发离席警报，请及时检查或点击下方解除告警", isError: true)
        } else if isShowingAlarmBanner {
            isShowingAlarmBanner = false
            statusBannerContainer.isHidden = true
        }
        let idx = ShieldMaterialTheme.allCases.firstIndex(of: device.shieldTheme) ?? 0
        shieldThemeSegment.setSelectedIndex(idx, animated: false)
    }

    private func confirmUnlockAlarm() {
        let alert = UIAlertController(
            title: "解除离席告警",
            message: "确认已排查现场，远程静音并解除当前告警吗？",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "解除告警", style: .destructive) { [weak self] _ in
            guard let self else { return }
            let previousAlarming = self.client.directory.device(for: self.deviceId)?.sentryAlarming ?? true
            self.client.directory.update(deviceId: self.deviceId) { $0.sentryAlarming = false }
            self.unlockAlarmButton.isHidden = true
            self.isShowingAlarmBanner = false
            self.triggerCommand("sentry_unlock", domain: "sentry", isHighRisk: true, rollback: { [weak self] in
                guard let self else { return }
                self.client.directory.update(deviceId: self.deviceId) { $0.sentryAlarming = previousAlarming }
                self.unlockAlarmButton.isHidden = !previousAlarming
                self.syncState()
            })
        })
        present(alert, animated: true)
    }

    private func lidGuardChanged(on: Bool) {
        mutationEpoch &+= 1
        let nextEpoch = (domainEpochs["lid"] ?? 0) &+ 1
        domainEpochs["lid"] = nextEpoch
        statusSyncTask?.cancel()
        let device = client.directory.device(for: deviceId)
        let previousLeaseMinutes = device?.leaseMinutes ?? 0
        let targetLeaseMinutes = max(15, previousLeaseMinutes > 0 ? previousLeaseMinutes : 120)
        client.directory.update(deviceId: deviceId) {
            $0.lidCloseGuardEnabled = on
            $0.leaseMinutes = on ? targetLeaseMinutes : 0
        }
        let req = ControlCommandRequest(
            deviceId: deviceId,
            command: on ? "work_session_start" : "work_session_stop",
            params: on ? ["lease_minutes": String(targetLeaseMinutes)] : ["disable_privacy_shield": "false"]
        )
        Task { [weak self] in
            guard let self else { return }
            let result = await self.client.execute(req)
            await MainActor.run {
                let isLatest = (self.domainEpochs["lid"] == nextEpoch)
                switch result {
                case let .success(output):
                    if output.response.ok {
                        if on, output.response.data?["sleep_hold_state"] == "unavailable",
                           device?.formFactor == .macBookPro
                        {
                            self.showBanner("原生防休眠已开启，但合盖防休眠服务未就绪（请在电脑端开启）", isError: true)
                        } else {
                            self.showBanner(output.response.message ?? "已完成", isError: false)
                        }
                    } else {
                        if isLatest {
                            self.client.directory.update(deviceId: self.deviceId) {
                                $0.lidCloseGuardEnabled = !on
                                $0.leaseMinutes = previousLeaseMinutes
                            }
                            self.lidGuardSwitch.setOn(!on, animated: true)
                        }
                        self.showBanner(output.response.error ?? output.response.message ?? "操作未成功", isError: true)
                    }
                case let .failure(error):
                    if isLatest {
                        self.client.directory.update(deviceId: self.deviceId) {
                            $0.lidCloseGuardEnabled = !on
                            $0.leaseMinutes = previousLeaseMinutes
                        }
                        self.lidGuardSwitch.setOn(!on, animated: true)
                    }
                    self.showBanner(error.localizedChineseDescription, isError: true)
                }
            }
        }
    }

    private func sentryChanged(on: Bool) {
        guard !isSentryTransitionInFlight else {
            let current = client.directory.device(for: deviceId)?.sentryArmed ?? !on
            sentrySwitch.setOn(current, animated: true)
            return
        }
        guard on else {
            let alert = UIAlertController(
                title: "关闭离席守护",
                message: "关闭后将停止防盗异常监测，确认关闭吗？",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { [weak self] _ in
                self?.sentrySwitch.setOn(true, animated: true)
            })
            alert.addAction(UIAlertAction(title: "关闭守护", style: .destructive) { [weak self] _ in
                guard let self else { return }
                self.isSentryTransitionInFlight = true
                self.sentrySwitch.isUserInteractionEnabled = false
                let previousAlarming = self.client.directory.device(for: self.deviceId)?.sentryAlarming ?? false
                self.client.directory.update(deviceId: self.deviceId) {
                    $0.sentryArmed = false
                    $0.sentryAlarming = false
                }
                self.unlockAlarmButton.isHidden = true
                self.isShowingAlarmBanner = false
                self.triggerCommand(
                    "sentry_stop",
                    domain: "sentry",
                    isHighRisk: true,
                    onComplete: { [weak self] in
                        self?.isSentryTransitionInFlight = false
                        self?.sentrySwitch.isUserInteractionEnabled = true
                    },
                    rollback: { [weak self] in
                        guard let self else { return }
                        self.client.directory.update(deviceId: self.deviceId) {
                            $0.sentryArmed = true
                            $0.sentryAlarming = previousAlarming
                        }
                        self.sentrySwitch.setOn(true, animated: true)
                        self.unlockAlarmButton.isHidden = !previousAlarming
                    }
                )
            })
            present(alert, animated: true)
            return
        }
        mutationEpoch &+= 1
        statusSyncTask?.cancel()
        isSentryTransitionInFlight = true
        sentrySwitch.isUserInteractionEnabled = false
        client.directory.update(deviceId: deviceId) { $0.sentryArmed = true }

        // 开启「离席守护」前先锁定电脑屏幕，再启动异常监测：
        // 避免电脑未锁屏时桌面直接弹出锁屏守护浮层，同时确保回到座位 Touch ID 解锁后自动解除守护。
        let needsLockFirst = client.directory.device(for: deviceId)?.protectionMode != .systemLock
        Task { [weak self] in
            guard let self else { return }
            defer {
                Task { @MainActor [weak self] in
                    self?.isSentryTransitionInFlight = false
                    self?.sentrySwitch.isUserInteractionEnabled = true
                }
            }
            var didLockThisStep = false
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
                didLockThisStep = true
                await MainActor.run {
                    self.client.directory.update(deviceId: self.deviceId) { $0.protectionMode = .systemLock }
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
                        let baseErr = output.response.error ?? output.response.message ?? "开启离席守护失败"
                        self.showBanner(didLockThisStep ? "屏幕已锁定，但\(baseErr)" : baseErr, isError: true)
                    }
                case let .failure(err):
                    self.client.directory.update(deviceId: self.deviceId) { $0.sentryArmed = false }
                    self.sentrySwitch.setOn(false, animated: true)
                    let baseErr = err.localizedChineseDescription
                    self.showBanner(didLockThisStep ? "屏幕已锁定，但开启离席守护失败（\(baseErr)）" : baseErr, isError: true)
                }
            }
        }
    }

    private func themeChanged(_ index: Int) {
        let themes = ShieldMaterialTheme.allCases
        guard index >= 0, index < themes.count else { return }
        let previous = client.directory.device(for: deviceId)?.shieldTheme ?? .sheerSilk
        let previousMode = client.directory.device(for: deviceId)?.protectionMode ?? .awake
        if previousMode == .systemLock {
            let prevIdx = themes.firstIndex(of: previous) ?? 0
            shieldThemeSegment.setSelectedIndex(prevIdx, animated: true)
            showBanner("电脑处于系统锁屏状态，需先在电脑端解锁后再切换幕帘", isError: false)
            return
        }
        let theme = themes[index]
        client.directory.update(deviceId: deviceId) {
            $0.shieldTheme = theme
            $0.protectionMode = .privacyShield
        }
        triggerCommand("privacy_shield_enable", params: ["theme": theme.rawValue], domain: "protection", rollback: { [weak self] in
            guard let self else { return }
            self.client.directory.update(deviceId: self.deviceId) {
                $0.shieldTheme = previous
                $0.protectionMode = previousMode
            }
            let prevIdx = themes.firstIndex(of: previous) ?? 0
            self.shieldThemeSegment.setSelectedIndex(prevIdx, animated: true)
        })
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
            do {
                self.client.routeSelector.invalidateStickyRoute(deviceId: self.deviceId)
                try self.pairingManager?.revokeDevice(deviceId: self.deviceId)
                self.navigationController?.popViewController(animated: true)
            } catch {
                self.showBanner("移除设备失败，请重试", isError: true)
            }
        })
        present(alert, animated: true)
    }

    private func triggerCommand(
        _ command: String,
        params: [String: String] = [:],
        domain: String = "default",
        isHighRisk: Bool = false,
        onSuccess: (() -> Void)? = nil,
        onComplete: (() -> Void)? = nil,
        rollback: (() -> Void)? = nil
    ) {
        mutationEpoch &+= 1
        let nextEpoch = (domainEpochs[domain] ?? 0) &+ 1
        domainEpochs[domain] = nextEpoch
        statusSyncTask?.cancel()
        let req = ControlCommandRequest(deviceId: deviceId, command: command, params: params)
        Task { [weak self] in
            guard let self else { return }
            let result = await self.client.execute(req, isHighRisk: isHighRisk)
            await MainActor.run {
                let isLatest = (self.domainEpochs[domain] == nextEpoch)
                onComplete?()
                switch result {
                case let .success(output):
                    if output.response.ok {
                        if isLatest {
                            onSuccess?()
                        }
                        self.showBanner(output.response.message ?? "已完成", isError: false)
                    } else {
                        if isLatest {
                            rollback?()
                        }
                        self.showBanner(output.response.error ?? output.response.message ?? "操作未成功", isError: true)
                    }
                case let .failure(error):
                    if isLatest {
                        rollback?()
                    }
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
    private let onDismissed: (() -> Void)?
    private var didFireDismissCallback = false

    private var selectedDiscoveredDevice: BonjourDiscoveredDevice?
    private let otpCard = UIView()
    private let otpTargetLabel = UILabel()
    private let otpField = UITextField()
    private let advancedContainer = UIStackView()
    private let uriField = UITextField()
    private let statusLabel = UILabel()
    private let pairingSpinner = UIActivityIndicatorView(style: .medium)
    private let cancelPairingButton = UIButton(type: .system)
    private let discoveredStack = UIStackView()
    private var browser: BonjourDeviceBrowser?
    private var browseState: BonjourDeviceBrowser.BrowseState = .scanning
    private var foregroundObserver: NSObjectProtocol?
    private var pairingTask: Task<Void, Never>?
    private var isPairingInFlight = false
    private var otpSubmitButton: UIButton?
    private var uriSubmitButton: UIButton?

    deinit {
        if let foregroundObserver {
            NotificationCenter.default.removeObserver(foregroundObserver)
        }
    }

    public init(
        pairingManager: PairingManager,
        pairingClient: LocalHTTPPairingClient? = nil,
        prefilledURI: String? = nil,
        onPaired: @escaping () -> Void,
        onDismissed: (() -> Void)? = nil
    ) {
        self.pairingManager = pairingManager
        self.pairingClient = pairingClient ?? LocalHTTPPairingClient(
            clientId: LocalHTTPPairingClient.persistentClientId(),
            clientName: UIDevice.current.name
        )
        self.prefilledURI = prefilledURI
        self.onPaired = onPaired
        self.onDismissed = onDismissed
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
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "关闭",
            style: .plain,
            target: self,
            action: #selector(dismissSelf)
        )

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
        pairingSpinner.hidesWhenStopped = true
        pairingSpinner.color = GalleryPalette.jadeMid
        var cancelConfig = UIButton.Configuration.plain()
        var cancelTitle = AttributedString("取消等待")
        cancelTitle.font = GalleryTypography.caption
        cancelConfig.attributedTitle = cancelTitle
        cancelConfig.baseForegroundColor = GalleryPalette.crimson
        cancelPairingButton.configuration = cancelConfig
        cancelPairingButton.isHidden = true
        cancelPairingButton.setContentHuggingPriority(.required, for: .horizontal)
        cancelPairingButton.addAction(UIAction { [weak self] _ in
            self?.cancelInFlightPairing(message: "已取消等待，可重新扫码或选择电脑")
        }, for: .touchUpInside)
        let statusRow = UIStackView(arrangedSubviews: [pairingSpinner, statusLabel, cancelPairingButton])
        statusRow.axis = .horizontal
        statusRow.alignment = .center
        statusRow.spacing = 8
        stack.addArrangedSubview(statusRow)

        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.restartBonjourBrowser()
        }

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
        uriSubmitButton = pairBtn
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

        if let prefilled = prefilledURI, !prefilled.isEmpty {
            navigationController?.sheetPresentationController?.selectedDetentIdentifier = .large
            DispatchQueue.main.async { [weak self] in
                self?.submitPairingURI()
            }
        }
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 扫码页取消返回或从系统设置返回后重启局域网发现，避免雷达永久停摆。
        if browser == nil {
            restartBonjourBrowser()
        }
        reloadDiscoveredList()
    }

    private func restartBonjourBrowser() {
        browser?.stop()
        browseState = .scanning
        let liveBrowser = BonjourDeviceBrowser(
            pairingManager: pairingManager,
            onStateChanged: { [weak self] state in
                DispatchQueue.main.async {
                    self?.browseState = state
                    self?.reloadDiscoveredList()
                }
            },
            onDevicesChanged: { [weak self] _ in
                DispatchQueue.main.async {
                    self?.reloadDiscoveredList()
                }
            }
        )
        browser = liveBrowser
        liveBrowser.start()
        reloadDiscoveredList()
    }

    private func cancelInFlightPairing(message: String? = nil) {
        pairingTask?.cancel()
        pairingTask = nil
        isPairingInFlight = false
        otpSubmitButton?.isEnabled = true
        uriSubmitButton?.isEnabled = true
        cancelPairingButton.isHidden = true
        pairingSpinner.stopAnimating()
        if let message {
            statusLabel.text = message
            statusLabel.textColor = GalleryPalette.inkSecondary
        } else {
            statusLabel.text = ""
        }
    }

    @objc private func dismissSelf() {
        pairingTask?.cancel()
        pairingTask = nil
        dismiss(animated: true)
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
        otpSubmitButton = submitBtn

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

    public override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        let dismissed = isBeingDismissed || navigationController?.isBeingDismissed == true || parent == nil
        if dismissed {
            cancelInFlightPairing()
            browser?.stop()
            browser = nil
            if !didFireDismissCallback {
                didFireDismissCallback = true
                onDismissed?()
            }
        }
    }

    private func reloadDiscoveredList() {
        discoveredStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let discovered = pairingManager.discoveredDevices
        if discovered.isEmpty {
            let card = UIView()
            GalleryStyle.applyCardElevation(card, cornerRadius: GalleryMetrics.Radius.md)
            let vbox = UIStackView()
            vbox.axis = .vertical
            vbox.spacing = 10
            vbox.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(vbox)

            switch browseState {
            case .permissionDenied:
                let title = UILabel()
                title.text = "未开启「本地网络」权限"
                title.font = GalleryTypography.cardTitle
                title.textColor = GalleryPalette.amber
                title.numberOfLines = 0

                let hint = UILabel()
                hint.text = "无法搜索同一 Wi-Fi 下的 Mac，请前往系统设置开启本地网络权限，或直接扫码连接。"
                hint.font = GalleryTypography.caption
                hint.textColor = GalleryPalette.inkSecondary
                hint.numberOfLines = 0

                let openSettingsBtn = GalleryStyle.makePrimaryJadeButton(title: "前往系统设置", symbol: "gearshape", height: 44) {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    UIApplication.shared.open(url)
                }
                vbox.addArrangedSubview(title)
                vbox.addArrangedSubview(hint)
                vbox.addArrangedSubview(openSettingsBtn)

            case let .failed(reason):
                let title = UILabel()
                title.text = "局域网搜索暂时中断"
                title.font = GalleryTypography.cardTitle
                title.textColor = GalleryPalette.amber
                title.numberOfLines = 0

                let hint = UILabel()
                hint.text = "未能完成局域网扫描（\(reason)）。请检查 Wi-Fi 连接后重试，或直接扫码连接。"
                hint.font = GalleryTypography.caption
                hint.textColor = GalleryPalette.inkSecondary
                hint.numberOfLines = 0

                let retryBtn = GalleryStyle.makePrimaryJadeButton(title: "重新搜索", symbol: "arrow.clockwise", height: 44) { [weak self] in
                    self?.restartBonjourBrowser()
                }
                vbox.addArrangedSubview(title)
                vbox.addArrangedSubview(hint)
                vbox.addArrangedSubview(retryBtn)

            case .idle, .scanning:
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.color = GalleryPalette.jadeMid
                spinner.startAnimating()

                let label = UILabel()
                label.text = "正在搜索同一 Wi-Fi 下的电脑…"
                label.font = GalleryTypography.bodyStrong
                label.textColor = GalleryPalette.inkPrimary
                label.numberOfLines = 0

                let row = UIStackView(arrangedSubviews: [spinner, label])
                row.axis = .horizontal
                row.alignment = .center
                row.spacing = 10

                let hint = UILabel()
                hint.text = "请确保 Mac 端已开启 Cicada 后台服务与「同网直连」，或直接点击上方扫码连接。"
                hint.font = GalleryTypography.caption
                hint.textColor = GalleryPalette.inkSecondary
                hint.numberOfLines = 0

                vbox.addArrangedSubview(row)
                vbox.addArrangedSubview(hint)
            }

            NSLayoutConstraint.activate([
                vbox.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
                vbox.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
                vbox.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
                vbox.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
            ])
            discoveredStack.addArrangedSubview(card)
            return
        }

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
                self.otpCard.isHidden = false
                self.navigationController?.sheetPresentationController?.animateChanges {
                    self.navigationController?.sheetPresentationController?.selectedDetentIdentifier = .large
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
        if isPairingInFlight {
            cancelInFlightPairing()
        }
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
        if isPairingInFlight {
            cancelInFlightPairing()
        }
        isPairingInFlight = true
        otpSubmitButton?.isEnabled = false
        uriSubmitButton?.isEnabled = false
        cancelPairingButton.isHidden = false
        pairingSpinner.startAnimating()
        statusLabel.text = "请在电脑上点击「允许连接」…"
        statusLabel.textColor = GalleryPalette.inkPrimary

        pairingTask?.cancel()
        pairingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var resolvedFallback = fallbackEndpoint
            // 冷启动深链可能不含 lan= 且首帧 Bonjour 尚未回调：短等最多 1.8s 发现同网 Mac。
            if pass.lanEndpoint == nil && pass.vpnEndpoint == nil && resolvedFallback == nil {
                for _ in 0 ..< 6 {
                    if let matched = self.pairingManager.discoveredDevices.first(where: { $0.deviceId == pass.deviceId })?.lanEndpoint {
                        resolvedFallback = matched
                        break
                    }
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    guard !Task.isCancelled else { return }
                }
            }
            let result = await self.pairingManager.completePairingWithMetadata(pass: pass) { payload in
                await self.pairingClient.confirmWithMetadata(pass: payload, fallbackEndpoint: resolvedFallback)
            }
            guard !Task.isCancelled else { return }
            self.isPairingInFlight = false
            self.otpSubmitButton?.isEnabled = true
            self.uriSubmitButton?.isEnabled = true
            self.cancelPairingButton.isHidden = true
            self.pairingSpinner.stopAnimating()
            switch result {
            case let .success(record):
                self.statusLabel.text = "已连接 \(record.displayName)"
                self.statusLabel.textColor = GalleryPalette.jadeText
                self.otpCard.isHidden = true
                self.reloadDiscoveredList()
                // 先停止雷达页自身 Bonjour 浏览器，再通知主界面刷新，避免双 NWBrowser 竞态。
                self.browser?.stop()
                self.browser = nil
                self.onPaired()
                try? await Task.sleep(nanoseconds: 550_000_000)
                if !Task.isCancelled {
                    self.dismiss(animated: true)
                }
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
    private var isProbing = false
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
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "关闭",
            style: .plain,
            target: self,
            action: #selector(dismissSelf)
        )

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

    @objc private func dismissSelf() {
        dismiss(animated: true)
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
            ("同网直连", device.lanEndpoint?.host ?? "未发现", device.activeRoute == .lan && device.isOnline, (device.activeRoute == .lan && device.isOnline) ? (device.latencyMs.map { "\($0)ms" } ?? "在线") : "待命"),
        ]
        if let vpnHost = device.vpnEndpoint?.host {
            channels.append(
                ("专网直连", vpnHost, device.activeRoute == .vpn && device.isOnline, (device.activeRoute == .vpn && device.isOnline) ? (device.latencyMs.map { "\($0)ms" } ?? "在线") : "待命")
            )
        }
        channels.append(
            ("远程连接", device.relayEndpoint?.host ?? "未设置", device.activeRoute == .relay && device.isOnline, (device.activeRoute == .relay && device.isOnline) ? (device.latencyMs.map { "\($0)ms" } ?? "在线") : "待命")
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
        guard !isProbing, let device = client.directory.activeDevice else { return }
        isProbing = true
        client.routeSelector.invalidateStickyRoute(deviceId: device.deviceId)
        probeStatusLabel.text = "正在检测连接…"
        probeStatusLabel.textColor = GalleryPalette.inkSecondary
        Task { [weak self] in
            guard let self else { return }
            let res = await self.client.execute(ControlCommandRequest(deviceId: device.deviceId, command: "status"))
            await MainActor.run {
                self.isProbing = false
                switch res {
                case let .success(output):
                    if output.response.ok {
                        let ms = output.response.latencyMs ?? output.route.latencyMs
                        self.probeStatusLabel.text = "连接正常 · \(output.route.channel.label) \(ms)ms"
                        self.probeStatusLabel.textColor = GalleryPalette.jadeText
                    } else {
                        self.probeStatusLabel.text = output.response.error ?? output.response.message ?? "连接检测未通过"
                        self.probeStatusLabel.textColor = GalleryPalette.crimson
                    }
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
        } else if let normalizedURL = RelayEndpointNormalizer.normalize(raw) {
            relayField.text = normalizedURL.absoluteString
            client.directory.update(deviceId: device.deviceId) { $0.relayEndpoint = normalizedURL }
            client.routeSelector.invalidateStickyRoute(deviceId: device.deviceId)
            probeStatusLabel.text = "远程地址已保存"
            probeStatusLabel.textColor = GalleryPalette.jadeText
        } else {
            probeStatusLabel.text = "请输入有效的 https:// 远程地址（iOS 远程连接需使用 HTTPS）"
            probeStatusLabel.textColor = GalleryPalette.crimson
            return
        }
        relayField.resignFirstResponder()
        renderChannels()
        onUpdated?()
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
