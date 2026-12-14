#if canImport(UIKit)
import CicadaClientCore
import UIKit

/// Cicada iOS 画廊空间硬件工作台主界面（原生 UIKit · 蝉翼翡翠青品牌色系 · 无底部调试 Dock 干扰）。
public final class WorkbenchViewController: UIViewController, UIAdaptivePresentationControllerDelegate {
    private let client: CicadaControlClient
    private let pairingManager: PairingManager

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()

    // Header
    private let titleLabel = UILabel()
    private let routeBadgeButton = UIButton(type: .system)
    private let addDeviceButton = UIButton(type: .system)

    // Frameless Hardware Hero Stage
    private let heroContainer = UIControl()
    private let heroImageView = UIImageView()
    private let heroDeviceNameLabel = UILabel()
    private let heroSubtitlePill = UILabel()

    // Lease & Protection Controls
    private let leaseValueLabel = UILabel()
    private let leaseMinutesBadge = UILabel()
    private let leaseSlider = GalleryLeaseSlider()
    private let protectionSegment = GallerySegmentedControl(
        items: [
            GallerySegmentItem(title: "常亮", symbolName: "sun.max.fill"),
            GallerySegmentItem(title: "幕帘", symbolName: "sparkles"),
            GallerySegmentItem(title: "锁屏", symbolName: "lock.shield.fill"),
        ],
        height: 52
    )
    private let slideToLockView = SlideToLockView()

    // 2x2 Fleet Ceramic Bento Grid
    private let fleetTitleLabel = UILabel()
    private let fleetGridStack = UIStackView()

    // Toast Feedback
    private let toastLabel = UILabel()
    private let refreshControl = UIRefreshControl()
    private var toastHideWorkItem: DispatchWorkItem?

    private let haptic = UIImpactFeedbackGenerator(style: .medium)
    private var bonjourBrowser: BonjourDeviceBrowser?
    private var foregroundObserver: NSObjectProtocol?

    public init(client: CicadaControlClient, pairingManager: PairingManager) {
        self.client = client
        self.pairingManager = pairingManager
        super.init(nibName: nil, bundle: nil)
    }

