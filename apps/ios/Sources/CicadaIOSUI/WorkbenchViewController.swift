#if canImport(UIKit)
import CicadaClientCore
import UIKit

extension ControlCommandResponse {
    func lidGuardWarning(for device: MacDeviceRecord?) -> String? {
        guard device?.formFactor == .macBookPro, data?["sleep_hold_state"] == "unavailable" else { return nil }
        return "已保持唤醒，防合盖服务未就绪，请在 Mac 上开启防合盖"
    }

    /// 成功响应已包含最新状态字段或已由确定性乐观更新覆盖时，跳过多余的紧随 `status` 轮询往返。
    func requiresFollowUpStatusSync(for command: String) -> Bool {
        guard ok else { return true }
        switch command {
        case "work_session_start", "work_session_stop":
            return data?["lease_remaining_sec"] == nil && data?["lid_guard_active"] == nil
        case "sleep_displays":
            return data?["away_mode"] == nil && data?["sentry_state"] == nil
        case "lock", "privacy_shield_enable", "privacy_shield_disable",
             "sentry_start", "sentry_stop", "sentry_unlock":
            return false
        default:
            return true
        }
    }

    /// 从哨兵控制响应的 `data["state"]` 同步本地守护与告警状态，避免额外拉取 `status`。
    func applySentinelStateIfPresent(to record: inout MacDeviceRecord) {
        guard let raw = data?["state"]?.lowercased() else { return }
        if raw.contains("alarm") || raw.contains("warning") || raw.contains("activity detected")
            || raw.contains("告警") || raw.contains("异常")
        {
            record.sentryArmed = true
            record.sentryAlarming = true
        } else if raw.contains("running") || raw.contains("monitor") || raw.contains("守护") || raw.contains("布防") {
            record.sentryArmed = true
            record.sentryAlarming = false
        } else {
            record.sentryArmed = false
            record.sentryAlarming = false
        }
    }
}

/// 只有当前可见页面才刷新。手动切换时优先复核系统锁，慢速连接上的轮询不抢占用户操作。
@MainActor
final class DeviceStatusSync {
    var isVisible = false {
        didSet { if !isVisible { stop() } }
    }

    private var timer: Timer?
    private var request: Task<Void, Never>?
    private var target: String?

    deinit {
        timer?.invalidate()
        request?.cancel()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        cancelRequest()
    }

    func cancelRequest() {
        request?.cancel()
        request = nil
    }

    func updatePolling(for device: MacDeviceRecord?, refresh: @escaping () -> Void) {
        if target != device?.deviceId {
            stop()
            target = device?.deviceId
        }
        guard isVisible, UIApplication.shared.applicationState != .background,
              let device, !device.authorizationExpired else {
            stop()
            return
        }
        let interval: TimeInterval
        switch device.protectionMode {
        case .systemLock: interval = 3
        case .privacyShield: interval = 5
        case .awake where device.sentryArmed || device.sentryAlarming || device.leaseMinutes > 0 || device.continuousProtection || device.lidCloseGuardEnabled: interval = 10
        case .awake: interval = 15
        }
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in refresh() }
    }

    func refresh(
        _ client: CicadaControlClient, deviceId: String, userInitiated: Bool = false,
        completion: @escaping (Result<ControlExecutionOutput, ControlTransportError>) -> Void
    ) {
        guard isVisible, UIApplication.shared.applicationState != .background else { return }
        if userInitiated || target != deviceId { cancelRequest() }
        guard request == nil else { return }
        target = deviceId
        request = Task { [weak self] in
            let result = await client.execute(ControlCommandRequest(deviceId: deviceId, command: "status"))
            guard let self, !Task.isCancelled else { return }
            self.request = nil
            completion(result)
        }
    }

    func recheckLock(
        _ client: CicadaControlClient, deviceId: String,
        completion: @escaping (String?) -> Void
    ) {
        refresh(client, deviceId: deviceId, userInitiated: true) { result in
            switch result {
            case .failure(let error):
                completion(error.localizedChineseDescription)
            case .success(let output):
                let response = output.response
                guard response.ok else {
                    completion(response.error ?? response.message ?? "暂时无法确认电脑状态，请重试")
                    return
                }
                guard let raw = response.data?["away_mode"], let mode = ProtectionVisualMode(rawValue: raw) else {
                    completion("暂时无法确认电脑状态，请重试")
                    return
                }
                completion(mode == .systemLock ? "电脑处于系统锁屏状态，需在电脑端验证身份解锁" : nil)
            }
        }
    }
}

/// Cicada iOS 画廊空间硬件工作台主界面（原生 UIKit · 蝉翼翡翠青品牌色系 · 无底部调试 Dock 干扰）。
public final class WorkbenchViewController: UIViewController, UIAdaptivePresentationControllerDelegate, UICollectionViewDelegate {
    private enum WorkbenchSection: Int, Hashable {
        case header
        case fleet
    }

    private enum WorkbenchItem: Hashable {
        case controls
        case emptyFleet
        case device(String)
    }

    fileprivate struct FleetTileViewModel: Equatable {
        let deviceId: String
        let displayName: String
        let formFactor: MacFormFactor
        let isSelected: Bool
        let isOnline: Bool
        let authorizationExpired: Bool
        let sentryArmed: Bool
        let sentryAlarming: Bool
        let activeRoute: RouteChannel
        let protectionMode: ProtectionVisualMode
        let leaseProgress: Float
        let isActivelyHolding: Bool
        let isContinuous: Bool

        init(device: MacDeviceRecord, isSelected: Bool) {
            self.deviceId = device.deviceId
            self.displayName = device.displayName
            self.formFactor = device.formFactor
            self.isSelected = isSelected
            self.isOnline = device.isOnline
            self.authorizationExpired = device.authorizationExpired
            self.sentryArmed = device.sentryArmed
            self.sentryAlarming = device.sentryAlarming
            self.activeRoute = device.activeRoute
            self.protectionMode = device.protectionMode
            let continuous = device.isOnline && (device.continuousProtection || (device.leaseMinutes == 0 && device.lidCloseGuardEnabled))
            let holding = device.isOnline && (device.leaseMinutes > 0 || continuous)
            self.isContinuous = continuous
            self.isActivelyHolding = holding
            self.leaseProgress = continuous
                ? 1.0
                : (holding ? Float(min(max(Double(device.leaseMinutes) / 240.0, 0.08), 1.0)) : 0.0)
        }
    }

    private enum RouteBadgeStyle: Equatable {
        case expired
        case alarming
        case online
        case offline
        case disconnected
    }

    private let client: CicadaControlClient
    private let pairingManager: PairingManager

    private lazy var collectionView: UICollectionView = {
        let view = UICollectionView(frame: .zero, collectionViewLayout: makeCollectionLayout())
        view.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = .clear
        view.alwaysBounceVertical = true
        view.delaysContentTouches = false
        view.showsVerticalScrollIndicator = false
        view.contentInset = UIEdgeInsets(top: 12, left: 0, bottom: 36, right: 0)
        view.selfSizingInvalidation = .enabledIncludingConstraints
        view.delegate = self
        return view
    }()
    private var dataSource: UICollectionViewDiffableDataSource<WorkbenchSection, WorkbenchItem>!
    private let contentStack = UIStackView()

    // Header
    private let titleLabel = UILabel()
    private let routeBadgeButton = ShadowPathButton(type: .system)
    private let addDeviceButton = ShadowPathButton(type: .system)

    // Frameless Hardware Hero Stage
    private let heroContainer = UIControl()
    private let heroImageView = UIImageView()
    private let heroDeviceNameLabel = UILabel()
    private let heroSubtitlePill = UILabel()

    // Active Sentry Alarm Banner (Home Screen Disarm CTA)
    private let alarmBannerControl = UIControl()
    private let alarmBannerTitleLabel = UILabel()
    private let alarmBannerSubtitleLabel = UILabel()

    // Lease & Protection Controls
    private let leaseCard = GalleryCardView(cornerRadius: GalleryMetrics.Radius.xl)
    private let leaseCaptionLabel = UILabel()
    private let leaseValueLabel = UILabel()
    private let leaseInfinityGlyph = GalleryInfinityGlyphView()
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

    // Toast Feedback
    private let toastContainer = UIView()
    private let toastDot = UIView()
    private let toastLabel = UILabel()
    private let refreshControl = UIRefreshControl()
    private var toastHideWorkItem: DispatchWorkItem?
    private var lastToastShadowBounds: CGRect = .zero

    private let haptic = UIImpactFeedbackGenerator(style: .medium)
    private var bonjourBrowser: BonjourDeviceBrowser?
    private var foregroundObserver: NSObjectProtocol?
    private var backgroundObserver: NSObjectProtocol?
    private var showingLockConfirmation = false
    private let statusSync = DeviceStatusSync()
    private var domainEpochs: [String: UInt64] = [:]

    // Incremental render & lifecycle deduplication caches
    private var displayedFormFactor: MacFormFactor?
    private var isShowingEmptyHero = false
    private var lastRouteBadgeTitle: String?
    private var lastRouteBadgeStyle: RouteBadgeStyle?
    private var hasAppliedInitialSnapshot = false
    private var isShowingEmptyFleet = true
    private var currentFleetOrder: [String] = []
    private var currentFleetViewModels: [String: FleetTileViewModel] = [:]
    private var needsReloadOnAppear = false
    private var didActivateOnce = false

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
        if let backgroundObserver {
            NotificationCenter.default.removeObserver(backgroundObserver)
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
        configureDataSource()
        bindActions()
        startBonjourEndpointRefresher()
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            if !self.didActivateOnce {
                self.didActivateOnce = true
                self.startBonjourEndpointRefresher()
                return
            }
            self.client.routeSelector.invalidateAllRoutes()
            self.startBonjourEndpointRefresher()
            self.leaseSlider.setAmbientAnimationsActive(true)
            self.syncActiveDeviceStatusSilently()
        }
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.statusSync.stop()
                self?.leaseSlider.setAmbientAnimationsActive(false)
            }
            self?.refreshControl.endRefreshing()
            self?.bonjourBrowser?.stop()
            self?.bonjourBrowser = nil
        }
        reloadFromDirectory()
        needsReloadOnAppear = false
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if toastContainer.bounds.width > 0,
           toastContainer.bounds.height > 0,
           toastContainer.bounds != lastToastShadowBounds
        {
            lastToastShadowBounds = toastContainer.bounds
            toastContainer.layer.shadowPath = UIBezierPath(
                roundedRect: toastContainer.bounds,
                cornerRadius: toastContainer.layer.cornerRadius
            ).cgPath
        }
    }

    /// 仅对已配对且公钥指纹一致的 Mac 自动刷新 Bonjour 广播的最新局域网端口（绝不自动信任未知设备）。
    private func startBonjourEndpointRefresher(forceRestart: Bool = false) {
        if !forceRestart, let existing = bonjourBrowser, existing.isScanning, existing.currentState == .scanning {
            return
        }
        bonjourBrowser?.stop()
        bonjourBrowser = nil
        let browser = BonjourDeviceBrowser(pairingManager: pairingManager, onDevicesChanged: { [weak self] discovered in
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
        })
        bonjourBrowser = browser
        browser.start()
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        statusSync.isVisible = true
        leaseSlider.setAmbientAnimationsActive(true)
        if needsReloadOnAppear {
            needsReloadOnAppear = false
            reloadFromDirectory()
        }
        syncActiveDeviceStatusSilently()
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        statusSync.isVisible = false
        leaseSlider.setAmbientAnimationsActive(false)
        needsReloadOnAppear = true
        refreshControl.endRefreshing()
    }

    private func makeCollectionLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [weak self] sectionIndex, layoutEnv in
            guard let sectionKind = WorkbenchSection(rawValue: sectionIndex) else { return nil }
            switch sectionKind {
            case .header:
                let itemSize = NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1.0),
                    heightDimension: .estimated(560)
                )
                let item = NSCollectionLayoutItem(layoutSize: itemSize)
                let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
                let section = NSCollectionLayoutSection(group: group)
                section.contentInsets = NSDirectionalEdgeInsets(
                    top: 0,
                    leading: GalleryMetrics.screenMargin,
                    bottom: GalleryMetrics.Spacing.s2,
                    trailing: GalleryMetrics.screenMargin
                )
                return section

            case .fleet:
                if self?.isShowingEmptyFleet == true {
                    let itemSize = NSCollectionLayoutSize(
                        widthDimension: .fractionalWidth(1.0),
                        heightDimension: .estimated(64)
                    )
                    let item = NSCollectionLayoutItem(layoutSize: itemSize)
                    let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
                    let section = NSCollectionLayoutSection(group: group)
                    section.contentInsets = NSDirectionalEdgeInsets(
                        top: 0,
                        leading: GalleryMetrics.screenMargin,
                        bottom: 0,
                        trailing: GalleryMetrics.screenMargin
                    )
                    return section
                }

                let rowHeight = FleetDeviceCell.preferredHeight(for: layoutEnv.traitCollection)
                let itemSize = NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(0.5),
                    heightDimension: .fractionalHeight(1.0)
                )
                let item = NSCollectionLayoutItem(layoutSize: itemSize)
                let groupSize = NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1.0),
                    heightDimension: .absolute(rowHeight)
                )
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: groupSize,
                    repeatingSubitem: item,
                    count: 2
                )
                group.interItemSpacing = .fixed(GalleryMetrics.Spacing.s3)
                let section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = GalleryMetrics.Spacing.s3
                section.contentInsets = NSDirectionalEdgeInsets(
                    top: 0,
                    leading: GalleryMetrics.screenMargin,
                    bottom: 0,
                    trailing: GalleryMetrics.screenMargin
                )
                return section
            }
        }
    }

    private func configureDataSource() {
        let headerRegistration = UICollectionView.CellRegistration<WorkbenchHeaderCell, Void> { [weak self] cell, _, _ in
            guard let self else { return }
            cell.host(self.contentStack)
        }
        let emptyRegistration = UICollectionView.CellRegistration<FleetEmptyCell, Void> { _, _, _ in }
        let deviceRegistration = UICollectionView.CellRegistration<FleetDeviceCell, String> { [weak self] cell, _, deviceId in
            guard let self, let viewModel = self.currentFleetViewModels[deviceId] else { return }
            cell.configure(with: viewModel)
        }

        dataSource = UICollectionViewDiffableDataSource<WorkbenchSection, WorkbenchItem>(
            collectionView: collectionView
        ) { collectionView, indexPath, item in
            switch item {
            case .controls:
                return collectionView.dequeueConfiguredReusableCell(using: headerRegistration, for: indexPath, item: ())
            case .emptyFleet:
                return collectionView.dequeueConfiguredReusableCell(using: emptyRegistration, for: indexPath, item: ())
            case let .device(deviceId):
                return collectionView.dequeueConfiguredReusableCell(using: deviceRegistration, for: indexPath, item: deviceId)
            }
        }
    }

    private func buildHierarchy() {
        collectionView.refreshControl = refreshControl
        view.addSubview(collectionView)

        contentStack.axis = .vertical
        contentStack.spacing = GalleryMetrics.Spacing.s3
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        toastContainer.translatesAutoresizingMaskIntoConstraints = false
        toastContainer.backgroundColor = GalleryPalette.jadeDeep
        toastContainer.layer.cornerRadius = 20
        toastContainer.layer.cornerCurve = .continuous
        toastContainer.layer.shadowColor = UIColor.black.cgColor
        toastContainer.layer.shadowOpacity = 0.22
        toastContainer.layer.shadowRadius = 14
        toastContainer.layer.shadowOffset = CGSize(width: 0, height: 6)
        toastContainer.alpha = 0
        toastContainer.isUserInteractionEnabled = false
        view.addSubview(toastContainer)

        toastDot.translatesAutoresizingMaskIntoConstraints = false
        toastDot.backgroundColor = GalleryPalette.jadeBright
        toastDot.layer.cornerRadius = 3
        toastDot.widthAnchor.constraint(equalToConstant: 6).isActive = true
        toastDot.heightAnchor.constraint(equalToConstant: 6).isActive = true

        toastLabel.font = GalleryTypography.caption
        toastLabel.textColor = .white
        toastLabel.textAlignment = .left
        toastLabel.numberOfLines = 2

        let toastRow = UIStackView(arrangedSubviews: [toastDot, toastLabel])
        toastRow.axis = .horizontal
        toastRow.alignment = .center
        toastRow.spacing = GalleryMetrics.Spacing.s2
        toastRow.translatesAutoresizingMaskIntoConstraints = false
        toastContainer.addSubview(toastRow)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            toastContainer.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toastContainer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -GalleryMetrics.Spacing.s4),
            toastContainer.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -40),

            toastRow.topAnchor.constraint(equalTo: toastContainer.topAnchor, constant: 10),
            toastRow.leadingAnchor.constraint(equalTo: toastContainer.leadingAnchor, constant: 16),
            toastRow.trailingAnchor.constraint(equalTo: toastContainer.trailingAnchor, constant: -16),
            toastRow.bottomAnchor.constraint(equalTo: toastContainer.bottomAnchor, constant: -10),
        ])

        let headerRow = makeHeaderRow()
        let heroStage = makeHeroStage()
        let alarmBanner = makeAlarmBanner()
        let leaseCard = makeLeaseControlCard()
        let protectionSection = makeProtectionSection()

        fleetTitleLabel.text = "我的电脑"
        fleetTitleLabel.font = GalleryTypography.sectionHeader
        fleetTitleLabel.textColor = GalleryPalette.inkSecondary

        contentStack.addArrangedSubview(headerRow)
        contentStack.setCustomSpacing(GalleryMetrics.Spacing.s3, after: headerRow)
        contentStack.addArrangedSubview(heroStage)
        contentStack.setCustomSpacing(GalleryMetrics.Spacing.s4, after: heroStage)
        contentStack.addArrangedSubview(alarmBanner)
        contentStack.setCustomSpacing(GalleryMetrics.Spacing.s4, after: alarmBanner)
        contentStack.addArrangedSubview(leaseCard)
        contentStack.setCustomSpacing(GalleryMetrics.Spacing.s3, after: leaseCard)
        contentStack.addArrangedSubview(protectionSection)
        contentStack.setCustomSpacing(GalleryMetrics.Spacing.s6, after: protectionSection)
        contentStack.addArrangedSubview(fleetTitleLabel)
    }

    private func makeHeaderRow() -> UIView {
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = GalleryMetrics.Spacing.s2

        let brandAttr = NSMutableAttributedString(
            string: "cicada.",
            attributes: [
                .font: GalleryTypography.brand,
                .kern: -0.8,
                .foregroundColor: GalleryPalette.inkPrimary,
            ]
        )
        titleLabel.attributedText = brandAttr

        var routeConfig = UIButton.Configuration.filled()
        routeConfig.cornerStyle = .capsule
        routeConfig.baseForegroundColor = GalleryPalette.jadeText
        routeConfig.baseBackgroundColor = GalleryPalette.elevatedCard
        routeConfig.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12)
        routeConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var copy = incoming
            copy.font = GalleryTypography.tabularCaption
            return copy
        }
        routeBadgeButton.configuration = routeConfig
        let updateRouteChrome: (UIButton) -> Void = { btn in
            let traits = btn.traitCollection
            let isDark = traits.userInterfaceStyle == .dark
            btn.layer.borderWidth = 1 / max(1, traits.displayScale)
            btn.layer.borderColor = GalleryPalette.hairline.resolvedColor(with: traits).cgColor
            btn.layer.shadowColor = UIColor.black.cgColor
            btn.layer.shadowOpacity = isDark ? 0.28 : 0.06
            btn.layer.shadowRadius = 10
            btn.layer.shadowOffset = CGSize(width: 0, height: 3)
        }
        routeBadgeButton.layer.cornerRadius = 16
        routeBadgeButton.layer.cornerCurve = .continuous
        routeBadgeButton.shadowCornerRadius = 16
        updateRouteChrome(routeBadgeButton)
        routeBadgeButton.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (btn: UIButton, _) in
            updateRouteChrome(btn)
        }
        GalleryStyle.attachTactileFeedback(to: routeBadgeButton, pressedScale: 0.94)

        var addConfig = UIButton.Configuration.filled()
        addConfig.cornerStyle = .capsule
        addConfig.baseBackgroundColor = GalleryPalette.jadeMid
        addConfig.baseForegroundColor = .white
        addConfig.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold))
        addDeviceButton.configuration = addConfig
        addDeviceButton.accessibilityLabel = "添加电脑"
        addDeviceButton.shadowCornerRadius = 18
        let updateAddShadow: (UIButton) -> Void = { btn in
            let traits = btn.traitCollection
            let isDark = traits.userInterfaceStyle == .dark
            btn.layer.shadowColor = GalleryPalette.jadeDeep.resolvedColor(with: traits).cgColor
            btn.layer.shadowOpacity = isDark ? 0.38 : 0.26
            btn.layer.shadowRadius = 10
            btn.layer.shadowOffset = CGSize(width: 0, height: 4)
        }
        updateAddShadow(addDeviceButton)
        addDeviceButton.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (btn: UIButton, _) in
            updateAddShadow(btn)
        }
        addDeviceButton.widthAnchor.constraint(equalToConstant: 36).isActive = true
        addDeviceButton.heightAnchor.constraint(equalToConstant: 36).isActive = true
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
        stack.spacing = GalleryMetrics.Spacing.s1
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        heroContainer.addSubview(stack)

        heroImageView.contentMode = .scaleAspectFit
        heroImageView.translatesAutoresizingMaskIntoConstraints = false
        let updateHeroShadow: (UIImageView) -> Void = { img in
            let isDark = img.traitCollection.userInterfaceStyle == .dark
            img.layer.shadowColor = UIColor.black.cgColor
            img.layer.shadowOpacity = isDark ? 0.50 : 0.16
            img.layer.shadowRadius = 24
            img.layer.shadowOffset = CGSize(width: 0, height: 14)
        }
        updateHeroShadow(heroImageView)
        heroImageView.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (img: UIImageView, _) in
            updateHeroShadow(img)
        }

        heroDeviceNameLabel.font = GalleryTypography.heroTitle
        heroDeviceNameLabel.adjustsFontForContentSizeCategory = true
        heroDeviceNameLabel.textColor = GalleryPalette.inkPrimary

        heroSubtitlePill.font = GalleryTypography.caption
        heroSubtitlePill.adjustsFontForContentSizeCategory = true
        heroSubtitlePill.textColor = GalleryPalette.inkSecondary

        stack.addArrangedSubview(heroImageView)
        stack.setCustomSpacing(GalleryMetrics.Spacing.s3, after: heroImageView)
        stack.addArrangedSubview(heroDeviceNameLabel)
        stack.addArrangedSubview(heroSubtitlePill)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: heroContainer.topAnchor, constant: 4),
            stack.leadingAnchor.constraint(equalTo: heroContainer.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: heroContainer.trailingAnchor, constant: -8),
            stack.bottomAnchor.constraint(equalTo: heroContainer.bottomAnchor, constant: -4),
            heroImageView.heightAnchor.constraint(equalToConstant: 148),
            heroImageView.widthAnchor.constraint(equalTo: stack.widthAnchor, multiplier: 0.84),
        ])

        GalleryStyle.attachTactileFeedback(to: heroContainer, pressedScale: 0.97, hapticStyle: .medium)
        heroContainer.addTarget(self, action: #selector(heroTapped), for: .touchUpInside)
        return heroContainer
    }

    private func makeAlarmBanner() -> UIView {
        alarmBannerControl.isHidden = true
        alarmBannerControl.backgroundColor = UIColor(red: 0.72, green: 0.11, blue: 0.14, alpha: 1)
        alarmBannerControl.layer.cornerRadius = GalleryMetrics.Radius.lg
        alarmBannerControl.layer.cornerCurve = .continuous
        alarmBannerControl.isAccessibilityElement = true
        alarmBannerControl.accessibilityTraits = .button
        alarmBannerControl.accessibilityLabel = "离席异常告警中，点击解除告警"

        let icon = UIImageView(
            image: UIImage(
                systemName: "bell.and.waves.left.and.right.fill",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
            )
        )
        icon.tintColor = .white
        icon.contentMode = .scaleAspectFit
        icon.setContentHuggingPriority(.required, for: .horizontal)

        alarmBannerTitleLabel.text = "检测到离席异常告警"
        alarmBannerTitleLabel.font = GalleryTypography.cardTitle
        alarmBannerTitleLabel.adjustsFontForContentSizeCategory = true
        alarmBannerTitleLabel.textColor = .white

        alarmBannerSubtitleLabel.text = "点击此处远程静音并解除当前告警"
        alarmBannerSubtitleLabel.font = GalleryTypography.caption
        alarmBannerSubtitleLabel.adjustsFontForContentSizeCategory = true
        alarmBannerSubtitleLabel.textColor = UIColor.white.withAlphaComponent(0.88)
        alarmBannerSubtitleLabel.numberOfLines = 0

        let textCol = UIStackView(arrangedSubviews: [alarmBannerTitleLabel, alarmBannerSubtitleLabel])
        textCol.axis = .vertical
        textCol.spacing = 2

        let ctaPill = UILabel()
        ctaPill.text = "解除"
        ctaPill.font = GalleryTypography.tabularCaption
        ctaPill.textColor = UIColor(red: 0.72, green: 0.11, blue: 0.14, alpha: 1)
        ctaPill.backgroundColor = .white
        ctaPill.textAlignment = .center
        ctaPill.layer.cornerRadius = 14
        ctaPill.clipsToBounds = true
        ctaPill.translatesAutoresizingMaskIntoConstraints = false
        ctaPill.widthAnchor.constraint(equalToConstant: 56).isActive = true
        ctaPill.heightAnchor.constraint(equalToConstant: 28).isActive = true

        let row = UIStackView(arrangedSubviews: [icon, textCol, ctaPill])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = GalleryMetrics.Spacing.s3
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        alarmBannerControl.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: alarmBannerControl.topAnchor, constant: 14),
            row.leadingAnchor.constraint(equalTo: alarmBannerControl.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: alarmBannerControl.trailingAnchor, constant: -16),
            row.bottomAnchor.constraint(equalTo: alarmBannerControl.bottomAnchor, constant: -14),
        ])

        GalleryStyle.attachTactileFeedback(to: alarmBannerControl, pressedScale: 0.97, hapticStyle: .heavy)
        alarmBannerControl.addTarget(self, action: #selector(confirmDisarmActiveAlarm), for: .touchUpInside)
        return alarmBannerControl
    }

    @objc private func confirmDisarmActiveAlarm() {
        guard let device = client.directory.activeDevice else { return }
        let alert = UIAlertController(
            title: "解除离席告警",
            message: "确认已排查「\(device.displayName)」现场情况，远程静音并解除当前告警吗？",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "解除告警", style: .destructive) { [weak self] _ in
            guard let self else { return }
            let previousAlarming = device.sentryAlarming
            self.client.directory.update(deviceId: device.deviceId) { $0.sentryAlarming = false }
            self.reloadFromDirectory()
            self.dispatchCommand(
                "sentry_unlock",
                domain: "alarm",
                isHighRisk: true,
                onSuccess: { [weak self] response in
                    self?.client.directory.update(deviceId: device.deviceId) { record in
                        record.sentryAlarming = false
                        if response.data == nil {
                            record.sentryArmed = false
                        } else {
                            response.applySentinelStateIfPresent(to: &record)
                        }
                    }
                },
                rollback: { [weak self] in
                    self?.client.directory.update(deviceId: device.deviceId) { $0.sentryAlarming = previousAlarming }
                }
            )
        })
        present(alert, animated: true)
    }

    private func makeLeaseControlCard() -> UIView {
        leaseCaptionLabel.text = "唤醒时长"
        leaseCaptionLabel.font = GalleryTypography.sectionHeader
        leaseCaptionLabel.adjustsFontForContentSizeCategory = true
        leaseCaptionLabel.textColor = GalleryPalette.inkSecondary

        leaseValueLabel.font = GalleryTypography.displayMetric
        leaseValueLabel.adjustsFontForContentSizeCategory = true
        leaseValueLabel.textColor = GalleryPalette.inkPrimary

        leaseInfinityGlyph.strokeColor = GalleryPalette.jadeText
        leaseInfinityGlyph.lineWidth = 2.6
        leaseInfinityGlyph.isHidden = true
        leaseInfinityGlyph.isAccessibilityElement = true
        leaseInfinityGlyph.accessibilityLabel = "无限时长"
        leaseInfinityGlyph.translatesAutoresizingMaskIntoConstraints = false
        leaseInfinityGlyph.widthAnchor.constraint(equalToConstant: 36).isActive = true
        leaseInfinityGlyph.heightAnchor.constraint(equalToConstant: 18).isActive = true

        leaseMinutesBadge.font = GalleryTypography.tabularCaption
        leaseMinutesBadge.adjustsFontForContentSizeCategory = true
        leaseMinutesBadge.textColor = GalleryPalette.jadeText
        leaseMinutesBadge.text = "合盖保持运行"

        let leftStack = UIStackView(arrangedSubviews: [leaseCaptionLabel, leaseMinutesBadge])
        leftStack.axis = .vertical
        leftStack.spacing = GalleryMetrics.Spacing.s1

        let metricStack = UIStackView(arrangedSubviews: [leaseValueLabel, leaseInfinityGlyph])
        metricStack.axis = .horizontal
        metricStack.alignment = .center
        metricStack.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true

        let header = UIStackView(arrangedSubviews: [leftStack, UIView(), metricStack])
        header.axis = .horizontal
        header.alignment = .center

        let vbox = UIStackView(arrangedSubviews: [header, leaseSlider])
        vbox.axis = .vertical
        vbox.spacing = GalleryMetrics.Spacing.s4
        vbox.translatesAutoresizingMaskIntoConstraints = false
        leaseCard.addSubview(vbox)

        NSLayoutConstraint.activate([
            vbox.topAnchor.constraint(equalTo: leaseCard.topAnchor, constant: GalleryMetrics.Spacing.s5),
            vbox.leadingAnchor.constraint(equalTo: leaseCard.leadingAnchor, constant: GalleryMetrics.Spacing.s5),
            vbox.trailingAnchor.constraint(equalTo: leaseCard.trailingAnchor, constant: -GalleryMetrics.Spacing.s5),
            vbox.bottomAnchor.constraint(equalTo: leaseCard.bottomAnchor, constant: -GalleryMetrics.Spacing.s5),
        ])
        return leaseCard
    }

    private func makeProtectionSection() -> UIView {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = GalleryMetrics.Spacing.s3

        slideToLockView.isHidden = true

        stack.addArrangedSubview(protectionSegment)
        stack.addArrangedSubview(slideToLockView)
        return stack
    }

    private func bindActions() {
        routeBadgeButton.addTarget(self, action: #selector(presentRouteSheet), for: .touchUpInside)
        addDeviceButton.addTarget(self, action: #selector(presentPairingSheet), for: .touchUpInside)
        refreshControl.addTarget(self, action: #selector(handlePullToRefresh), for: .valueChanged)

        leaseSlider.onValueChanged = { [weak self] minutes in
            self?.updateLeaseDisplay(minutes: minutes, isInfinite: false, isPushingGate: false)
        }
        leaseSlider.onValueCommitted = { [weak self] minutes in
            self?.commitLeaseMinutes(minutes)
        }
        leaseSlider.onInfinitePreviewChanged = { [weak self] isInf, isPushing in
            guard let self else { return }
            self.updateLeaseDisplay(minutes: self.leaseSlider.minutes, isInfinite: isInf, isPushingGate: isPushing)
        }
        leaseSlider.onInfiniteCommitted = { [weak self] enabled in
            self?.commitInfiniteProtection(enabled)
        }

        protectionSegment.onSelectionChanged = { [weak self] index in
            self?.handleProtectionModeSelection(index)
        }
        protectionSegment.onSegmentTapped = protectionSegment.onSelectionChanged

        slideToLockView.onConfirmed = { [weak self] in
            guard let self, let device = self.client.directory.activeDevice else {
                self?.slideToLockView.setPending(false)
                return
            }
            let previousMode = device.protectionMode
            self.dispatchCommand(
                "lock",
                domain: "protection",
                isHighRisk: true,
                onSuccess: { [weak self] _ in
                    self?.showingLockConfirmation = false
                    self?.client.directory.update(deviceId: device.deviceId) { $0.protectionMode = .systemLock }
                },
                onComplete: { [weak self] in
                    self?.slideToLockView.setPending(false)
                },
                rollback: { [weak self] in
                    self?.client.directory.update(deviceId: device.deviceId) { $0.protectionMode = previousMode }
                }
            )
        }
    }

    @objc private func heroTapped() {
        if let active = client.directory.activeDevice {
            if active.authorizationExpired {
                let sheet = UIAlertController(
                    title: active.displayName,
                    message: "这台电脑的连接授权已失效，你可以重新扫码配对或从列表移除。",
                    preferredStyle: .actionSheet
                )
                sheet.addAction(UIAlertAction(title: "重新扫码配对", style: .default) { [weak self] _ in
                    self?.presentPairingSheet()
                })
                sheet.addAction(UIAlertAction(title: "移除这台电脑", style: .destructive) { [weak self] _ in
                    guard let self else { return }
                    do {
                        self.client.routeSelector.invalidateStickyRoute(deviceId: active.deviceId)
                        try self.pairingManager.revokeDevice(deviceId: active.deviceId)
                        self.reloadFromDirectory()
                    } catch {
                        self.showToast("移除设备失败，请重试", isError: true)
                    }
                })
                sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
                if let popover = sheet.popoverPresentationController {
                    popover.sourceView = heroContainer
                    popover.sourceRect = heroContainer.bounds
                }
                present(sheet, animated: true)
            } else {
                openActiveDeviceDetail()
            }
        } else {
            presentPairingSheet()
        }
    }

    private func updateLeaseDisplay(minutes: Int, isInfinite: Bool = false, isPushingGate: Bool = false) {
        let clampedNonNegative = max(0, minutes)
        let hours = clampedNonNegative / 60
        let mins = clampedNonNegative % 60
        let active = client.directory.activeDevice
        let activeForm = active?.formFactor ?? .macBookPro
        let isDesktop = (activeForm == .macStudio || activeForm == .macMini)
        let guardWord = isDesktop ? "熄屏保持运行" : "合盖保持运行"
        let infiniteWord = isDesktop ? "无限防休眠" : "无限防合盖"

        if isInfinite {
            leaseCard.isEmphasized = true
            if leaseCaptionLabel.text != infiniteWord {
                leaseCaptionLabel.text = infiniteWord
            }
            leaseCaptionLabel.textColor = GalleryPalette.inkPrimary
            leaseValueLabel.isHidden = true
            leaseInfinityGlyph.isHidden = false
            let badgeText = "持续保持唤醒 · 无时长限制"
            if leaseMinutesBadge.text != badgeText {
                leaseMinutesBadge.text = badgeText
            }
            leaseMinutesBadge.textColor = GalleryPalette.jadeText
            return
        }

        leaseCard.isEmphasized = false
        if leaseCaptionLabel.text != "唤醒时长" {
            leaseCaptionLabel.text = "唤醒时长"
        }
        leaseCaptionLabel.textColor = GalleryPalette.inkSecondary
        leaseValueLabel.isHidden = false
        leaseInfinityGlyph.isHidden = true

        let valueText: String
        let badgeText: String
        let badgeColor: UIColor
        if isPushingGate {
            valueText = String(format: "%02d:%02d", hours, mins)
            badgeText = "继续向右拉过刻度门，进入 ∞ \(infiniteWord) →"
            badgeColor = GalleryPalette.jadeText
        } else if clampedNonNegative == 0 {
            valueText = String(format: "%02d:%02d", hours, mins)
            badgeText = "未定时 · 拖动滑块定时或点 ∞ 开启\(guardWord)"
            badgeColor = GalleryPalette.inkSecondary
        } else if active?.lidCloseGuardEnabled == true {
            let extraHint = clampedNonNegative > 240 ? "（超 4h）" : ""
            valueText = String(format: "%02d:%02d", hours, mins)
            badgeText = "\(clampedNonNegative) 分钟\(extraHint) · 已开启\(guardWord)"
            badgeColor = GalleryPalette.jadeText
        } else {
            valueText = String(format: "%02d:%02d", hours, mins)
            badgeText = leaseSlider.isAdjusting
                ? "\(clampedNonNegative) 分钟 · 松开后开始计时"
                : (activeForm == .macBookPro ? "定时唤醒中 · 合盖仍会休眠" : "定时唤醒中")
            badgeColor = GalleryPalette.inkSecondary
        }
        if leaseValueLabel.text != valueText {
            leaseValueLabel.text = valueText
        }
        if leaseMinutesBadge.text != badgeText {
            leaseMinutesBadge.text = badgeText
        }
        leaseMinutesBadge.textColor = badgeColor
    }

    private func updateHeaderLayout(animated: Bool) {
        guard hasAppliedInitialSnapshot else { return }
        if animated {
            UIView.animate(
                withDuration: 0.28,
                delay: 0,
                usingSpringWithDamping: 0.85,
                initialSpringVelocity: 0.4
            ) {
                self.contentStack.layoutIfNeeded()
                self.collectionView.performBatchUpdates(nil)
            }
        } else {
            UIView.performWithoutAnimation {
                self.contentStack.layoutIfNeeded()
                self.collectionView.collectionViewLayout.invalidateLayout()
            }
        }
    }

    private func applyRouteBadgeIfNeeded(title: String, style: RouteBadgeStyle) {
        guard lastRouteBadgeTitle != title || lastRouteBadgeStyle != style else { return }
        lastRouteBadgeTitle = title
        lastRouteBadgeStyle = style
        var config = routeBadgeButton.configuration
        config?.title = title
        switch style {
        case .expired, .alarming:
            config?.baseForegroundColor = GalleryPalette.crimson
        case .online:
            config?.baseForegroundColor = GalleryPalette.jadeText
        case .offline:
            config?.baseForegroundColor = GalleryPalette.amber
        case .disconnected:
            config?.baseForegroundColor = GalleryPalette.inkSecondary
        }
        routeBadgeButton.configuration = config
    }

    public func reloadFromDirectory() {
        let active = client.directory.activeDevice
        let hasDevice = (active != nil)
        leaseSlider.isUserInteractionEnabled = hasDevice
        leaseSlider.alpha = hasDevice ? 1.0 : 0.48
        protectionSegment.isUserInteractionEnabled = hasDevice
        protectionSegment.alpha = hasDevice ? 1.0 : 0.48

        let prevAlarmHidden = alarmBannerControl.isHidden
        let prevLockHidden = slideToLockView.isHidden

        if let active {
            if displayedFormFactor != active.formFactor || isShowingEmptyHero {
                let scale = max(1, traitCollection.displayScale)
                let maxPx = Int(ceil(HardwareCutoutLoader.defaultHeroDisplayHeight * scale))
                heroImageView.image = HardwareCutoutLoader.image(for: active.formFactor, maxPixelSize: maxPx)
                displayedFormFactor = active.formFactor
                isShowingEmptyHero = false
            }
            if heroDeviceNameLabel.text != active.displayName {
                heroDeviceNameLabel.text = active.displayName
            }
            alarmBannerControl.isHidden = !active.sentryAlarming
            let statusText: String
            let subtitleColor: UIColor
            if active.authorizationExpired {
                statusText = "授权已失效 · 点击重新配对"
                subtitleColor = GalleryPalette.crimson
            } else if active.sentryAlarming {
                statusText = "异常告警中 · 请立即处理"
                subtitleColor = GalleryPalette.crimson
            } else if active.isOnline {
                statusText = active.sentryArmed ? "在线 · 离席守护中" : "在线 · \(active.protectionMode.label)"
                subtitleColor = GalleryPalette.inkSecondary
            } else {
                statusText = "电脑离线"
                subtitleColor = GalleryPalette.inkSecondary
            }
            heroSubtitlePill.textColor = subtitleColor
            let subtitle = "\(active.formFactor.displayLabel) · \(statusText)"
            if heroSubtitlePill.text != subtitle {
                heroSubtitlePill.text = subtitle
            }

            if active.authorizationExpired {
                applyRouteBadgeIfNeeded(title: "● 需重新配对", style: .expired)
            } else if active.sentryAlarming {
                applyRouteBadgeIfNeeded(title: "● 告警中", style: .alarming)
            } else if active.isOnline {
                let msSuffix = active.latencyMs.map { " \($0)ms" } ?? ""
                applyRouteBadgeIfNeeded(title: "● \(active.activeRoute.label)\(msSuffix)", style: .online)
            } else {
                applyRouteBadgeIfNeeded(title: "● 离线", style: .offline)
            }

            // 只有定时区限制在 30 分钟到 4 小时；无限持续保护直接点亮右侧 `∞` 舱。
            if !leaseSlider.isAdjusting {
                let isContinuous = active.continuousProtection || (active.leaseMinutes == 0 && active.lidCloseGuardEnabled)
                if leaseSlider.isInfinite != isContinuous {
                    leaseSlider.setInfinite(isContinuous, animated: hasAppliedInitialSnapshot)
                }
                if !isContinuous {
                    let clampedSliderMinutes = min(max(active.leaseMinutes, leaseSlider.minimumMinutes), leaseSlider.maximumMinutes)
                    if active.leaseMinutes > 0, leaseSlider.minutes != clampedSliderMinutes {
                        leaseSlider.setMinutes(active.leaseMinutes, animated: false)
                    } else if active.leaseMinutes == 0, leaseSlider.minutes != leaseSlider.minimumMinutes {
                        leaseSlider.setMinutes(leaseSlider.minimumMinutes, animated: false)
                    }
                }
                updateLeaseDisplay(minutes: active.leaseMinutes, isInfinite: isContinuous, isPushingGate: false)
            }
            // 手动展开的锁屏确认条只在确认成功、切换模式或换设备时收起。
            let effectiveMode: ProtectionVisualMode = showingLockConfirmation ? .systemLock : active.protectionMode
            let modeIdx = ProtectionVisualMode.allCases.firstIndex(of: effectiveMode) ?? 0
            if protectionSegment.selectedSegmentIndex != modeIdx {
                protectionSegment.setSelectedIndex(modeIdx, animated: false)
            }
            slideToLockView.isHidden = !showingLockConfirmation
        } else {
            alarmBannerControl.isHidden = true
            heroSubtitlePill.textColor = GalleryPalette.inkSecondary
            showingLockConfirmation = false
            if !isShowingEmptyHero || displayedFormFactor != nil {
                displayedFormFactor = nil
                isShowingEmptyHero = true
                let symbolConfig = UIImage.SymbolConfiguration(pointSize: 78, weight: .ultraLight)
                heroImageView.image = UIImage(systemName: "macbook", withConfiguration: symbolConfig)
                heroImageView.tintColor = GalleryPalette.inkSecondary
            }
            if heroDeviceNameLabel.text != "添加电脑" {
                heroDeviceNameLabel.text = "添加电脑"
            }
            if heroSubtitlePill.text != "轻点此处或右上角 + 扫码连接" {
                heroSubtitlePill.text = "轻点此处或右上角 + 扫码连接"
            }
            applyRouteBadgeIfNeeded(title: "未连接", style: .disconnected)
            leaseCard.isEmphasized = false
            if leaseCaptionLabel.text != "唤醒时长" {
                leaseCaptionLabel.text = "唤醒时长"
            }
            leaseCaptionLabel.textColor = GalleryPalette.inkSecondary
            leaseSlider.setInfinite(false, animated: false)
            leaseValueLabel.isHidden = false
            leaseInfinityGlyph.isHidden = true
            if leaseValueLabel.text != "--:--" {
                leaseValueLabel.text = "--:--"
            }
            if leaseMinutesBadge.text != "连接电脑后可设置时长" {
                leaseMinutesBadge.text = "连接电脑后可设置时长"
            }
            leaseMinutesBadge.textColor = GalleryPalette.inkSecondary
            slideToLockView.isHidden = true
        }

        if hasAppliedInitialSnapshot,
           (prevAlarmHidden != alarmBannerControl.isHidden || prevLockHidden != slideToLockView.isHidden)
        {
            updateHeaderLayout(animated: false)
        }

        reloadFleetGrid(activeId: active?.deviceId)
        statusSync.updatePolling(for: active) { [weak self] in self?.syncActiveDeviceStatusSilently() }
    }

    private func reloadFleetGrid(activeId: String?) {
        let devices = client.directory.allDevices
        let nextIsEmpty = devices.isEmpty

        if !hasAppliedInitialSnapshot {
            isShowingEmptyFleet = nextIsEmpty
            var nextOrder: [String] = []
            nextOrder.reserveCapacity(devices.count)
            var nextModels: [String: FleetTileViewModel] = Dictionary(minimumCapacity: devices.count)
            for device in devices {
                nextOrder.append(device.deviceId)
                nextModels[device.deviceId] = FleetTileViewModel(device: device, isSelected: device.deviceId == activeId)
            }
            currentFleetOrder = nextOrder
            currentFleetViewModels = nextModels

            var snapshot = NSDiffableDataSourceSnapshot<WorkbenchSection, WorkbenchItem>()
            snapshot.appendSections([.header, .fleet])
            snapshot.appendItems([.controls], toSection: .header)
            if nextIsEmpty {
                snapshot.appendItems([.emptyFleet], toSection: .fleet)
            } else {
                snapshot.appendItems(nextOrder.map { .device($0) }, toSection: .fleet)
            }
            hasAppliedInitialSnapshot = true
            dataSource.apply(snapshot, animatingDifferences: false)
            return
        }

        if nextIsEmpty && isShowingEmptyFleet {
            return
        }

        if nextIsEmpty != isShowingEmptyFleet {
            isShowingEmptyFleet = nextIsEmpty
            var nextOrder: [String] = []
            nextOrder.reserveCapacity(devices.count)
            var nextModels: [String: FleetTileViewModel] = Dictionary(minimumCapacity: devices.count)
            for device in devices {
                nextOrder.append(device.deviceId)
                nextModels[device.deviceId] = FleetTileViewModel(device: device, isSelected: device.deviceId == activeId)
            }
            currentFleetOrder = nextOrder
            currentFleetViewModels = nextModels

            var snapshot = NSDiffableDataSourceSnapshot<WorkbenchSection, WorkbenchItem>()
            snapshot.appendSections([.header, .fleet])
            snapshot.appendItems([.controls], toSection: .header)
            if nextIsEmpty {
                snapshot.appendItems([.emptyFleet], toSection: .fleet)
            } else {
                snapshot.appendItems(nextOrder.map { .device($0) }, toSection: .fleet)
            }
            dataSource.apply(snapshot, animatingDifferences: false)
            collectionView.collectionViewLayout.invalidateLayout()
            return
        }

        // Fast path: 99% of polls keep the exact same device order — diff only changed tiles!
        let sameCount = devices.count == currentFleetOrder.count
        var sameOrder = sameCount
        if sameCount {
            for index in 0 ..< devices.count where devices[index].deviceId != currentFleetOrder[index] {
                sameOrder = false
                break
            }
        }

        if sameOrder {
            var changedItems: [WorkbenchItem] = []
            for device in devices {
                let model = FleetTileViewModel(device: device, isSelected: device.deviceId == activeId)
                if currentFleetViewModels[device.deviceId] != model {
                    currentFleetViewModels[device.deviceId] = model
                    changedItems.append(.device(device.deviceId))
                }
            }
            guard !changedItems.isEmpty else { return }
            var snapshot = dataSource.snapshot()
            snapshot.reconfigureItems(changedItems)
            dataSource.apply(snapshot, animatingDifferences: false)
            return
        }

        // Membership or order changed (device added/removed/reordered)
        var nextOrder: [String] = []
        nextOrder.reserveCapacity(devices.count)
        var nextModels: [String: FleetTileViewModel] = Dictionary(minimumCapacity: devices.count)
        var changedExistingItems: [WorkbenchItem] = []
        for device in devices {
            let model = FleetTileViewModel(device: device, isSelected: device.deviceId == activeId)
            nextOrder.append(device.deviceId)
            nextModels[device.deviceId] = model
            if let oldModel = currentFleetViewModels[device.deviceId], oldModel != model {
                changedExistingItems.append(.device(device.deviceId))
            }
        }
        currentFleetOrder = nextOrder
        currentFleetViewModels = nextModels

        var snapshot = NSDiffableDataSourceSnapshot<WorkbenchSection, WorkbenchItem>()
        snapshot.appendSections([.header, .fleet])
        snapshot.appendItems([.controls], toSection: .header)
        snapshot.appendItems(nextOrder.map { .device($0) }, toSection: .fleet)
        if !changedExistingItems.isEmpty {
            snapshot.reconfigureItems(changedExistingItems)
        }
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    public func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return false }
        if case .device = item { return true }
        return false
    }

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard case let .device(deviceId) = dataSource.itemIdentifier(for: indexPath) else { return }
        haptic.impactOccurred()
        if client.directory.activeDevice?.deviceId == deviceId {
            heroTapped()
        } else {
            showingLockConfirmation = false
            slideToLockView.reset(animated: false)
            refreshControl.endRefreshing()
            client.directory.select(deviceId: deviceId)
            reloadFromDirectory()
            syncActiveDeviceStatusSilently()
        }
    }

    private func commitLeaseMinutes(_ minutes: Int) {
        guard let device = client.directory.activeDevice else { return }
        let prevMinutes = device.leaseMinutes
        let prevContinuous = device.continuousProtection
        let prevLidGuard = device.lidCloseGuardEnabled
        client.directory.update(deviceId: device.deviceId) {
            $0.continuousProtection = false
            $0.leaseMinutes = minutes
        }
        reloadFromDirectory()
        dispatchCommand(
            "work_session_start",
            params: ["lease_minutes": String(minutes)],
            domain: "lease",
            rollback: { [weak self] in
                self?.client.directory.update(deviceId: device.deviceId) {
                    $0.leaseMinutes = prevMinutes
                    $0.continuousProtection = prevContinuous
                    $0.lidCloseGuardEnabled = prevLidGuard
                }
            }
        )
    }

    private func commitInfiniteProtection(_ enabled: Bool) {
        guard let device = client.directory.activeDevice else { return }
        let prevMinutes = device.leaseMinutes
        let prevContinuous = device.continuousProtection
        let prevLidGuard = device.lidCloseGuardEnabled
        client.directory.update(deviceId: device.deviceId) {
            $0.continuousProtection = enabled
            $0.leaseMinutes = 0
            $0.lidCloseGuardEnabled = enabled
        }
        reloadFromDirectory()
        dispatchCommand(
            enabled ? "work_session_start" : "work_session_stop",
            params: enabled ? ["continuous": "true"] : ["disable_privacy_shield": "false"],
            domain: "lease",
            rollback: { [weak self] in
                self?.client.directory.update(deviceId: device.deviceId) {
                    $0.leaseMinutes = prevMinutes
                    $0.continuousProtection = prevContinuous
                    $0.lidCloseGuardEnabled = prevLidGuard
                }
            }
        )
    }

    private func handleProtectionModeSelection(_ index: Int) {
        let modes = ProtectionVisualMode.allCases
        guard index >= 0, index < modes.count,
              let device = client.directory.activeDevice
        else { return }
        let actualMode = device.protectionMode
        let selected = modes[index]

        if selected != .systemLock, actualMode == .systemLock || selected == actualMode {
            // Mac 可能刚刚解锁或切换了模式。重选当前项也要按电脑此刻的状态处理。
            showingLockConfirmation = false
            reloadFromDirectory()
            refreshControl.endRefreshing()
            statusSync.recheckLock(client, deviceId: device.deviceId) { [weak self] error in
                guard let self, let refreshed = self.client.directory.activeDevice, refreshed.deviceId == device.deviceId else { return }
                self.reloadFromDirectory()
                if let error {
                    self.showToast(error, isError: true)
                } else if refreshed.protectionMode != selected {
                    self.handleProtectionModeSelection(index)
                }
            }
            return
        }
        switch selected {
        case .awake:
            showingLockConfirmation = false
            slideToLockView.isHidden = true
            updateHeaderLayout(animated: true)
            if actualMode == .privacyShield {
                client.directory.update(deviceId: device.deviceId) { $0.protectionMode = .awake }
                protectionSegment.setSelectedIndex(index, animated: true)
                dispatchCommand("privacy_shield_disable", domain: "protection", rollback: { [weak self] in
                    self?.client.directory.update(deviceId: device.deviceId) { $0.protectionMode = actualMode }
                })
            }
        case .privacyShield:
            showingLockConfirmation = false
            slideToLockView.isHidden = true
            updateHeaderLayout(animated: true)
            protectionSegment.setSelectedIndex(index, animated: true)
            client.directory.update(deviceId: device.deviceId) { $0.protectionMode = .privacyShield }
            dispatchCommand("privacy_shield_enable", domain: "protection", rollback: { [weak self] in
                self?.client.directory.update(deviceId: device.deviceId) { $0.protectionMode = actualMode }
            })
        case .systemLock:
            statusSync.cancelRequest()
            refreshControl.endRefreshing()
            // 仅展开滑动锁屏确认条，绝不提前改写设备真实保护状态（避免未滑动就显示「已锁屏」或切回常亮漏发解除幕帘）。
            showingLockConfirmation = true
            slideToLockView.isHidden = false
            updateHeaderLayout(animated: true)
        }
    }

    private func dispatchCommand(
        _ command: String,
        params: [String: String] = [:],
        domain: String = "default",
        isHighRisk: Bool = false,
        onSuccess: ((ControlCommandResponse) -> Void)? = nil,
        onComplete: (() -> Void)? = nil,
        rollback: (() -> Void)? = nil
    ) {
        guard let device = client.directory.activeDevice else {
            onComplete?()
            return
        }
        let targetDeviceId = device.deviceId
        let domainKey = "\(targetDeviceId)|\(domain)"
        let nextDomainEpoch = (domainEpochs[domainKey] ?? 0) &+ 1
        domainEpochs[domainKey] = nextDomainEpoch
        statusSync.stop()
        refreshControl.endRefreshing()
        let request = ControlCommandRequest(deviceId: targetDeviceId, command: command, params: params)
        Task { [weak self] in
            guard let self else { return }
            let result = await self.client.execute(request, isHighRisk: isHighRisk)
            await MainActor.run {
                onComplete?()
                guard self.domainEpochs[domainKey] == nextDomainEpoch else { return }
                let isStillActive = (self.client.directory.activeDevice?.deviceId == targetDeviceId)
                var shouldSyncStatus = false
                switch result {
                case let .success(output):
                    if output.response.ok {
                        onSuccess?(output.response)
                        shouldSyncStatus = output.response.requiresFollowUpStatusSync(for: command)
                        if isStillActive {
                            if let warning = output.response.lidGuardWarning(for: device) {
                                self.showToast(warning, isError: true)
                            } else if let msg = output.response.message, !msg.isEmpty {
                                self.showToast(msg, isError: false)
                            }
                        }
                    } else {
                        rollback?()
                        shouldSyncStatus = true
                        if isStillActive {
                            self.showToast(output.response.error ?? output.response.message ?? "操作未成功", isError: true)
                        }
                    }
                case let .failure(error):
                    rollback?()
                    shouldSyncStatus = false
                    if isStillActive {
                        self.showToast(Self.describe(error), isError: true)
                    }
                }
                self.reloadFromDirectory()
                if isStillActive && shouldSyncStatus {
                    self.syncActiveDeviceStatusSilently()
                }
            }
        }
    }

    private func syncActiveDeviceStatusSilently() {
        guard let device = client.directory.activeDevice else { return }
        statusSync.refresh(client, deviceId: device.deviceId) { [weak self] _ in
            self?.reloadFromDirectory()
        }
    }

    @objc private func handlePullToRefresh() {
        guard let device = client.directory.activeDevice else {
            refreshControl.endRefreshing()
            return
        }
        statusSync.refresh(client, deviceId: device.deviceId, userInitiated: true) { [weak self] result in
            guard let self else { return }
            self.refreshControl.endRefreshing()
            switch result {
            case let .success(output):
                self.showToast(output.response.message ?? "状态已更新", isError: !output.response.ok)
            case let .failure(error):
                self.showToast(Self.describe(error), isError: true)
            }
            self.reloadFromDirectory()
        }
    }

    private func showToast(_ text: String, isError: Bool) {
        toastHideWorkItem?.cancel()
        toastLabel.text = text
        toastContainer.backgroundColor = isError ? GalleryPalette.crimson : UIColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 0.96)
        toastDot.backgroundColor = isError ? .white : GalleryPalette.jadeBright
        toastLabel.textColor = .white
        UIView.animate(withDuration: 0.22) {
            self.toastContainer.alpha = 1
        }
        let work = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.25) {
                self?.toastContainer.alpha = 0
            }
        }
        toastHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8, execute: work)
    }

    private static func describe(_ error: ControlTransportError) -> String {
        error.localizedChineseDescription
    }

    public func presentPairingSheet(prefilledURI: String? = nil) {
        // 暂停主界面的后台 Bonjour 浏览器，避免与配对雷达页双 NWBrowser 竞争清理共享 discovered 列表。
        bonjourBrowser?.stop()
        bonjourBrowser = nil
        let sheet = PairingRadarSheetViewController(
            pairingManager: pairingManager,
            prefilledURI: prefilledURI,
            onPaired: { [weak self] in
                self?.client.routeSelector.invalidateAllRoutes()
                self?.reloadFromDirectory()
                self?.syncActiveDeviceStatusSilently()
            },
            onDismissed: { [weak self] in
                guard let self else { return }
                if self.bonjourBrowser == nil {
                    self.startBonjourEndpointRefresher()
                }
                self.reloadFromDirectory()
            }
        )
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
        if client.directory.activeDevice?.authorizationExpired == true {
            presentPairingSheet()
            return
        }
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
        if bonjourBrowser == nil {
            startBonjourEndpointRefresher()
        }
        reloadFromDirectory()
    }
}