    deinit {
        bonjourBrowser?.stop()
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
        navigationController?.setNavigationBarHidden(true, animated: false)
        buildHierarchy()
        bindActions()
        startBonjourEndpointRefresher()
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.startBonjourEndpointRefresher()
            self?.syncActiveDeviceStatusSilently()
        }
        reloadFromDirectory()
    }

    /// 仅对已配对且公钥指纹一致的 Mac 自动刷新 Bonjour 广播的最新局域网端口（绝不自动信任未知设备）。
    private func startBonjourEndpointRefresher() {
        let browser = BonjourDeviceBrowser(pairingManager: pairingManager) { [weak self] discovered in
            DispatchQueue.main.async {
                guard let self else { return }
                var didUpdateActive = false
                for item in discovered {
                    let newEndpoint = item.lanEndpoint
                    guard let existing = self.client.directory.device(for: item.deviceId),
                          RouteSelector.fingerprintMatches(
                              expected: existing.publicKeyFingerprint,
                              observed: item.publicKeyFingerprint
                          ),
                          existing.lanEndpoint != newEndpoint
                    else { continue }
                    self.client.directory.update(deviceId: item.deviceId) {
                        $0.lanEndpoint = newEndpoint
                    }
                    self.client.routeSelector.invalidateStickyRoute(deviceId: item.deviceId)
                    if self.client.directory.activeDevice?.deviceId == item.deviceId {
                        didUpdateActive = true
                    }
                }
                if didUpdateActive {
                    self.reloadFromDirectory()
                    self.syncActiveDeviceStatusSilently()
                }
            }
        }
        bonjourBrowser = browser
        browser.start()
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        reloadFromDirectory()
        syncActiveDeviceStatusSilently()
    }

    private func buildHierarchy() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.delaysContentTouches = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInset = UIEdgeInsets(top: 10, left: 0, bottom: 34, right: 0)
        scrollView.refreshControl = refreshControl
        view.addSubview(scrollView)

        contentStack.axis = .vertical
        contentStack.spacing = 17
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        toastLabel.translatesAutoresizingMaskIntoConstraints = false
        toastLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        toastLabel.textColor = .white
        toastLabel.backgroundColor = GalleryPalette.jadeDeep
        toastLabel.textAlignment = .center
        toastLabel.numberOfLines = 2
        toastLabel.layer.cornerRadius = 19
        toastLabel.layer.cornerCurve = .continuous
        toastLabel.clipsToBounds = true
        toastLabel.alpha = 0
        toastLabel.isUserInteractionEnabled = false
        view.addSubview(toastLabel)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 22),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -22),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),

            toastLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toastLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            toastLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -48),
            toastLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 38),
        ])

        contentStack.addArrangedSubview(makeHeaderRow())
        contentStack.addArrangedSubview(makeHeroStage())
        contentStack.addArrangedSubview(makeLeaseControlCard())
        contentStack.addArrangedSubview(makeProtectionSection())
        contentStack.addArrangedSubview(makeFleetSection())
    }

    private func makeHeaderRow() -> UIView {
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10

        let brandAttr = NSMutableAttributedString(
            string: "cicada.",
            attributes: [
                .font: UIFont.systemFont(ofSize: 25, weight: .bold),
                .kern: -0.9,
                .foregroundColor: GalleryPalette.inkPrimary,
            ]
        )
        titleLabel.attributedText = brandAttr

        var routeConfig = UIButton.Configuration.filled()
        routeConfig.cornerStyle = .capsule
        routeConfig.baseForegroundColor = GalleryPalette.jadeMid
        routeConfig.baseBackgroundColor = GalleryPalette.elevatedCard
        routeConfig.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12)
        routeConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var copy = incoming
            copy.font = .monospacedSystemFont(ofSize: 11.5, weight: .semibold)
            return copy
        }
        routeBadgeButton.configuration = routeConfig
        routeBadgeButton.layer.shadowColor = UIColor.black.cgColor
        routeBadgeButton.layer.shadowOpacity = 0.06
        routeBadgeButton.layer.shadowRadius = 10
        routeBadgeButton.layer.shadowOffset = CGSize(width: 0, height: 4)
        GalleryStyle.attachTactileFeedback(to: routeBadgeButton, pressedScale: 0.94)

        var addConfig = UIButton.Configuration.filled()
        addConfig.cornerStyle = .capsule
        addConfig.baseBackgroundColor = GalleryPalette.jadeMid
        addConfig.baseForegroundColor = .white
        addConfig.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold))
        addDeviceButton.configuration = addConfig
        addDeviceButton.accessibilityLabel = "添加"
        addDeviceButton.layer.shadowColor = GalleryPalette.jadeDeep.cgColor
        addDeviceButton.layer.shadowOpacity = 0.28
        addDeviceButton.layer.shadowRadius = 10
        addDeviceButton.layer.shadowOffset = CGSize(width: 0, height: 4)
        addDeviceButton.widthAnchor.constraint(equalToConstant: 38).isActive = true
        addDeviceButton.heightAnchor.constraint(equalToConstant: 38).isActive = true
        GalleryStyle.attachTactileFeedback(to: addDeviceButton, pressedScale: 0.90, hapticStyle: .medium)

        row.addArrangedSubview(titleLabel)
        row.addArrangedSubview(UIView())
        row.addArrangedSubview(routeBadgeButton)
        row.addArrangedSubview(addDeviceButton)
        return row
    }

    private func makeHeroStage() -> UIView {
        heroContainer.backgroundColor = .clear

        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 5
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        heroContainer.addSubview(stack)

        heroImageView.contentMode = .scaleAspectFit
        heroImageView.translatesAutoresizingMaskIntoConstraints = false
        heroImageView.layer.shadowColor = UIColor.black.cgColor
        heroImageView.layer.shadowOpacity = 0.20
        heroImageView.layer.shadowRadius = 26
        heroImageView.layer.shadowOffset = CGSize(width: 0, height: 18)

        heroDeviceNameLabel.font = .systemFont(ofSize: 22, weight: .bold)
        heroDeviceNameLabel.textColor = GalleryPalette.inkPrimary

        heroSubtitlePill.font = .systemFont(ofSize: 12.5, weight: .medium)
        heroSubtitlePill.textColor = GalleryPalette.inkSecondary

        stack.addArrangedSubview(heroImageView)
        stack.setCustomSpacing(10, after: heroImageView)
        stack.addArrangedSubview(heroDeviceNameLabel)
        stack.addArrangedSubview(heroSubtitlePill)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: heroContainer.topAnchor, constant: 2),
            stack.leadingAnchor.constraint(equalTo: heroContainer.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: heroContainer.trailingAnchor, constant: -8),
            stack.bottomAnchor.constraint(equalTo: heroContainer.bottomAnchor, constant: -2),
            heroImageView.heightAnchor.constraint(equalToConstant: 146),
            heroImageView.widthAnchor.constraint(equalTo: stack.widthAnchor, multiplier: 0.84),
        ])

        GalleryStyle.attachTactileFeedback(to: heroContainer, pressedScale: 0.97, hapticStyle: .medium)
        heroContainer.addTarget(self, action: #selector(heroTapped), for: .touchUpInside)
        return heroContainer
    }

    private func makeLeaseControlCard() -> UIView {
        let card = UIView()
        GalleryStyle.applyCardElevation(card, cornerRadius: 24)

        let caption = UILabel()
        caption.text = "工作会话租约"
        caption.font = .systemFont(ofSize: 13, weight: .semibold)
        caption.textColor = GalleryPalette.inkSecondary

        leaseValueLabel.font = .monospacedDigitSystemFont(ofSize: 28, weight: .bold)
        leaseValueLabel.textColor = GalleryPalette.inkPrimary

        leaseMinutesBadge.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        leaseMinutesBadge.textColor = GalleryPalette.jadeMid
        leaseMinutesBadge.text = "防合盖保护"

        let leftStack = UIStackView(arrangedSubviews: [caption, leaseMinutesBadge])
        leftStack.axis = .vertical
        leftStack.spacing = 3

        let header = UIStackView(arrangedSubviews: [leftStack, UIView(), leaseValueLabel])
        header.axis = .horizontal
        header.alignment = .center

        let vbox = UIStackView(arrangedSubviews: [header, leaseSlider])
        vbox.axis = .vertical
        vbox.spacing = 14
        vbox.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(vbox)

        NSLayoutConstraint.activate([
            vbox.topAnchor.constraint(equalTo: card.topAnchor, constant: 18),
            vbox.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            vbox.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
            vbox.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -18),
        ])
        return card
    }

    private func makeProtectionSection() -> UIView {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12

        slideToLockView.isHidden = true

        stack.addArrangedSubview(protectionSegment)
        stack.addArrangedSubview(slideToLockView)
        return stack
    }

    private func makeFleetSection() -> UIView {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12

        fleetTitleLabel.text = "已授权 Mac 矩阵"
        fleetTitleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        fleetTitleLabel.textColor = GalleryPalette.inkSecondary

        fleetGridStack.axis = .vertical
        fleetGridStack.spacing = 12

        stack.addArrangedSubview(fleetTitleLabel)
        stack.addArrangedSubview(fleetGridStack)
        return stack
    }

    private func bindActions() {
        routeBadgeButton.addTarget(self, action: #selector(presentRouteSheet), for: .touchUpInside)
        addDeviceButton.addTarget(self, action: #selector(presentPairingSheet), for: .touchUpInside)
        refreshControl.addTarget(self, action: #selector(handlePullToRefresh), for: .valueChanged)

        leaseSlider.onValueChanged = { [weak self] minutes in
            self?.updateLeaseDisplay(minutes: minutes)
        }
        leaseSlider.onValueCommitted = { [weak self] minutes in
            self?.commitLeaseMinutes(minutes)
        }

        protectionSegment.onSelectionChanged = { [weak self] index in
            self?.handleProtectionModeSelection(index)
        }

        slideToLockView.onConfirmed = { [weak self] in
            self?.dispatchCommand("lock", isHighRisk: true)
        }
    }

    @objc private func heroTapped() {
        if client.directory.activeDevice != nil {
            openActiveDeviceDetail()
        } else {
            presentPairingSheet()
        }
    }

    private func updateLeaseDisplay(minutes: Int) {
        let hours = minutes / 60
        let mins = minutes % 60
        leaseValueLabel.text = String(format: "%02d:%02d", hours, mins)
        let activeForm = client.directory.activeDevice?.formFactor ?? .macBookPro
        let guardWord = (activeForm == .macStudio || activeForm == .macMini) ? "防休眠保护" : "防合盖保护"
        leaseMinutesBadge.text = "\(minutes) 分钟 · \(guardWord)"
    }

    public func reloadFromDirectory() {
        let active = client.directory.activeDevice
        if let active {
            heroImageView.image = HardwareCutoutLoader.image(for: active.formFactor)
            heroDeviceNameLabel.text = active.displayName
            let statusText = active.isOnline ? "在线 · \(active.protectionMode.label)" : "离线（fail-fast）"
            heroSubtitlePill.text = "\(active.formFactor.displayLabel) · \(statusText)"

            var config = routeBadgeButton.configuration
            let msSuffix = active.latencyMs.map { " \($0)ms" } ?? ""
            config?.title = "● \(active.activeRoute.label)\(msSuffix)"
            config?.baseForegroundColor = active.isOnline ? GalleryPalette.jadeMid : GalleryPalette.amber
            routeBadgeButton.configuration = config

            let clampedMinutes = min(max(active.leaseMinutes, 30), 240)
            leaseSlider.setMinutes(clampedMinutes, animated: false)
            updateLeaseDisplay(minutes: clampedMinutes)

            let modeIdx = ProtectionVisualMode.allCases.firstIndex(of: active.protectionMode) ?? 0
            protectionSegment.setSelectedIndex(modeIdx, animated: false)
            slideToLockView.isHidden = active.protectionMode != .systemLock
        } else {
            let symbolConfig = UIImage.SymbolConfiguration(pointSize: 78, weight: .ultraLight)
            heroImageView.image = UIImage(systemName: "macbook", withConfiguration: symbolConfig)
            heroImageView.tintColor = GalleryPalette.inkSecondary
            heroDeviceNameLabel.text = "尚未配对 Mac"
            heroSubtitlePill.text = "轻点机身或右上角 + 完成配对"
            var config = routeBadgeButton.configuration
            config?.title = "未配对"
            config?.baseForegroundColor = GalleryPalette.inkSecondary
            routeBadgeButton.configuration = config
            leaseValueLabel.text = "--:--"
            leaseMinutesBadge.text = "配对后启用租约"
            slideToLockView.isHidden = true
        }

        rebuildFleetGrid()
    }

    private func rebuildFleetGrid() {
        fleetGridStack.arrangedSubviews.forEach { view in
            fleetGridStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let devices = client.directory.allDevices
        if devices.isEmpty {
            let emptyCard = UIView()
            GalleryStyle.applyCardElevation(emptyCard, cornerRadius: 20)
            let label = UILabel()
            label.text = "还没有已授权的 Mac，轻点右上角 + 扫码或通过局域网雷达配对"
            label.font = .systemFont(ofSize: 13, weight: .medium)
            label.textColor = GalleryPalette.inkSecondary
            label.numberOfLines = 0
            label.textAlignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            emptyCard.addSubview(label)
            NSLayoutConstraint.activate([
                label.topAnchor.constraint(equalTo: emptyCard.topAnchor, constant: 20),
                label.leadingAnchor.constraint(equalTo: emptyCard.leadingAnchor, constant: 18),
                label.trailingAnchor.constraint(equalTo: emptyCard.trailingAnchor, constant: -18),
                label.bottomAnchor.constraint(equalTo: emptyCard.bottomAnchor, constant: -20),
            ])
            fleetGridStack.addArrangedSubview(emptyCard)
            return
        }

        let activeId = client.directory.activeDevice?.deviceId
        var index = 0
        while index < devices.count {
            let row = UIStackView()
            row.axis = .horizontal
            row.distribution = .fillEqually
            row.spacing = 12

            for offset in 0 ..< 2 {
                if index + offset < devices.count {
                    let device = devices[index + offset]
                    row.addArrangedSubview(makeFleetTile(device: device, isSelected: device.deviceId == activeId))
                } else {
                    row.addArrangedSubview(UIView())
                }
            }
            fleetGridStack.addArrangedSubview(row)
            index += 2
        }
    }

    private func makeFleetTile(device: MacDeviceRecord, isSelected: Bool) -> UIView {
        let tile = UIControl()
        GalleryStyle.applyCardElevation(tile, cornerRadius: 22, emphasized: isSelected)
        tile.accessibilityIdentifier = device.deviceId

        let iconBadge = UIView()
        iconBadge.backgroundColor = isSelected ? GalleryPalette.jadeMid : GalleryPalette.recessedTrack
        iconBadge.layer.cornerRadius = 12
        iconBadge.layer.cornerCurve = .continuous
        iconBadge.translatesAutoresizingMaskIntoConstraints = false
        iconBadge.widthAnchor.constraint(equalToConstant: 34).isActive = true
        iconBadge.heightAnchor.constraint(equalToConstant: 34).isActive = true

        let icon = UIImageView(
            image: UIImage(
                systemName: device.formFactor.symbolName,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
            )
        )
        icon.tintColor = isSelected ? .white : GalleryPalette.inkPrimary
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconBadge.addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: iconBadge.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconBadge.centerYAnchor),
        ])

        let dot = UIView()
        dot.backgroundColor = device.isOnline ? GalleryPalette.jadeBright : GalleryPalette.amber
        dot.layer.cornerRadius = 4
        dot.layer.shadowColor = (device.isOnline ? GalleryPalette.jadeBright : GalleryPalette.amber).cgColor
        dot.layer.shadowOpacity = 0.55
        dot.layer.shadowRadius = 5
        dot.layer.shadowOffset = .zero
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 8).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 8).isActive = true

        let topRow = UIStackView(arrangedSubviews: [iconBadge, UIView(), dot])
        topRow.axis = .horizontal
        topRow.alignment = .center

        let name = UILabel()
        name.text = device.displayName
        name.font = .systemFont(ofSize: 15, weight: .semibold)
        name.textColor = GalleryPalette.inkPrimary
        name.lineBreakMode = .byTruncatingTail

        let meta = UILabel()
        meta.text = "\(device.activeRoute.rawValue.uppercased()) · \(device.protectionMode.label)"
        meta.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        meta.textColor = GalleryPalette.inkSecondary

        let progress = UIProgressView(progressViewStyle: .bar)
        progress.progress = Float(min(max(device.testProgressFraction > 0 ? device.testProgressFraction : Double(device.leaseMinutes) / 240.0, 0.08), 1.0))
        progress.progressTintColor = isSelected ? GalleryPalette.jadeMid : GalleryPalette.jadeBright
        progress.trackTintColor = GalleryPalette.recessedTrack
        progress.layer.cornerRadius = 2
        progress.clipsToBounds = true

        let stack = UIStackView(arrangedSubviews: [topRow, name, meta, progress])
        stack.axis = .vertical
        stack.spacing = 6
        stack.setCustomSpacing(12, after: topRow)
        stack.setCustomSpacing(10, after: meta)
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: tile.topAnchor, constant: 15),
            stack.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 15),
            stack.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -15),
            stack.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: -15),
            progress.heightAnchor.constraint(equalToConstant: 4),
        ])

        GalleryStyle.attachTactileFeedback(to: tile, pressedScale: 0.96, hapticStyle: .medium)
        tile.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if self.client.directory.activeDevice?.deviceId == device.deviceId {
                self.openActiveDeviceDetail()
            } else {
                self.client.directory.select(deviceId: device.deviceId)
                self.reloadFromDirectory()
                self.syncActiveDeviceStatusSilently()
            }
        }, for: .touchUpInside)

        return tile
    }

    private func commitLeaseMinutes(_ minutes: Int) {
        guard let device = client.directory.activeDevice else { return }
        let previousMinutes = device.leaseMinutes
        client.directory.update(deviceId: device.deviceId) { $0.leaseMinutes = minutes }
        dispatchCommand("work_session_start", params: ["lease_minutes": String(minutes)]) { [weak self] in
            self?.client.directory.update(deviceId: device.deviceId) { $0.leaseMinutes = previousMinutes }
        }
    }

    private func handleProtectionModeSelection(_ index: Int) {
        let modes = ProtectionVisualMode.allCases
        guard index >= 0, index < modes.count,
              let device = client.directory.activeDevice
        else { return }
        let previousMode = device.protectionMode
        let selected = modes[index]
        client.directory.update(deviceId: device.deviceId) { $0.protectionMode = selected }
        UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0.4) {
            self.slideToLockView.isHidden = selected != .systemLock
            self.contentStack.layoutIfNeeded()
        }

        switch selected {
        case .awake:
            if previousMode == .privacyShield {
                dispatchCommand("privacy_shield_disable") { [weak self] in
                    self?.client.directory.update(deviceId: device.deviceId) { $0.protectionMode = previousMode }
                }
            }
        case .privacyShield:
            dispatchCommand("privacy_shield_enable", params: ["theme": device.shieldTheme.rawValue]) { [weak self] in
                self?.client.directory.update(deviceId: device.deviceId) { $0.protectionMode = previousMode }
            }
        case .systemLock:
            break
        }
        reloadFromDirectory()
    }

    private func dispatchCommand(
        _ command: String,
        params: [String: String] = [:],
        isHighRisk: Bool = false,
        rollback: (() -> Void)? = nil
    ) {
        guard let device = client.directory.activeDevice else { return }
        let request = ControlCommandRequest(deviceId: device.deviceId, command: command, params: params)
        Task { [weak self] in
            guard let self else { return }
            let result = await self.client.execute(request, isHighRisk: isHighRisk)
            await MainActor.run {
                switch result {
                case let .success(output):
                    if output.response.ok {
                        if let msg = output.response.message, !msg.isEmpty {
                            self.showToast(msg, isError: false)
                        }
                    } else {
                        rollback?()
                        self.showToast(output.response.error ?? output.response.message ?? "指令执行失败", isError: true)
                    }
                case let .failure(error):
                    rollback?()
                    self.showToast(Self.describe(error), isError: true)
                }
                self.reloadFromDirectory()
            }
        }
    }

    private func syncActiveDeviceStatusSilently() {
        guard let device = client.directory.activeDevice else { return }
        let req = ControlCommandRequest(deviceId: device.deviceId, command: "status")
        Task { [weak self] in
            guard let self else { return }
            _ = await self.client.execute(req)
            await MainActor.run {
                self.reloadFromDirectory()
            }
        }
    }

    @objc private func handlePullToRefresh() {
        guard let device = client.directory.activeDevice else {
            refreshControl.endRefreshing()
            return
        }
        let req = ControlCommandRequest(deviceId: device.deviceId, command: "status")
        Task { [weak self] in
            guard let self else { return }
            let result = await self.client.execute(req)
            await MainActor.run {
                self.refreshControl.endRefreshing()
                switch result {
                case let .success(output):
                    self.showToast(output.response.message ?? "已刷新状态", isError: !output.response.ok)
                case let .failure(error):
                    self.showToast(Self.describe(error), isError: true)
                }
                self.reloadFromDirectory()
            }
        }
    }

    private func showToast(_ text: String, isError: Bool) {
        toastHideWorkItem?.cancel()
        toastLabel.text = "   \(text)   "
        toastLabel.backgroundColor = isError ? GalleryPalette.crimson : GalleryPalette.jadeDeep
        toastLabel.textColor = .white
        UIView.animate(withDuration: 0.22) {
            self.toastLabel.alpha = 1
        }
        let work = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.25) {
                self?.toastLabel.alpha = 0
            }
        }
        toastHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8, execute: work)
    }

    private static func describe(_ error: ControlTransportError) -> String {
        error.localizedChineseDescription
    }

    public func presentPairingSheet(prefilledURI: String? = nil) {
        let sheet = PairingRadarSheetViewController(
            pairingManager: pairingManager,
            prefilledURI: prefilledURI
        ) { [weak self] in
            self?.reloadFromDirectory()
        }
        presentDetentSheet(sheet)
    }

    @objc private func openActiveDeviceDetail() {
        guard let device = client.directory.activeDevice else { return }
        let detail = DeviceDetailViewController(deviceId: device.deviceId, client: client, pairingManager: pairingManager)
        navigationController?.pushViewController(detail, animated: true)
    }

    @objc private func presentPairingSheet() {
        presentPairingSheet(prefilledURI: nil)
    }

    @objc private func presentRouteSheet() {
        let sheet = RouteSheetViewController(client: client) { [weak self] in
            self?.reloadFromDirectory()
        }
        presentDetentSheet(sheet)
    }

    private func presentDetentSheet(_ controller: UIViewController) {
        let nav = UINavigationController(rootViewController: controller)
        nav.modalPresentationStyle = .pageSheet
        nav.presentationController?.delegate = self
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 30
        }
        present(nav, animated: true)
    }

    public func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        reloadFromDirectory()
    }
}
#endif