// MARK: - Virtualized Workbench Collection Cells

private final class WorkbenchHeaderCell: UICollectionViewCell {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false
        contentView.backgroundColor = .clear
        contentView.clipsToBounds = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func host(_ hostedView: UIView) {
        guard hostedView.superview !== contentView else { return }
        hostedView.removeFromSuperview()
        contentView.addSubview(hostedView)
        NSLayoutConstraint.activate([
            hostedView.topAnchor.constraint(equalTo: contentView.topAnchor),
            hostedView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            hostedView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            hostedView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }
}

private final class FleetEmptyCell: UICollectionViewCell {
    private let cardView = GalleryCardView(cornerRadius: 20)
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false
        contentView.backgroundColor = .clear
        contentView.clipsToBounds = false

        cardView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(cardView)

        label.text = "轻点右上角 + 扫码添加你的电脑"
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = GalleryPalette.inkSecondary
        label.numberOfLines = 0
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(label)

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor),
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            label.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 20),
            label.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 18),
            label.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -18),
            label.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -20),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class FleetDeviceCell: UICollectionViewCell {
    private static let symbolConfig = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
    private static let symbolCache: [MacFormFactor: UIImage] = {
        var map: [MacFormFactor: UIImage] = [:]
        for form in MacFormFactor.allCases {
            if let img = UIImage(systemName: form.symbolName, withConfiguration: symbolConfig) {
                map[form] = img
            }
        }
        return map
    }()
    private static let dotShadowPath = UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 8, height: 8)).cgPath

    private let cardView = GalleryCardView(cornerRadius: GalleryMetrics.Radius.lg)
    private let iconBadge = UIView()
    private let iconView = UIImageView()
    private let dotView = UIView()
    private let nameLabel = UILabel()
    private let metaLabel = UILabel()
    private let progressView = UIProgressView(progressViewStyle: .bar)

    private var currentDotColor: UIColor = GalleryPalette.amber
    private var currentFormFactor: MacFormFactor?

    static func preferredHeight(for traitCollection: UITraitCollection) -> CGFloat {
        let titleHeight = UIFontMetrics(forTextStyle: .headline)
            .scaledFont(for: .systemFont(ofSize: 15, weight: .semibold), maximumPointSize: 22, compatibleWith: traitCollection)
            .lineHeight
        let captionHeight = UIFontMetrics(forTextStyle: .caption1)
            .scaledFont(for: .systemFont(ofSize: 12, weight: .medium), maximumPointSize: 18, compatibleWith: traitCollection)
            .lineHeight
        return ceil(
            GalleryMetrics.Spacing.s4 * 2
                + 36
                + GalleryMetrics.Spacing.s3
                + titleHeight
                + GalleryMetrics.Spacing.s1
                + captionHeight
                + GalleryMetrics.Spacing.s3
                + 4
                + 2
        )
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false
        contentView.backgroundColor = .clear
        contentView.clipsToBounds = false

        cardView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(cardView)

        iconBadge.layer.cornerRadius = GalleryMetrics.Radius.sm
        iconBadge.layer.cornerCurve = .continuous
        iconBadge.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(iconBadge)

        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconBadge.addSubview(iconView)

        dotView.layer.cornerRadius = 4
        dotView.layer.shadowOpacity = 0.50
        dotView.layer.shadowRadius = 4
        dotView.layer.shadowOffset = .zero
        dotView.layer.shadowPath = Self.dotShadowPath
        dotView.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(dotView)

        nameLabel.font = GalleryTypography.cardTitle
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = GalleryPalette.inkPrimary
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(nameLabel)

        metaLabel.font = GalleryTypography.caption
        metaLabel.adjustsFontForContentSizeCategory = true
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(metaLabel)

        progressView.trackTintColor = GalleryPalette.recessedTrack
        progressView.layer.cornerRadius = 2
        progressView.clipsToBounds = true
        progressView.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(progressView)

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor),
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            iconBadge.topAnchor.constraint(equalTo: cardView.topAnchor, constant: GalleryMetrics.Spacing.s4),
            iconBadge.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: GalleryMetrics.Spacing.s4),
            iconBadge.widthAnchor.constraint(equalToConstant: 36),
            iconBadge.heightAnchor.constraint(equalToConstant: 36),

            iconView.centerXAnchor.constraint(equalTo: iconBadge.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBadge.centerYAnchor),

            dotView.centerYAnchor.constraint(equalTo: iconBadge.centerYAnchor),
            dotView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -GalleryMetrics.Spacing.s4),
            dotView.widthAnchor.constraint(equalToConstant: 8),
            dotView.heightAnchor.constraint(equalToConstant: 8),

            nameLabel.topAnchor.constraint(equalTo: iconBadge.bottomAnchor, constant: GalleryMetrics.Spacing.s3),
            nameLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: GalleryMetrics.Spacing.s4),
            nameLabel.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -GalleryMetrics.Spacing.s4),

            metaLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: GalleryMetrics.Spacing.s1),
            metaLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: GalleryMetrics.Spacing.s4),
            metaLabel.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -GalleryMetrics.Spacing.s4),

            progressView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: GalleryMetrics.Spacing.s4),
            progressView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -GalleryMetrics.Spacing.s4),
            progressView.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -GalleryMetrics.Spacing.s4),
            progressView.heightAnchor.constraint(equalToConstant: 4),
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: FleetDeviceCell, _) in
            cell.dotView.layer.shadowColor = cell.currentDotColor.resolvedColor(with: cell.traitCollection).cgColor
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isHighlighted: Bool {
        didSet {
            guard oldValue != isHighlighted else { return }
            if UIAccessibility.isReduceMotionEnabled {
                UIView.animate(
                    withDuration: isHighlighted ? 0.10 : 0.14,
                    delay: 0,
                    options: [.allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.cardView.alpha = self.isHighlighted ? 0.82 : 1.0
                }
                return
            }
            if isHighlighted {
                UIView.animate(withDuration: 0.11, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                    self.cardView.transform = CGAffineTransform(scaleX: 0.96, y: 0.96)
                }
            } else {
                UIView.animate(
                    withDuration: 0.30,
                    delay: 0,
                    usingSpringWithDamping: 0.66,
                    initialSpringVelocity: 0.58,
                    options: [.allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.cardView.transform = .identity
                }
            }
        }
    }

    func configure(with viewModel: WorkbenchViewController.FleetTileViewModel) {
        accessibilityIdentifier = viewModel.deviceId
        cardView.isEmphasized = viewModel.isSelected

        iconBadge.backgroundColor = viewModel.isSelected ? GalleryPalette.jadeMid : GalleryPalette.recessedTrack
        if currentFormFactor != viewModel.formFactor {
            currentFormFactor = viewModel.formFactor
            iconView.image = Self.symbolCache[viewModel.formFactor]
        }
        iconView.tintColor = viewModel.isSelected ? .white : GalleryPalette.inkPrimary

        let dotColor: UIColor = (viewModel.authorizationExpired || viewModel.sentryAlarming)
            ? GalleryPalette.crimson
            : (viewModel.isOnline ? GalleryPalette.jadeBright : GalleryPalette.amber)
        currentDotColor = dotColor
        dotView.backgroundColor = dotColor
        dotView.layer.shadowColor = dotColor.resolvedColor(with: traitCollection).cgColor

        if nameLabel.text != viewModel.displayName {
            nameLabel.text = viewModel.displayName
        }

        let metaText: String
        let metaColor: UIColor
        if viewModel.authorizationExpired {
            metaText = "需重新扫码配对"
            metaColor = GalleryPalette.crimson
        } else if viewModel.sentryAlarming {
            metaText = "离席告警中"
            metaColor = GalleryPalette.crimson
        } else if viewModel.isOnline {
            if viewModel.sentryArmed {
                metaText = "\(viewModel.activeRoute.label) · 守护中"
            } else if viewModel.isContinuous && viewModel.protectionMode == .awake {
                metaText = "\(viewModel.activeRoute.label) · ∞ 常亮"
            } else {
                metaText = "\(viewModel.activeRoute.label) · \(viewModel.protectionMode.label)"
            }
            metaColor = viewModel.isContinuous && viewModel.protectionMode == .awake
                ? GalleryPalette.jadeText
                : GalleryPalette.inkSecondary
        } else {
            metaText = "电脑离线"
            metaColor = GalleryPalette.amber
        }
        if metaLabel.text != metaText {
            metaLabel.text = metaText
        }
        metaLabel.textColor = metaColor

        if progressView.progress != viewModel.leaseProgress {
            progressView.progress = viewModel.leaseProgress
        }
        progressView.progressTintColor = viewModel.isSelected ? GalleryPalette.jadeMid : GalleryPalette.jadeBright
        progressView.alpha = viewModel.isActivelyHolding ? 1.0 : 0.45
    }
}
#endif
