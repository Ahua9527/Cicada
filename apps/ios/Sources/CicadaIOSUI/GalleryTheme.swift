#if canImport(UIKit)
import CicadaClientCore
import ImageIO
import UIKit

public enum GalleryMetrics {
    /// 4pt / 8pt 网格间距体系（与 macOS `DesignMetrics.Spacing` 同源）。
    public enum Spacing {
        public static let s1: CGFloat = 4
        public static let s2: CGFloat = 8
        public static let s3: CGFloat = 12
        public static let s4: CGFloat = 16
        public static let s5: CGFloat = 20
        public static let s6: CGFloat = 24
        public static let s8: CGFloat = 32
    }

    /// 连续曲率圆角层级（同心圆角定律，全端收敛为 5 档）。
    public enum Radius {
        public static let xs: CGFloat = 8
        public static let sm: CGFloat = 12
        public static let md: CGFloat = 16
        public static let lg: CGFloat = 20
        public static let xl: CGFloat = 24
    }

    /// 统一屏幕水平边距。
    public static let screenMargin: CGFloat = 20
}

public enum GalleryTypography {
    public static let brand: UIFont = UIFontMetrics(forTextStyle: .title2)
        .scaledFont(for: .systemFont(ofSize: 25, weight: .bold), maximumPointSize: 32)
    public static let displayMetric: UIFont = UIFontMetrics(forTextStyle: .title1)
        .scaledFont(for: .monospacedDigitSystemFont(ofSize: 28, weight: .bold), maximumPointSize: 38)
    public static let heroTitle: UIFont = UIFontMetrics(forTextStyle: .title2)
        .scaledFont(for: .systemFont(ofSize: 22, weight: .bold), maximumPointSize: 32)
    public static let cardTitle: UIFont = UIFontMetrics(forTextStyle: .headline)
        .scaledFont(for: .systemFont(ofSize: 15, weight: .semibold), maximumPointSize: 22)
    public static let body: UIFont = UIFontMetrics(forTextStyle: .subheadline)
        .scaledFont(for: .systemFont(ofSize: 13.5, weight: .regular), maximumPointSize: 21)
    public static let bodyStrong: UIFont = UIFontMetrics(forTextStyle: .subheadline)
        .scaledFont(for: .systemFont(ofSize: 13.5, weight: .semibold), maximumPointSize: 21)
    public static let sectionHeader: UIFont = UIFontMetrics(forTextStyle: .footnote)
        .scaledFont(for: .systemFont(ofSize: 13, weight: .semibold), maximumPointSize: 19)
    public static let caption: UIFont = UIFontMetrics(forTextStyle: .caption1)
        .scaledFont(for: .systemFont(ofSize: 12, weight: .medium), maximumPointSize: 18)
    /// 中英混排 + 数字场景使用等宽数字系统字体，避免中文回退到僵硬等宽字形。
    public static let tabularCaption: UIFont = UIFontMetrics(forTextStyle: .caption1)
        .scaledFont(for: .monospacedDigitSystemFont(ofSize: 12, weight: .semibold), maximumPointSize: 17)
    /// 纯 URL / 终端日志专用等宽字体。
    public static let code: UIFont = UIFontMetrics(forTextStyle: .footnote)
        .scaledFont(for: .monospacedSystemFont(ofSize: 12.5, weight: .regular), maximumPointSize: 18)
}

public enum GalleryPalette {
    /// 建筑感画廊底布：微冷瓷灰（Light `#F4F5F7`）/ 黑曜石（Dark `#0B0C10`），与 macOS 完全同源。
    public static let canvas = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.043, green: 0.047, blue: 0.063, alpha: 1) // #0B0C10
            : UIColor(red: 0.957, green: 0.961, blue: 0.969, alpha: 1) // #F4F5F7
    }

    /// 抬升态纯白瓷质卡片表面（Light `#FFFFFF` / Dark `#15171E`）。
    public static let elevatedCard = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.082, green: 0.090, blue: 0.118, alpha: 1) // #15171E
            : UIColor.white                                           // #FFFFFF
    }

    public static let ceramicTile = elevatedCard

    /// 凹槽轨道色（瓷白石英分段底槽、滑块底槽、次级输入槽）。
    public static let recessedTrack = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.110, green: 0.118, blue: 0.149, alpha: 1) // #1C1E26
            : UIColor(red: 0.925, green: 0.933, blue: 0.949, alpha: 1) // #ECEEF2
    }

    /// 分段器抬升瓷白石英滑块面。
    public static let segmentThumb = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.145, green: 0.157, blue: 0.204, alpha: 1) // #252834
            : UIColor.white
    }

    /// 极细轮廓线。
    public static let hairline = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.09)
            : UIColor.black.withAlphaComponent(0.07)
    }

    /// 悬停/交互强化边线。
    public static let hairlineStrong = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.16)
            : UIColor.black.withAlphaComponent(0.12)
    }

    /// 主文字墨色（Light `#111318` / Dark `#F5F7FA`，对比度 > 16:1）。
    public static let inkPrimary = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.961, green: 0.969, blue: 0.980, alpha: 1) // #F5F7FA
            : UIColor(red: 0.067, green: 0.075, blue: 0.094, alpha: 1) // #111318
    }

    /// 次级正文墨色（Light `#525866` / Dark `#9CA3B2`，对比度 > 6.3:1）。
    public static let inkSecondary = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.612, green: 0.639, blue: 0.698, alpha: 1) // #9CA3B2
            : UIColor(red: 0.322, green: 0.345, blue: 0.400, alpha: 1) // #525866
    }

    /// 辅助元数据墨色（Light `#666D7C` / Dark `#7E8696`，满足 WCAG AA ≥ 4.6:1）。
    public static let inkTertiary = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.494, green: 0.525, blue: 0.588, alpha: 1) // #7E8696
            : UIColor(red: 0.400, green: 0.427, blue: 0.486, alpha: 1) // #666D7C
    }

    // MARK: - 蝉翼翡翠青品牌色系（Forest Jade）

    public static let jadeDeep = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.047, green: 0.463, blue: 0.329, alpha: 1) // #0C7654
            : UIColor(red: 0.039, green: 0.447, blue: 0.314, alpha: 1) // #0A7250
    }

    public static let jadeMid = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.082, green: 0.639, blue: 0.455, alpha: 1) // #15A374
            : UIColor(red: 0.071, green: 0.604, blue: 0.427, alpha: 1) // #129A6D
    }

    public static let jadeBright = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.239, green: 0.863, blue: 0.655, alpha: 1) // #3DDCA7
            : UIColor(red: 0.204, green: 0.788, blue: 0.592, alpha: 1) // #34C997
    }

    /// 专供文字与小图标的高对比翡翠前景色（Light `#0B7A55` ≥ 4.7:1 / Dark `#3DDCA7`）。
    public static let jadeText = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.239, green: 0.863, blue: 0.655, alpha: 1) // #3DDCA7
            : UIColor(red: 0.043, green: 0.478, blue: 0.333, alpha: 1) // #0B7A55
    }

    // 无限模式深玉青极光色（高对比承托纯白 `∞` 矢量图标）
    public static let jadeInfDeep = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.035, green: 0.408, blue: 0.290, alpha: 1) // #09684A
            : UIColor(red: 0.031, green: 0.380, blue: 0.267, alpha: 1) // #086144
    }

    public static let jadeInfMid = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.071, green: 0.584, blue: 0.420, alpha: 1) // #12956B
            : UIColor(red: 0.055, green: 0.529, blue: 0.376, alpha: 1) // #0E8760
    }

    public static let jadeInfBright = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.141, green: 0.722, blue: 0.537, alpha: 1) // #24B889
            : UIColor(red: 0.122, green: 0.678, blue: 0.494, alpha: 1) // #1FAD7E
    }

    public static let jadeInfTeal = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.063, green: 0.549, blue: 0.482, alpha: 1) // #108C7B
            : UIColor(red: 0.051, green: 0.522, blue: 0.451, alpha: 1) // #0D8573
    }

    // MARK: - 哨兵熔岩琥珀（Sentry Amber-Ember）

    public static let emberDeep = UIColor(red: 0.722, green: 0.231, blue: 0.043, alpha: 1)   // #B83B0B
    public static let emberMid = UIColor(red: 0.918, green: 0.345, blue: 0.047, alpha: 1)    // #EA580C
    public static let emberBright = UIColor(red: 0.984, green: 0.573, blue: 0.235, alpha: 1) // #FB923C

    public static let obsidianPill = jadeMid
    public static let obsidianPillText: UIColor = .white

    public static let emerald = UIColor(red: 0.071, green: 0.604, blue: 0.427, alpha: 1)
    public static let amber = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.961, green: 0.620, blue: 0.043, alpha: 1) // #F59E0B
            : UIColor(red: 0.706, green: 0.325, blue: 0.035, alpha: 1) // #B45309
    }
    public static let crimson = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.973, green: 0.443, blue: 0.443, alpha: 1) // #F87171
            : UIColor(red: 0.784, green: 0.118, blue: 0.118, alpha: 1) // #C81E1E
    }
}

/// 带显式 `shadowPath` 的瓷质卡片容器：在 `layoutSubviews()` 中按圆角维护阴影路径，
/// 避免 Core Animation 离屏阴影光栅化，并支持深浅色与选中态动态切换。
public final class GalleryCardView: UIView {
    public var cardCornerRadius: CGFloat {
        didSet {
            guard oldValue != cardCornerRadius else { return }
            layer.cornerRadius = cardCornerRadius
            lastShadowBounds = .zero
            updateShadowPathIfNeeded()
        }
    }

    public var isEmphasized: Bool {
        didSet {
            guard oldValue != isEmphasized else { return }
            GalleryStyle.updateCardElevationLayers(self, emphasized: isEmphasized)
        }
    }

    private var lastShadowBounds: CGRect = .zero

    public init(cornerRadius: CGFloat = GalleryMetrics.Radius.lg, emphasized: Bool = false) {
        self.cardCornerRadius = cornerRadius
        self.isEmphasized = emphasized
        super.init(frame: .zero)
        backgroundColor = GalleryPalette.elevatedCard
        layer.cornerRadius = cornerRadius
        layer.cornerCurve = .continuous
        layer.masksToBounds = false
        GalleryStyle.updateCardElevationLayers(self, emphasized: emphasized)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (target: GalleryCardView, _) in
            GalleryStyle.updateCardElevationLayers(target, emphasized: target.isEmphasized)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        updateShadowPathIfNeeded()
    }

    private func updateShadowPathIfNeeded() {
        guard bounds.width > 0, bounds.height > 0, bounds != lastShadowBounds else { return }
        lastShadowBounds = bounds
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: cardCornerRadius).cgPath
    }
}

/// 带显式 `shadowPath` 的可点击瓷质卡片控件。
public final class GalleryCardControl: UIControl {
    public var cardCornerRadius: CGFloat {
        didSet {
            guard oldValue != cardCornerRadius else { return }
            layer.cornerRadius = cardCornerRadius
            lastShadowBounds = .zero
            updateShadowPathIfNeeded()
        }
    }

    public var isEmphasized: Bool {
        didSet {
            guard oldValue != isEmphasized else { return }
            GalleryStyle.updateCardElevationLayers(self, emphasized: isEmphasized)
        }
    }

    private var lastShadowBounds: CGRect = .zero

    public init(cornerRadius: CGFloat = GalleryMetrics.Radius.lg, emphasized: Bool = false) {
        self.cardCornerRadius = cornerRadius
        self.isEmphasized = emphasized
        super.init(frame: .zero)
        backgroundColor = GalleryPalette.elevatedCard
        layer.cornerRadius = cornerRadius
        layer.cornerCurve = .continuous
        layer.masksToBounds = false
        GalleryStyle.updateCardElevationLayers(self, emphasized: emphasized)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (target: GalleryCardControl, _) in
            GalleryStyle.updateCardElevationLayers(target, emphasized: target.isEmphasized)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        updateShadowPathIfNeeded()
    }

    private func updateShadowPathIfNeeded() {
        guard bounds.width > 0, bounds.height > 0, bounds != lastShadowBounds else { return }
        lastShadowBounds = bounds
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: cardCornerRadius).cgPath
    }
}

/// 带显式 `shadowPath` 的按钮基类，避免阴影触发离屏光栅化。
final class ShadowPathButton: UIButton {
    var shadowCornerRadius: CGFloat?
    private var lastShadowBounds: CGRect = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        guard layer.shadowOpacity > 0, bounds.width > 0, bounds.height > 0, bounds != lastShadowBounds else { return }
        lastShadowBounds = bounds
        let radius = shadowCornerRadius ?? (layer.cornerRadius > 0 ? layer.cornerRadius : bounds.height * 0.5)
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
    }
}

@MainActor
public enum GalleryStyle {
    internal static func updateCardElevationLayers(_ target: UIView, emphasized: Bool) {
        let traits = target.traitCollection
        let isDark = traits.userInterfaceStyle == .dark
        target.layer.borderWidth = emphasized ? 1.35 : (1 / max(1, traits.displayScale))
        target.layer.borderColor = emphasized
            ? GalleryPalette.jadeMid.resolvedColor(with: traits).withAlphaComponent(isDark ? 0.52 : 0.44).cgColor
            : GalleryPalette.hairline.resolvedColor(with: traits).cgColor
        target.layer.shadowColor = (emphasized
            ? GalleryPalette.jadeDeep.resolvedColor(with: traits)
            : UIColor.black).cgColor
        target.layer.shadowOpacity = isDark
            ? (emphasized ? 0.36 : 0.30)
            : (emphasized ? 0.13 : 0.06)
        target.layer.shadowRadius = emphasized ? 18 : 14
        target.layer.shadowOffset = CGSize(width: 0, height: emphasized ? 7 : 5)
    }

    /// 为瓷质卡片施加柔和漫散射阴影与细腻边缘高光，并自动响应系统深浅色切换重新解析 `CGColor`。
    public static func applyCardElevation(
        _ view: UIView,
        cornerRadius: CGFloat = GalleryMetrics.Radius.lg,
        emphasized: Bool = false
    ) {
        view.backgroundColor = GalleryPalette.elevatedCard
        view.layer.cornerRadius = cornerRadius
        view.layer.cornerCurve = .continuous
        view.layer.masksToBounds = false

        updateCardElevationLayers(view, emphasized: emphasized)
        view.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (target: UIView, _) in
            updateCardElevationLayers(target, emphasized: emphasized)
        }
    }

    /// 统一的内凹输入槽样式（连续曲率圆角 + 自适应细边 + 左右留白）。
    public static func applyInputWell(
        _ field: UITextField,
        cornerRadius: CGFloat = GalleryMetrics.Radius.sm,
        height: CGFloat = 44
    ) {
        field.borderStyle = .none
        field.backgroundColor = GalleryPalette.recessedTrack
        field.textColor = GalleryPalette.inkPrimary
        field.tintColor = GalleryPalette.jadeMid
        field.layer.cornerRadius = cornerRadius
        field.layer.cornerCurve = .continuous
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 1))
        field.leftViewMode = .always
        if field.clearButtonMode == .never {
            field.rightView = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 1))
            field.rightViewMode = .always
        }
        field.heightAnchor.constraint(equalToConstant: height).isActive = true

        let updateBorder: (UITextField) -> Void = { target in
            let traits = target.traitCollection
            target.layer.borderWidth = 1 / max(1, traits.displayScale)
            target.layer.borderColor = GalleryPalette.hairline.resolvedColor(with: traits).cgColor
        }
        updateBorder(field)
        field.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (target: UITextField, _) in
            updateBorder(target)
        }
    }

    /// 为任意 UIControl / UIButton 附加统一弹性微交互按压动画与触感反馈（尊重减弱动态效果）。
    public static func attachTactileFeedback(
        to control: UIControl,
        pressedScale: CGFloat = 0.955,
        hapticStyle: UIImpactFeedbackGenerator.FeedbackStyle = .light
    ) {
        control.addAction(UIAction { [weak control] _ in
            guard let control else { return }
            if UIAccessibility.isReduceMotionEnabled {
                UIView.animate(withDuration: 0.10, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                    control.alpha = 0.82
                }
                return
            }
            UIView.animate(withDuration: 0.11, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                control.transform = CGAffineTransform(scaleX: pressedScale, y: pressedScale)
            }
        }, for: [.touchDown, .touchDragEnter])

        control.addAction(UIAction { [weak control] _ in
            guard let control else { return }
            if UIAccessibility.isReduceMotionEnabled {
                UIView.animate(withDuration: 0.14, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                    control.alpha = 1
                }
                return
            }
            UIView.animate(
                withDuration: 0.30,
                delay: 0,
                usingSpringWithDamping: 0.68,
                initialSpringVelocity: 0.55,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                control.transform = .identity
            }
        }, for: [.touchCancel, .touchDragExit, .touchUpOutside])

        control.addAction(UIAction { [weak control] _ in
            UIImpactFeedbackGenerator(style: hapticStyle).impactOccurred()
            guard let control else { return }
            if UIAccessibility.isReduceMotionEnabled {
                UIView.animate(withDuration: 0.14, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                    control.alpha = 1
                }
                return
            }
            UIView.animate(
                withDuration: 0.32,
                delay: 0,
                usingSpringWithDamping: 0.64,
                initialSpringVelocity: 0.6,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                control.transform = .identity
            }
        }, for: .touchUpInside)
    }

    /// 构造统一的「蝉翼翡翠青」主操作按钮（连续曲率 + 动态阴影 + 弹性按压微交互）。
    public static func makePrimaryJadeButton(
        title: String,
        symbol: String? = nil,
        height: CGFloat = 50,
        action: @escaping () -> Void
    ) -> UIButton {
        var config = UIButton.Configuration.filled()
        var attr = AttributedString(title)
        attr.font = .systemFont(ofSize: 15, weight: .semibold)
        config.attributedTitle = attr
        if let symbol {
            config.image = UIImage(
                systemName: symbol,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            )
            config.imagePadding = 8
        }
        config.cornerStyle = .fixed
        config.background.cornerRadius = GalleryMetrics.Radius.md
        config.baseBackgroundColor = GalleryPalette.jadeMid
        config.baseForegroundColor = .white

        let button = ShadowPathButton(configuration: config, primaryAction: UIAction { _ in action() })
        button.shadowCornerRadius = GalleryMetrics.Radius.md
        button.heightAnchor.constraint(equalToConstant: height).isActive = true
        button.layer.cornerCurve = .continuous
        let applyShadow: (UIButton) -> Void = { target in
            let traits = target.traitCollection
            let isDark = traits.userInterfaceStyle == .dark
            target.layer.shadowColor = GalleryPalette.jadeDeep.resolvedColor(with: traits).cgColor
            target.layer.shadowOpacity = isDark ? 0.38 : 0.26
            target.layer.shadowRadius = 12
            target.layer.shadowOffset = CGSize(width: 0, height: 6)
        }
        applyShadow(button)
        button.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (target: UIButton, _) in
            applyShadow(target)
        }
        attachTactileFeedback(to: button, pressedScale: 0.96, hapticStyle: .medium)
        return button
    }
}

// MARK: - 1. 瓷白石英液态玻璃分段胶囊（Porcelain-Quartz Segmented Capsule）

public struct GallerySegmentItem {
    public let title: String
    public let symbolName: String

    public init(title: String, symbolName: String) {
        self.title = title
        self.symbolName = symbolName
    }
}

/// 瓷白石英液态玻璃胶囊分段器：
/// - 干净内凹陶瓷底槽（零外围泥色光晕、零文字折射撕裂）
/// - 内嵌式瓷白石英液态玻璃透镜 + 速度耦合弹性拉伸（滑选时轻盈横向拉宽 + 回弹定焦）
public final class GallerySegmentedControl: UIControl, UIGestureRecognizerDelegate {
    public private(set) var selectedSegmentIndex: Int = 0
    public var onSelectionChanged: ((Int) -> Void)?
    /// 点击任意分段（包括当前已选中的分段）时触发，便于在系统锁屏态下再次轻点「锁屏」重新展开滑动锁屏条。
    public var onSegmentTapped: ((Int) -> Void)?

    private let items: [GallerySegmentItem]
    private let trackGlassView = UIVisualEffectView(effect: nil)
    private let trackSheenLayer = CAGradientLayer()
    private let thumbContainer = UIView()
    private let thumbGlassView = UIVisualEffectView(effect: nil)
    private let thumbSheenLayer = CAGradientLayer()
    private let stackView = UIStackView()
    private var buttons: [UIButton] = []
    private let selectionFeedback = UISelectionFeedbackGenerator()
    private let inset: CGFloat = 4
    private var isDraggingThumb = false
    private var dragPreviewIndex: Int = 0
    private var dragGrabOffsetX: CGFloat = 0
    private var lastPanX: CGFloat = 0
    private lazy var panGesture: UIPanGestureRecognizer = {
        let g = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        g.cancelsTouchesInView = true
        g.delegate = self
        return g
    }()
    private lazy var tapGesture: UITapGestureRecognizer = {
        let g = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        g.cancelsTouchesInView = true
        return g
    }()

    public init(items: [GallerySegmentItem], height: CGFloat = 52) {
        self.items = items
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: height).isActive = true
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configure() {
        backgroundColor = .clear

        // 干净内凹陶瓷底槽（取消外围大阴影以免产生脏色外晕）
        trackGlassView.isUserInteractionEnabled = false
        trackGlassView.clipsToBounds = true
        trackGlassView.layer.cornerCurve = .continuous
        trackGlassView.layer.borderWidth = 1 / UIScreen.main.scale
        addSubview(trackGlassView)

        trackSheenLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        trackSheenLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        trackGlassView.contentView.layer.addSublayer(trackSheenLayer)

        // 内嵌瓷白石英玻璃透镜滑块
        thumbContainer.backgroundColor = .clear
        thumbContainer.isUserInteractionEnabled = false
        thumbContainer.layer.shadowColor = UIColor.black.cgColor
        thumbContainer.layer.shadowOpacity = 0.11
        thumbContainer.layer.shadowRadius = 9
        thumbContainer.layer.shadowOffset = CGSize(width: 0, height: 3)
        addSubview(thumbContainer)

        thumbGlassView.isUserInteractionEnabled = false
        thumbGlassView.clipsToBounds = true
        thumbGlassView.layer.cornerCurve = .continuous
        thumbGlassView.layer.borderWidth = 1 / UIScreen.main.scale
        thumbContainer.addSubview(thumbGlassView)

        thumbSheenLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        thumbSheenLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        thumbGlassView.contentView.layer.addSublayer(thumbSheenLayer)

        stackView.axis = .horizontal
        stackView.distribution = .fillEqually
        stackView.spacing = 4
        stackView.isUserInteractionEnabled = false
        stackView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stackView)

        NSLayoutConstraint.activate([
            stackView.topAnchor.constraint(equalTo: topAnchor, constant: inset),
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            stackView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            stackView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset),
        ])

        for (index, item) in items.enumerated() {
            var config = UIButton.Configuration.plain()
            var attr = AttributedString(item.title)
            attr.font = .systemFont(ofSize: 13.5, weight: .semibold)
            config.attributedTitle = attr
            config.image = UIImage(
                systemName: item.symbolName,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold)
            )
            config.imagePadding = 5
            config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6)
            config.titleLineBreakMode = .byTruncatingTail
            config.background.backgroundColor = .clear

            let button = AccessibleSegmentButton(configuration: config)
            button.tag = index
            button.isUserInteractionEnabled = false
            button.accessibilityLabel = item.title
            button.onActivate = { [weak self] in
                self?.selectSegmentFromAccessibility(index)
            }
            button.configurationUpdateHandler = { btn in
                var updated = btn.configuration ?? UIButton.Configuration.plain()
                updated.background.backgroundColor = .clear
                btn.configuration = updated
            }
            stackView.addArrangedSubview(button)
            buttons.append(button)
        }
        accessibilityElements = buttons

        addGestureRecognizer(tapGesture)
        addGestureRecognizer(panGesture)
        tapGesture.require(toFail: panGesture)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: GallerySegmentedControl, _) in
            self.applyGlassMaterials()
            self.updateButtonColors(activeIndex: self.isDraggingThumb ? self.dragPreviewIndex : self.selectedSegmentIndex)
        }

        applyGlassMaterials()
        updateAppearance(animated: false)
    }

    private func applyGlassMaterials() {
        let isDark = traitCollection.userInterfaceStyle == .dark

        if #available(iOS 26.0, *) {
            let trackGlass = UIGlassEffect(style: .regular)
            trackGlass.tintColor = isDark
                ? UIColor(red: 0.11, green: 0.12, blue: 0.15, alpha: 0.72)
                : UIColor(red: 0.92, green: 0.93, blue: 0.95, alpha: 0.78)
            trackGlassView.effect = trackGlass

            let thumbGlass = UIGlassEffect(style: .regular)
            thumbGlass.isInteractive = true
            thumbGlass.tintColor = isDark
                ? UIColor(red: 0.21, green: 0.23, blue: 0.28, alpha: 0.90)
                : UIColor.white.withAlphaComponent(0.95)
            thumbGlassView.effect = thumbGlass
        } else {
            trackGlassView.effect = UIBlurEffect(style: isDark ? .systemThinMaterialDark : .systemUltraThinMaterialLight)
            trackGlassView.contentView.backgroundColor = isDark
                ? UIColor(red: 0.10, green: 0.11, blue: 0.14, alpha: 0.75)
                : UIColor(red: 0.92, green: 0.93, blue: 0.95, alpha: 0.80)

            thumbGlassView.effect = UIBlurEffect(style: isDark ? .systemChromeMaterialDark : .systemChromeMaterialLight)
            thumbGlassView.contentView.backgroundColor = isDark
                ? UIColor(red: 0.20, green: 0.22, blue: 0.26, alpha: 0.92)
                : UIColor.white.withAlphaComponent(0.96)
        }

        trackGlassView.layer.borderColor = isDark
            ? UIColor.white.withAlphaComponent(0.10).cgColor
            : UIColor.black.withAlphaComponent(0.06).cgColor
        trackSheenLayer.colors = isDark
            ? [UIColor.black.withAlphaComponent(0.16).cgColor, UIColor.clear.cgColor]
            : [UIColor.black.withAlphaComponent(0.035).cgColor, UIColor.clear.cgColor]

        thumbGlassView.layer.borderColor = isDark
            ? UIColor.white.withAlphaComponent(0.24).cgColor
            : UIColor.white.cgColor
        thumbSheenLayer.colors = isDark
            ? [UIColor.white.withAlphaComponent(0.20).cgColor, UIColor.clear.cgColor]
            : [UIColor.white.withAlphaComponent(0.85).cgColor, UIColor.clear.cgColor]

        thumbContainer.layer.shadowOpacity = isDark ? 0.36 : 0.11
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        trackGlassView.frame = bounds
        trackGlassView.layer.cornerRadius = bounds.height / 2
        trackSheenLayer.frame = trackGlassView.bounds
        if !isDraggingThumb {
            positionThumb(for: selectedSegmentIndex, animated: false)
        }
    }

    public func setSelectedIndex(_ index: Int, animated: Bool = true) {
        guard index >= 0, index < items.count else { return }
        selectedSegmentIndex = index
        if !isDraggingThumb { updateAppearance(animated: animated) }
    }

    public override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGesture {
            let velocity = panGesture.velocity(in: self)
            return abs(velocity.x) >= abs(velocity.y) * 0.6
        }
        return true
    }

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard !buttons.isEmpty, bounds.width > inset * 2 else { return }
        let x = gesture.location(in: self).x
        let index = segmentIndex(forX: x)
        if index == selectedSegmentIndex {
            onSegmentTapped?(index)
            return
        }
        commitSegmentSelection(index)
    }

    private func selectSegmentFromAccessibility(_ index: Int) {
        guard index >= 0, index < items.count else { return }
        if index == selectedSegmentIndex {
            onSegmentTapped?(index)
            return
        }
        commitSegmentSelection(index)
    }

    private func commitSegmentSelection(_ index: Int) {
        selectionFeedback.selectionChanged()
        selectedSegmentIndex = index
        // 点选切档时叠加瞬时速度弹性拉伸，落位回弹定焦
        UIView.animate(withDuration: 0.11, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.thumbContainer.transform = CGAffineTransform(scaleX: 1.09, y: 0.96)
        } completion: { _ in
            UIView.animate(withDuration: 0.30, delay: 0, usingSpringWithDamping: 0.68, initialSpringVelocity: 0.5, options: [.allowUserInteraction]) {
                self.thumbContainer.transform = .identity
            }
        }
        updateAppearance(animated: true)
        sendActions(for: .valueChanged)
        onSelectionChanged?(selectedSegmentIndex)
    }

    private func segmentWidth() -> CGFloat {
        let totalSpacing = CGFloat(max(0, buttons.count - 1)) * 4
        return max(1, (bounds.width - inset * 2 - totalSpacing) / CGFloat(max(1, buttons.count)))
    }

    private func segmentIndex(forX x: CGFloat) -> Int {
        let segW = segmentWidth()
        let raw = Int(floor((x - inset) / (segW + 4)))
        return min(max(raw, 0), max(0, buttons.count - 1))
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard !buttons.isEmpty, bounds.width > inset * 2 else { return }
        let locationX = gesture.location(in: self).x
        let segW = segmentWidth()
        let minCenterX = inset + segW / 2
        let maxCenterX = bounds.width - inset - segW / 2

        switch gesture.state {
        case .began:
            isDraggingThumb = true
            dragPreviewIndex = selectedSegmentIndex
            lastPanX = locationX
            let currentCenterX = thumbContainer.center.x
            dragGrabOffsetX = abs(locationX - currentCenterX) <= segW * 0.65 ? (locationX - currentCenterX) : 0
            selectionFeedback.prepare()
            UIView.animate(withDuration: 0.16, delay: 0, usingSpringWithDamping: 0.72, initialSpringVelocity: 0.4) {
                self.thumbContainer.transform = CGAffineTransform(scaleX: 1.06, y: 0.97)
            }
        case .changed:
            let targetCenterX = min(max(locationX - dragGrabOffsetX, minCenterX), maxCenterX)
            let speed = min(1.0, abs(locationX - lastPanX) / 16.0)
            lastPanX = locationX
            thumbContainer.center = CGPoint(x: targetCenterX, y: bounds.height / 2)
            thumbContainer.transform = CGAffineTransform(scaleX: 1.05 + speed * 0.09, y: 0.97 - speed * 0.025)
            let hoveredIndex = segmentIndex(forX: targetCenterX)
            if hoveredIndex != dragPreviewIndex {
                dragPreviewIndex = hoveredIndex
                selectionFeedback.selectionChanged()
                updateButtonColors(activeIndex: hoveredIndex)
            }
        case .ended, .cancelled, .failed:
            isDraggingThumb = false
            let finalCenterX = min(max(locationX - dragGrabOffsetX, minCenterX), maxCenterX)
            let targetIndex = gesture.state == .ended ? segmentIndex(forX: finalCenterX) : selectedSegmentIndex
            let changed = targetIndex != selectedSegmentIndex
            selectedSegmentIndex = targetIndex
            UIView.animate(
                withDuration: 0.36,
                delay: 0,
                usingSpringWithDamping: 0.70,
                initialSpringVelocity: 0.55,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                self.thumbContainer.transform = .identity
            }
            updateAppearance(animated: true)
            if changed {
                sendActions(for: .valueChanged)
                onSelectionChanged?(selectedSegmentIndex)
            }
        default:
            break
        }
    }

    private func updateAppearance(animated: Bool) {
        updateButtonColors(activeIndex: selectedSegmentIndex)
        positionThumb(for: selectedSegmentIndex, animated: animated)
    }

    private func updateButtonColors(activeIndex: Int) {
        for (index, button) in buttons.enumerated() {
            let isSelected = index == activeIndex
            var config = button.configuration ?? UIButton.Configuration.plain()
            config.baseForegroundColor = isSelected ? GalleryPalette.inkPrimary : GalleryPalette.inkSecondary
            config.background.backgroundColor = .clear
            button.configuration = config
            button.accessibilityTraits = isSelected ? [.button, .selected] : [.button]
        }
    }

    private func applyThumbGeometry(_ frame: CGRect) {
        let size = frame.size
        thumbContainer.bounds = CGRect(origin: .zero, size: size)
        thumbContainer.center = CGPoint(x: frame.midX, y: frame.midY)
        thumbGlassView.frame = CGRect(origin: .zero, size: size)
        let radius = size.height / 2
        thumbGlassView.layer.cornerRadius = radius
        thumbSheenLayer.frame = thumbGlassView.bounds
        thumbContainer.layer.shadowPath = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: radius).cgPath
    }

    private func positionThumb(for index: Int, animated: Bool) {
        guard !buttons.isEmpty, bounds.width > inset * 2 else { return }
        let totalSpacing = CGFloat(max(0, buttons.count - 1)) * 4
        let segWidth = (bounds.width - inset * 2 - totalSpacing) / CGFloat(buttons.count)
        let x = inset + CGFloat(index) * (segWidth + 4)
        let targetFrame = CGRect(x: x, y: inset, width: segWidth, height: bounds.height - inset * 2)

        if animated {
            UIView.animate(
                withDuration: 0.36,
                delay: 0,
                usingSpringWithDamping: 0.74,
                initialSpringVelocity: 0.55,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                self.applyThumbGeometry(targetFrame)
            }
        } else {
            applyThumbGeometry(targetFrame)
        }
    }
}

// MARK: - 2. 一体成型双区液态玻璃胶囊租约滑块（30m–4h 定时区 + 阻尼越界门 + ∞ 无限舱）

/// 精密闭合双纽线（Lemniscate）矢量 `∞` 视图，与 macOS `CicadaInfinityGlyph` 几何参数 1:1 同源。
public final class GalleryInfinityGlyphView: UIView {
    public var strokeColor: UIColor = GalleryPalette.inkSecondary {
        didSet { applyColors() }
    }

    public var lineWidth: CGFloat = 2.0 {
        didSet {
            baseLayer.lineWidth = lineWidth
            glintLayer.lineWidth = lineWidth + 0.3
        }
    }

    public var isLit: Bool = false {
        didSet {
            guard oldValue != isLit else { return }
            applyColors()
            updateGlintAnimation()
        }
    }

    private var ambientAnimationsEnabled = true
    private let baseLayer = CAShapeLayer()
    private let glintLayer = CAShapeLayer()

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear

        for layer in [baseLayer, glintLayer] {
            layer.fillColor = UIColor.clear.cgColor
            layer.lineCap = .round
            layer.lineJoin = .round
            self.layer.addSublayer(layer)
        }
        baseLayer.lineWidth = lineWidth
        glintLayer.lineWidth = lineWidth + 0.3
        glintLayer.strokeColor = UIColor.white.cgColor
        glintLayer.lineDashPattern = [14, 58]
        glintLayer.shadowColor = UIColor.white.cgColor
        glintLayer.shadowOpacity = 0.85
        glintLayer.shadowRadius = 3
        glintLayer.shadowOffset = .zero
        glintLayer.opacity = 0

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: GalleryInfinityGlyphView, _) in
            self.applyColors()
        }
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func setAmbientAnimationsActive(_ active: Bool) {
        ambientAnimationsEnabled = active
        updateGlintAnimation()
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        updateGlintAnimation()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let path = Self.makeInfinityPath(in: bounds)
        baseLayer.frame = bounds
        baseLayer.path = path
        glintLayer.frame = bounds
        glintLayer.path = path
    }

    private func applyColors() {
        let resolved = strokeColor.resolvedColor(with: traitCollection)
        baseLayer.strokeColor = resolved.cgColor
        baseLayer.shadowColor = isLit ? UIColor.white.cgColor : nil
        baseLayer.shadowOpacity = isLit ? 0.45 : 0
        baseLayer.shadowRadius = isLit ? 4 : 0
        baseLayer.shadowOffset = .zero
    }

    private func updateGlintAnimation() {
        let shouldAnimate = isLit && ambientAnimationsEnabled && !UIAccessibility.isReduceMotionEnabled && window != nil
        glintLayer.opacity = shouldAnimate ? 0.92 : 0
        if shouldAnimate {
            if glintLayer.animation(forKey: "infGlint") == nil {
                let anim = CABasicAnimation(keyPath: "lineDashPhase")
                anim.fromValue = 0
                anim.toValue = -72
                anim.duration = 2.8
                anim.repeatCount = .infinity
                anim.isRemovedOnCompletion = false
                glintLayer.add(anim, forKey: "infGlint")
            }
        } else {
            glintLayer.removeAnimation(forKey: "infGlint")
        }
    }

    public static func makeInfinityPath(in rect: CGRect) -> CGPath {
        let scale = min(rect.width / 28.0, rect.height / 14.0)
        let ox = rect.midX - 14.0 * scale
        let oy = rect.midY - 7.0 * scale
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * scale, y: oy + y * scale)
        }

        let path = UIBezierPath()
        path.move(to: pt(8.2, 3.2))
        path.addCurve(to: pt(3.0, 7.0), controlPoint1: pt(5.0, 3.2), controlPoint2: pt(3.0, 5.0))
        path.addCurve(to: pt(8.2, 10.8), controlPoint1: pt(3.0, 9.0), controlPoint2: pt(5.0, 10.8))
        path.addCurve(to: pt(14.0, 7.0), controlPoint1: pt(11.4, 10.8), controlPoint2: pt(13.0, 7.8))
        path.addCurve(to: pt(19.8, 3.2), controlPoint1: pt(15.0, 6.2), controlPoint2: pt(16.6, 3.2))
        path.addCurve(to: pt(25.0, 7.0), controlPoint1: pt(23.0, 3.2), controlPoint2: pt(25.0, 5.0))
        path.addCurve(to: pt(19.8, 10.8), controlPoint1: pt(25.0, 9.0), controlPoint2: pt(23.0, 10.8))
        path.addCurve(to: pt(14.0, 7.0), controlPoint1: pt(16.6, 10.8), controlPoint2: pt(15.0, 7.8))
        path.addCurve(to: pt(8.2, 3.2), controlPoint1: pt(13.0, 6.2), controlPoint2: pt(11.4, 3.2))
        path.close()
        return path.cgPath
    }
}

/// 一体成型双区液态玻璃胶囊租约滑块（方案 A）：
/// - 左 ~82% 为 `30m–4h` 定时区：旋转表盘、3 颗微刻度点、`4h` 分隔门线与像素级反色标签（避开白拨杆 `|`）
/// - 右 ~18% 为 `∞` 无限舱：定制矢量双纽线 `∞`；拖至 `4h` 触发阻尼停顿，继续右拉越界吸附进入无限防合盖
/// - 轻点右侧 `∞` 舱可一键开启无限防合盖；无限态下再次轻点 `∞` 舱可直接关闭防合盖恢复系统休眠
public final class GalleryLeaseSlider: UIControl, UIGestureRecognizerDelegate {
    public var minimumMinutes: Int = 30
    public var maximumMinutes: Int = 240
    public var stepMinutes: Int = 15
    public private(set) var minutes: Int = 120
    public private(set) var isInfinite: Bool = false

    public var onValueChanged: ((Int) -> Void)?
    public var onValueCommitted: ((Int) -> Void)?
    /// 拖拽预览回调：`(isInfinite, isPushingGate)`。
    public var onInfinitePreviewChanged: ((Bool, Bool) -> Void)?
    /// 确认切换无限模式回调：`true` 开启无限，`false` 再次点按关闭防合盖。
    public var onInfiniteCommitted: ((Bool) -> Void)?

    private let trackView = UIView()
    private let trackGradientLayer = CAGradientLayer()
    private var dotViews: [UIView] = []
    private let gateDividerView = UIView()
    private let fillContainer = UIView()
    private let fillGradientLayer = CAGradientLayer()
    private let auroraSweepLayer = CAGradientLayer()
    private let fillSheenLayer = CAGradientLayer()
    private let grabberBar = UIView()
    private let clockContainer = UIView()
    private let clockRingLayer = CAShapeLayer()
    private let clockHourLayer = CAShapeLayer()
    private let clockMinuteLayer = CAShapeLayer()
    private let steadyCoreContainer = UIView()
    private let steadyOuterRingLayer = CAShapeLayer()
    private let steadyInnerDotLayer = CAShapeLayer()
    private let rightDarkLabel = UILabel()
    private let rightWhiteLabel = UILabel()
    private let rightWhiteMaskLayer = CALayer()
    private let infinityGlyphView = GalleryInfinityGlyphView()
    private let capsuleRimView = UIView()

    private let haptic = UISelectionFeedbackGenerator()
    private let gateHaptic = UIImpactFeedbackGenerator(style: .rigid)
    private let commitHaptic = UIImpactFeedbackGenerator(style: .medium)
    private let infiniteHeavyHaptic = UIImpactFeedbackGenerator(style: .heavy)
    private lazy var panGesture: UIPanGestureRecognizer = {
        let g = UIPanGestureRecognizer(target: self, action: #selector(handleSliderPan(_:)))
        g.cancelsTouchesInView = true
        g.delegate = self
        return g
    }()
    private lazy var tapGesture: UITapGestureRecognizer = {
        let g = UITapGestureRecognizer(target: self, action: #selector(handleSliderTap(_:)))
        return g
    }()

    private let capsuleHeight: CGFloat = 46
    private var gatePushProgress: CGFloat = 0
    private var didHitGateDetent = false
    private var lastReportedGatePush = false
    private var ambientAnimationsEnabled = true

    public override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: capsuleHeight).isActive = true
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func setAmbientAnimationsActive(_ active: Bool) {
        ambientAnimationsEnabled = active
        infinityGlyphView.setAmbientAnimationsActive(active)
        updateAuroraAnimation()
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        updateAuroraAnimation()
    }

    private func configure() {
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
        accessibilityLabel = "唤醒时长"

        trackView.isUserInteractionEnabled = false
        trackView.clipsToBounds = true
        trackView.layer.cornerRadius = capsuleHeight / 2
        trackView.layer.cornerCurve = .continuous
        addSubview(trackView)

        trackGradientLayer.startPoint = CGPoint(x: 0.5, y: 0)
        trackGradientLayer.endPoint = CGPoint(x: 0.5, y: 1)
        trackView.layer.addSublayer(trackGradientLayer)

        for _ in 0 ..< 3 {
            let dot = UIView()
            dot.layer.cornerRadius = 2
            dot.isUserInteractionEnabled = false
            trackView.addSubview(dot)
            dotViews.append(dot)
        }

        // 4h / ∞ 微蚀刻分隔门线
        gateDividerView.isUserInteractionEnabled = false
        gateDividerView.layer.cornerRadius = 0.75
        addSubview(gateDividerView)

        // 翡翠青充盈流液柱
        fillContainer.isUserInteractionEnabled = false
        fillContainer.clipsToBounds = true
        fillContainer.layer.cornerCurve = .continuous
        addSubview(fillContainer)

        fillGradientLayer.startPoint = CGPoint(x: 0, y: 0.5)
        fillGradientLayer.endPoint = CGPoint(x: 1, y: 0.5)
        fillContainer.layer.addSublayer(fillGradientLayer)

        auroraSweepLayer.startPoint = CGPoint(x: 0, y: 0.2)
        auroraSweepLayer.endPoint = CGPoint(x: 1, y: 0.8)
        auroraSweepLayer.colors = [
            UIColor.clear.cgColor,
            UIColor.white.withAlphaComponent(0.20).cgColor,
            UIColor(red: 0.369, green: 0.918, blue: 0.831, alpha: 0.24).cgColor,
            UIColor.clear.cgColor,
        ]
        auroraSweepLayer.opacity = 0
        fillContainer.layer.addSublayer(auroraSweepLayer)

        fillSheenLayer.startPoint = CGPoint(x: 0.5, y: 0)
        fillSheenLayer.endPoint = CGPoint(x: 0.5, y: 0.72)
        fillContainer.layer.addSublayer(fillSheenLayer)

        // 液面前沿竖向微光拨杆 `|`
        grabberBar.backgroundColor = UIColor.white.withAlphaComponent(0.86)
        grabberBar.layer.cornerRadius = 1.5
        grabberBar.layer.shadowColor = UIColor.white.cgColor
        grabberBar.layer.shadowOpacity = 0.65
        grabberBar.layer.shadowRadius = 4
        grabberBar.layer.shadowOffset = .zero
        grabberBar.isUserInteractionEnabled = false
        fillContainer.addSubview(grabberBar)

        // 左侧动态旋转表盘图标
        clockContainer.isUserInteractionEnabled = false
        addSubview(clockContainer)
        for layer in [clockRingLayer, clockHourLayer, clockMinuteLayer] {
            layer.fillColor = UIColor.clear.cgColor
            layer.strokeColor = UIColor.white.cgColor
            layer.lineCap = .round
            clockContainer.layer.addSublayer(layer)
        }
        clockRingLayer.lineWidth = 1.5
        clockHourLayer.lineWidth = 1.6
        clockMinuteLayer.lineWidth = 1.35

        // 无限态左侧恒亮光环核心点
        steadyCoreContainer.isUserInteractionEnabled = false
        steadyCoreContainer.alpha = 0
        addSubview(steadyCoreContainer)
        steadyOuterRingLayer.fillColor = UIColor.clear.cgColor
        steadyOuterRingLayer.strokeColor = UIColor.white.withAlphaComponent(0.45).cgColor
        steadyOuterRingLayer.lineWidth = 1.4
        steadyInnerDotLayer.fillColor = UIColor.white.cgColor
        steadyCoreContainer.layer.addSublayer(steadyOuterRingLayer)
        steadyCoreContainer.layer.addSublayer(steadyInnerDotLayer)

        // 定时终点 `4h` 像素级反色标签对
        for label in [rightDarkLabel, rightWhiteLabel] {
            label.text = "4h"
            label.font = GalleryTypography.tabularCaption
            label.textAlignment = .right
            label.isUserInteractionEnabled = false
            addSubview(label)
        }
        rightWhiteLabel.textColor = .white
        rightWhiteMaskLayer.backgroundColor = UIColor.black.cgColor
        rightWhiteLabel.layer.mask = rightWhiteMaskLayer

        // 右侧 `∞` 无限舱矢量图标
        infinityGlyphView.lineWidth = 2.0
        addSubview(infinityGlyphView)

        // 外壳玻璃精雕细边
        capsuleRimView.isUserInteractionEnabled = false
        capsuleRimView.backgroundColor = .clear
        capsuleRimView.layer.cornerRadius = capsuleHeight / 2
        capsuleRimView.layer.cornerCurve = .continuous
        capsuleRimView.layer.borderWidth = 1
        addSubview(capsuleRimView)

        addGestureRecognizer(tapGesture)
        addGestureRecognizer(panGesture)
        tapGesture.require(toFail: panGesture)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: GalleryLeaseSlider, _) in
            self.applyThemeColors()
        }
        applyThemeColors()
    }

    private func chamberWidth(for totalWidth: CGFloat) -> CGFloat {
        min(60, max(48, totalWidth * 0.185))
    }

    private func applyThemeColors() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        trackGradientLayer.colors = isDark
            ? [UIColor(red: 0.12, green: 0.13, blue: 0.17, alpha: 1).cgColor, UIColor(red: 0.09, green: 0.10, blue: 0.13, alpha: 1).cgColor]
            : [UIColor(red: 0.925, green: 0.935, blue: 0.953, alpha: 1).cgColor, UIColor(red: 0.960, green: 0.968, blue: 0.980, alpha: 1).cgColor]

        let dotColor = isDark ? UIColor.white.withAlphaComponent(0.18) : UIColor.black.withAlphaComponent(0.14)
        dotViews.forEach { $0.backgroundColor = dotColor }

        gateDividerView.backgroundColor = isInfinite
            ? UIColor.white.withAlphaComponent(0.24)
            : (isDark ? UIColor.white.withAlphaComponent(0.16) : UIColor.black.withAlphaComponent(0.13))

        if isInfinite {
            fillGradientLayer.colors = [
                GalleryPalette.jadeInfDeep.resolvedColor(with: traitCollection).cgColor,
                GalleryPalette.jadeInfMid.resolvedColor(with: traitCollection).cgColor,
                GalleryPalette.jadeInfBright.resolvedColor(with: traitCollection).cgColor,
                GalleryPalette.jadeInfTeal.resolvedColor(with: traitCollection).cgColor,
            ]
        } else {
            fillGradientLayer.colors = [
                GalleryPalette.jadeDeep.resolvedColor(with: traitCollection).cgColor,
                GalleryPalette.jadeMid.resolvedColor(with: traitCollection).cgColor,
                GalleryPalette.jadeBright.resolvedColor(with: traitCollection).cgColor,
            ]
        }

        fillSheenLayer.colors = [
            UIColor.white.withAlphaComponent(0.32).cgColor,
            UIColor.white.withAlphaComponent(0.0).cgColor,
        ]
        rightDarkLabel.textColor = GalleryPalette.inkSecondary.resolvedColor(with: traitCollection)
        capsuleRimView.layer.borderColor = GalleryPalette.hairline.resolvedColor(with: traitCollection).cgColor

        if isInfinite {
            infinityGlyphView.strokeColor = .white
        } else if gatePushProgress > 0.15 {
            infinityGlyphView.strokeColor = GalleryPalette.jadeText
        } else {
            infinityGlyphView.strokeColor = GalleryPalette.inkSecondary
        }
        infinityGlyphView.isLit = isInfinite
    }

    private func updateAuroraAnimation() {
        let shouldAnimate = isInfinite && ambientAnimationsEnabled && !UIAccessibility.isReduceMotionEnabled && window != nil && bounds.width > 80
        auroraSweepLayer.opacity = shouldAnimate ? 1 : 0
        if shouldAnimate {
            let sweepW = max(96, bounds.width * 0.38)
            auroraSweepLayer.frame = CGRect(x: -sweepW, y: 0, width: sweepW, height: max(1, bounds.height - 4))
            if auroraSweepLayer.animation(forKey: "auroraSweep") == nil {
                let anim = CABasicAnimation(keyPath: "position.x")
                anim.fromValue = -sweepW * 0.6
                anim.toValue = bounds.width + sweepW * 0.8
                anim.duration = 4.2
                anim.repeatCount = .infinity
                anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                anim.isRemovedOnCompletion = false
                auroraSweepLayer.add(anim, forKey: "auroraSweep")
            }
        } else {
            auroraSweepLayer.removeAnimation(forKey: "auroraSweep")
        }
    }

    public func setMinutes(_ newMinutes: Int, animated: Bool = false) {
        let clamped = min(max(newMinutes, minimumMinutes), maximumMinutes)
        minutes = clamped
        updateAccessibilityValue()
        layoutCapsule(animated: animated)
    }

    public func setInfinite(_ infinite: Bool, animated: Bool = false) {
        guard isInfinite != infinite else { return }
        isInfinite = infinite
        gatePushProgress = 0
        updateAccessibilityValue()
        applyThemeColors()
        layoutCapsule(animated: animated)
        updateAuroraAnimation()
    }

    private func updateAccessibilityValue() {
        accessibilityValue = isInfinite ? "无限时长" : "\(minutes) 分钟"
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        layoutCapsule(animated: false)
        updateAuroraAnimation()
    }

    private func layoutCapsule(animated: Bool) {
        guard bounds.width > capsuleHeight + 48 else { return }
        let h = bounds.height
        let inset: CGFloat = 2
        let chamberW = chamberWidth(for: bounds.width)
        let gateX = max(h + 24, bounds.width - chamberW)
        let minFillW = h + 6
        let maxTimedFillW = max(minFillW, gateX - inset * 2)
        let fullInfFillW = max(minFillW, bounds.width - inset * 2)
        let frac = CGFloat(minutes - minimumMinutes) / CGFloat(max(1, maximumMinutes - minimumMinutes))
        let rubberOvershoot: CGFloat = isInfinite ? 0 : min(16, gatePushProgress * 16)
        let fillW = isInfinite
            ? fullInfFillW
            : minFillW + (maxTimedFillW - minFillW) * frac + rubberOvershoot

        let apply = {
            self.trackView.frame = self.bounds
            self.trackView.layer.cornerRadius = h / 2
            self.trackGradientLayer.frame = self.trackView.bounds
            self.capsuleRimView.frame = self.bounds
            self.capsuleRimView.layer.cornerRadius = h / 2

            let dotLeft: CGFloat = 48
            let dotRight: CGFloat = gateX - 44
            let dotSpan = max(1, dotRight - dotLeft)
            for (i, dot) in self.dotViews.enumerated() {
                let u = CGFloat(i + 1) / CGFloat(self.dotViews.count + 1)
                dot.frame = CGRect(x: dotLeft + dotSpan * u - 2, y: (h - 4) / 2, width: 4, height: 4)
            }

            let gateH = max(12, h - 20)
            self.gateDividerView.frame = CGRect(x: gateX - 0.75, y: (h - gateH) / 2, width: 1.5, height: gateH)

            let fillRect = CGRect(x: inset, y: inset, width: fillW, height: h - inset * 2)
            self.fillContainer.frame = fillRect
            self.fillContainer.layer.cornerRadius = fillRect.height / 2

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.trackGradientLayer.frame = self.trackView.bounds
            self.fillGradientLayer.frame = self.fillContainer.bounds
            self.fillSheenLayer.frame = self.fillContainer.bounds
            self.rightWhiteMaskLayer.frame = CGRect(x: 0, y: 0, width: fillRect.maxX, height: h)
            CATransaction.commit()

            let barH = fillRect.height * 0.40
            self.grabberBar.frame = CGRect(x: fillRect.width - 12, y: (fillRect.height - barH) / 2, width: 3, height: barH)
            self.grabberBar.layer.shadowPath = UIBezierPath(roundedRect: self.grabberBar.bounds, cornerRadius: 1.5).cgPath
            self.grabberBar.alpha = self.isInfinite ? 0 : 1

            let leftFrame = CGRect(x: 15, y: (h - 18) / 2, width: 18, height: 18)
            self.clockContainer.frame = leftFrame
            self.steadyCoreContainer.frame = leftFrame
            self.updateClockHands(progress: self.isInfinite ? 1 : frac)
            self.updateSteadyCorePaths()
            self.clockContainer.alpha = self.isInfinite ? 0 : 1
            self.clockContainer.transform = self.isInfinite ? CGAffineTransform(scaleX: 0.75, y: 0.75) : .identity
            self.steadyCoreContainer.alpha = self.isInfinite ? 1 : 0
            self.steadyCoreContainer.transform = self.isInfinite ? .identity : CGAffineTransform(scaleX: 0.75, y: 0.75)

            // `4h` 位于分隔门与白拨杆 `|` 左侧，杜绝重叠，无限态退隐降权
            let labelWidth = max(1, gateX - 22)
            let labelRect = CGRect(x: 0, y: 0, width: labelWidth, height: h)
            self.rightDarkLabel.frame = labelRect
            self.rightWhiteLabel.frame = labelRect
            let labelAlpha: CGFloat = self.isInfinite ? 0.26 : 1.0
            self.rightDarkLabel.alpha = labelAlpha
            self.rightWhiteLabel.alpha = labelAlpha

            let infW: CGFloat = 24
            let infH: CGFloat = 12
            let infCenterX = gateX + chamberW * 0.5
            self.infinityGlyphView.bounds = CGRect(x: 0, y: 0, width: infW, height: infH)
            self.infinityGlyphView.center = CGPoint(x: infCenterX, y: h * 0.5)
            let infScale: CGFloat = self.isInfinite ? 1.04 : (self.gatePushProgress > 0.15 ? 1.0 + self.gatePushProgress * 0.08 : 1.0)
            self.infinityGlyphView.transform = CGAffineTransform(scaleX: infScale, y: infScale)
        }

        if animated {
            UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.76, initialSpringVelocity: 0.45) {
                apply()
            }
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            apply()
            CATransaction.commit()
        }
    }

    private func updateClockHands(progress: CGFloat) {
        let c = CGPoint(x: 9, y: 9)
        let r: CGFloat = 7.5
        clockRingLayer.path = UIBezierPath(ovalIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)).cgPath

        let hourAngle = -.pi / 2 + (0.5 + progress * 3.5) * (.pi / 6)
        let hourPath = UIBezierPath()
        hourPath.move(to: c)
        hourPath.addLine(to: CGPoint(x: c.x + cos(hourAngle) * 3.8, y: c.y + sin(hourAngle) * 3.8))
        clockHourLayer.path = hourPath.cgPath

        let minAngle = -.pi / 2 + progress * .pi * 7.0
        let minPath = UIBezierPath()
        minPath.move(to: c)
        minPath.addLine(to: CGPoint(x: c.x + cos(minAngle) * 5.6, y: c.y + sin(minAngle) * 5.6))
        clockMinuteLayer.path = minPath.cgPath
    }

    private func updateSteadyCorePaths() {
        let c = CGPoint(x: 9, y: 9)
        let outerR: CGFloat = 7.2
        steadyOuterRingLayer.path = UIBezierPath(
            ovalIn: CGRect(x: c.x - outerR, y: c.y - outerR, width: outerR * 2, height: outerR * 2)
        ).cgPath
        let innerR: CGFloat = 3.4
        steadyInnerDotLayer.path = UIBezierPath(
            ovalIn: CGRect(x: c.x - innerR, y: c.y - innerR, width: innerR * 2, height: innerR * 2)
        ).cgPath
    }

    public override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGesture {
            let v = panGesture.velocity(in: self)
            return abs(v.x) >= abs(v.y) * 0.5
        }
        return true
    }

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    private var preDragMinutes: Int?
    private var preDragInfinite: Bool?
    var isAdjusting: Bool { preDragMinutes != nil }

    private func triggerInfiniteEngageHaptic() {
        infiniteHeavyHaptic.impactOccurred(intensity: 1.0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.065) { [weak self] in
            self?.gateHaptic.impactOccurred(intensity: 0.75)
        }
    }

    public override func accessibilityIncrement() {
        if isInfinite { return }
        if minutes >= maximumMinutes {
            setInfinite(true, animated: true)
            triggerInfiniteEngageHaptic()
            onInfinitePreviewChanged?(true, false)
            onInfiniteCommitted?(true)
            return
        }
        let next = min(maximumMinutes, minutes + stepMinutes)
        guard next != minutes else { return }
        setMinutes(next, animated: true)
        onValueChanged?(next)
        onValueCommitted?(next)
    }

    public override func accessibilityDecrement() {
        if isInfinite {
            setInfinite(false, animated: true)
            setMinutes(maximumMinutes, animated: true)
            haptic.selectionChanged()
            onInfinitePreviewChanged?(false, false)
            onValueChanged?(maximumMinutes)
            onValueCommitted?(maximumMinutes)
            return
        }
        let next = max(minimumMinutes, minutes - stepMinutes)
        guard next != minutes else { return }
        setMinutes(next, animated: true)
        onValueChanged?(next)
        onValueCommitted?(next)
    }

    @objc private func handleSliderTap(_ gesture: UITapGestureRecognizer) {
        let x = gesture.location(in: self).x
        let chamberW = chamberWidth(for: bounds.width)
        let gateX = max(bounds.height + 24, bounds.width - chamberW)

        if x >= gateX {
            let targetInfinite = !isInfinite
            setInfinite(targetInfinite, animated: true)
            if targetInfinite {
                triggerInfiniteEngageHaptic()
            } else {
                commitHaptic.impactOccurred()
            }
            onInfinitePreviewChanged?(targetInfinite, false)
            onInfiniteCommitted?(targetInfinite)
            return
        }

        let wasInfinite = isInfinite
        if wasInfinite {
            isInfinite = false
            applyThemeColors()
            updateAuroraAnimation()
        }
        let changed = updateTimedMinutes(forLocationX: x)
        updateAccessibilityValue()
        layoutCapsule(animated: true)
        commitHaptic.impactOccurred()
        if wasInfinite {
            onInfinitePreviewChanged?(false, false)
        }
        if changed || wasInfinite {
            onValueChanged?(minutes)
        }
        onValueCommitted?(minutes)
    }

    @objc private func handleSliderPan(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            preDragMinutes = minutes
            preDragInfinite = isInfinite
            didHitGateDetent = false
            lastReportedGatePush = false
            haptic.prepare()
            gateHaptic.prepare()
            commitHaptic.prepare()
            infiniteHeavyHaptic.prepare()
            UIView.animate(withDuration: 0.16, delay: 0, usingSpringWithDamping: 0.74, initialSpringVelocity: 0.4) {
                self.transform = CGAffineTransform(scaleX: 1.008, y: 0.972)
            }
            updateForPanLocationX(gesture.location(in: self).x)
        case .changed:
            updateForPanLocationX(gesture.location(in: self).x)
        case .ended, .cancelled, .failed:
            let startedInfinite = preDragInfinite ?? false
            let originalMinutes = preDragMinutes ?? minutes
            if gesture.state == .ended {
                updateForPanLocationX(gesture.location(in: self).x)
            } else {
                isInfinite = startedInfinite
                minutes = originalMinutes
                applyThemeColors()
                updateAuroraAnimation()
                onInfinitePreviewChanged?(startedInfinite, false)
                onValueChanged?(originalMinutes)
            }
            preDragMinutes = nil
            preDragInfinite = nil
            gatePushProgress = 0
            didHitGateDetent = false
            if lastReportedGatePush {
                lastReportedGatePush = false
                onInfinitePreviewChanged?(isInfinite, false)
            }
            updateAccessibilityValue()
            applyThemeColors()
            layoutCapsule(animated: true)
            UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.68, initialSpringVelocity: 0.5) {
                self.transform = .identity
            }
            if gesture.state == .ended {
                if isInfinite {
                    if !startedInfinite {
                        onInfiniteCommitted?(true)
                    }
                } else {
                    commitHaptic.impactOccurred()
                    onValueCommitted?(minutes)
                }
            }
        default:
            break
        }
    }

    private func updateForPanLocationX(_ locationX: CGFloat) {
        let chamberW = chamberWidth(for: bounds.width)
        let gateX = max(bounds.height + 24, bounds.width - chamberW)

        if locationX > gateX {
            let overshoot = (locationX - gateX) / max(1, chamberW)
            if overshoot >= 0.44 || (isInfinite && overshoot >= 0.12) {
                let entered = !isInfinite
                if entered {
                    isInfinite = true
                    triggerInfiniteEngageHaptic()
                    applyThemeColors()
                    updateAuroraAnimation()
                }
                gatePushProgress = 0
                didHitGateDetent = false
                if entered || lastReportedGatePush {
                    lastReportedGatePush = false
                    onInfinitePreviewChanged?(true, false)
                }
                updateAccessibilityValue()
                layoutCapsule(animated: entered)
            } else {
                let exited = isInfinite
                if exited {
                    isInfinite = false
                    haptic.selectionChanged()
                    applyThemeColors()
                    updateAuroraAnimation()
                }
                let minsChanged = (minutes != maximumMinutes)
                minutes = maximumMinutes
                if !didHitGateDetent {
                    didHitGateDetent = true
                    gateHaptic.impactOccurred(intensity: 0.65)
                }
                gatePushProgress = min(1, max(0, overshoot / 0.44))
                let isPushing = gatePushProgress > 0.08
                if minsChanged || exited {
                    onValueChanged?(minutes)
                }
                if exited || isPushing != lastReportedGatePush || (isPushing && minsChanged) {
                    lastReportedGatePush = isPushing
                    onInfinitePreviewChanged?(false, isPushing)
                }
                updateAccessibilityValue()
                applyThemeColors()
                layoutCapsule(animated: false)
            }
            return
        }

        let exitedInfinite = isInfinite
        if exitedInfinite {
            isInfinite = false
            haptic.selectionChanged()
            applyThemeColors()
            updateAuroraAnimation()
        }
        if gatePushProgress != 0 {
            gatePushProgress = 0
            applyThemeColors()
        }
        didHitGateDetent = false
        if exitedInfinite || lastReportedGatePush {
            lastReportedGatePush = false
            onInfinitePreviewChanged?(false, false)
        }
        let changed = updateTimedMinutes(forLocationX: locationX)
        if changed || exitedInfinite {
            updateAccessibilityValue()
            if changed {
                haptic.selectionChanged()
            }
            layoutCapsule(animated: false)
            onValueChanged?(minutes)
        }
    }

    @discardableResult
    private func updateTimedMinutes(forLocationX locationX: CGFloat) -> Bool {
        let inset: CGFloat = 2
        let chamberW = chamberWidth(for: bounds.width)
        let gateX = max(bounds.height + 24, bounds.width - chamberW)
        let minFillW = bounds.height + 6
        let maxTimedFillW = max(minFillW, gateX - inset * 2)
        let usableWidth = max(1, maxTimedFillW - minFillW)
        // 对齐视觉上的竖向触控拨杆 `grabberBar` 中心（fillRect.maxX - 10.5），消除拖拽偏移感。
        let grabberMinX = inset + minFillW - 10.5
        let frac = min(max((locationX - grabberMinX) / usableWidth, 0), 1)
        let raw = Double(minimumMinutes) + Double(frac) * Double(maximumMinutes - minimumMinutes)
        let snapped = Int((raw / Double(stepMinutes)).rounded()) * stepMinutes
        let clamped = min(max(snapped, minimumMinutes), maximumMinutes)
        guard clamped != minutes else { return false }
        minutes = clamped
        return true
    }
}

// MARK: - 3. 蝉翼翡翠青液态玻璃流体开关（Forest Jade Liquid Glass Fluid Toggle）

/// 吸收 WebGL2 Fluid Toggle 精髓的原生 UIKit 液态玻璃流体开关：
/// - 56×30 内凹陶瓷轨道 + 9 条精密竖向刻度线（在翡翠青流液覆盖下自动反色为亮白）
/// - 透明光学石英水滴球滑钮 + 切换/拖拽时触发横向流体拉伸（+22% W / -4% H）与落位回圆
public final class CicadaFluidToggleView: UIControl, UIGestureRecognizerDelegate {
    public private(set) var isOn: Bool = false
    public var onValueChanged: ((Bool) -> Void)?

    private let trackView = UIView()
    private let trackGradient = CAGradientLayer()
    private let activeFillView = UIView()
    private let activeGradient = CAGradientLayer()
    private let ticksLayer = CAShapeLayer()
    private let activeTicksLayer = CAShapeLayer()
    private let activeTicksMask = CALayer()
    private let thumbView = UIView()
    private let thumbGlassGradient = CAGradientLayer()
    private let thumbDomeHighlight = CAGradientLayer()

    private let impact = UIImpactFeedbackGenerator(style: .light)
    private var progress: CGFloat = 0
    private var isDragging = false
    private let toggleWidth: CGFloat = 56
    private let toggleHeight: CGFloat = 30

    private lazy var tapGesture = UITapGestureRecognizer(target: self, action: #selector(handleTap))
    private lazy var panGesture: UIPanGestureRecognizer = {
        let g = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        g.delegate = self
        return g
    }()

    public override var intrinsicContentSize: CGSize {
        CGSize(width: toggleWidth, height: toggleHeight)
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: toggleWidth).isActive = true
        heightAnchor.constraint(equalToConstant: toggleHeight).isActive = true
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configure() {
        isAccessibilityElement = true
        accessibilityTraits = .button

        trackView.isUserInteractionEnabled = false
        trackView.clipsToBounds = true
        trackView.layer.cornerRadius = toggleHeight / 2
        trackView.layer.cornerCurve = .continuous
        trackView.layer.borderWidth = 1 / UIScreen.main.scale
        addSubview(trackView)

        trackGradient.startPoint = CGPoint(x: 0.5, y: 0)
        trackGradient.endPoint = CGPoint(x: 0.5, y: 1)
        trackView.layer.addSublayer(trackGradient)

        activeFillView.isUserInteractionEnabled = false
        activeFillView.clipsToBounds = true
        activeFillView.layer.cornerRadius = toggleHeight / 2
        activeFillView.layer.cornerCurve = .continuous
        trackView.addSubview(activeFillView)

        activeGradient.startPoint = CGPoint(x: 0, y: 0.5)
        activeGradient.endPoint = CGPoint(x: 1, y: 0.5)
        activeFillView.layer.addSublayer(activeGradient)

        // 9 条精密竖向刻度线（双层反色）
        ticksLayer.lineCap = .round
        ticksLayer.lineWidth = 1.3
        trackView.layer.addSublayer(ticksLayer)

        activeTicksLayer.lineCap = .round
        activeTicksLayer.lineWidth = 1.3
        activeTicksLayer.strokeColor = UIColor.white.withAlphaComponent(0.55).cgColor
        activeTicksMask.backgroundColor = UIColor.black.cgColor
        activeTicksLayer.mask = activeTicksMask
        trackView.layer.addSublayer(activeTicksLayer)

        // 透明光学石英水滴球滑钮
        thumbView.isUserInteractionEnabled = false
        thumbView.layer.cornerCurve = .continuous
        thumbView.layer.borderWidth = 1
        thumbView.layer.shadowColor = UIColor.black.cgColor
        thumbView.layer.shadowOpacity = 0.22
        thumbView.layer.shadowRadius = 5
        thumbView.layer.shadowOffset = CGSize(width: 0, height: 2)
        addSubview(thumbView)

        thumbGlassGradient.startPoint = CGPoint(x: 0.1, y: 0.0)
        thumbGlassGradient.endPoint = CGPoint(x: 0.9, y: 1.0)
        thumbGlassGradient.masksToBounds = true
        thumbView.layer.addSublayer(thumbGlassGradient)

        thumbDomeHighlight.type = .radial
        thumbDomeHighlight.startPoint = CGPoint(x: 0.32, y: 0.26)
        thumbDomeHighlight.endPoint = CGPoint(x: 0.95, y: 0.95)
        thumbDomeHighlight.colors = [
            UIColor.white.withAlphaComponent(0.95).cgColor,
            UIColor.white.withAlphaComponent(0.0).cgColor,
        ]
        thumbDomeHighlight.masksToBounds = true
        thumbView.layer.addSublayer(thumbDomeHighlight)

        addGestureRecognizer(tapGesture)
        addGestureRecognizer(panGesture)
        tapGesture.require(toFail: panGesture)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: CicadaFluidToggleView, _) in
            self.applyTheme()
        }
        applyTheme()
    }

    private func applyTheme() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        trackGradient.colors = isDark
            ? [UIColor(red: 0.11, green: 0.12, blue: 0.15, alpha: 1).cgColor, UIColor(red: 0.16, green: 0.17, blue: 0.21, alpha: 1).cgColor]
            : [UIColor(red: 0.89, green: 0.91, blue: 0.94, alpha: 1).cgColor, UIColor(red: 0.95, green: 0.96, blue: 0.98, alpha: 1).cgColor]
        trackView.layer.borderColor = (isDark ? UIColor.white.withAlphaComponent(0.12) : UIColor.black.withAlphaComponent(0.08)).cgColor

        activeGradient.colors = [
            GalleryPalette.jadeDeep.resolvedColor(with: traitCollection).cgColor,
            GalleryPalette.jadeMid.resolvedColor(with: traitCollection).cgColor,
            GalleryPalette.jadeBright.resolvedColor(with: traitCollection).cgColor,
        ]
        ticksLayer.strokeColor = (isDark ? UIColor.white.withAlphaComponent(0.20) : UIColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 0.18)).cgColor

        thumbGlassGradient.colors = [
            UIColor.white.withAlphaComponent(0.94).cgColor,
            UIColor(red: 0.93, green: 0.98, blue: 0.96, alpha: 0.80).cgColor,
        ]
        thumbView.layer.borderColor = UIColor.white.cgColor
    }

    public func setOn(_ on: Bool, animated: Bool) {
        isOn = on
        accessibilityValue = on ? "已开启" : "已关闭"
        guard !isDragging else { return }
        progress = on ? 1 : 0
        if animated {
            animateThumbTransition(to: progress)
        } else {
            layoutToggle(stretch: 0)
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        trackView.frame = bounds
        trackGradient.frame = trackView.bounds
        rebuildTicksPath()
        layoutToggle(stretch: 0)
    }

    private func rebuildTicksPath() {
        let path = UIBezierPath()
        let count = 9
        let startX = toggleHeight * 0.38
        let endX = toggleWidth - toggleHeight * 0.38
        let midY = toggleHeight * 0.5
        for i in 0 ..< count {
            let u = CGFloat(i) / CGFloat(count - 1)
            let tx = startX + (endX - startX) * u
            let halfH: CGFloat = (i % 2 == 0) ? 5.2 : 3.4
            path.move(to: CGPoint(x: tx, y: midY - halfH))
            path.addLine(to: CGPoint(x: tx, y: midY + halfH))
        }
        ticksLayer.path = path.cgPath
        activeTicksLayer.path = path.cgPath
    }

    private func layoutToggle(stretch: CGFloat) {
        let margin: CGFloat = 3
        let baseD = toggleHeight - margin * 2
        let travel = toggleWidth - margin * 2 - baseD
        let centerX = margin + baseD * 0.5 + travel * progress
        let w = baseD * (1.0 + min(0.24, stretch * 0.24))
        let h = baseD * (1.0 - min(0.05, stretch * 0.045))

        let fillW = toggleHeight + (toggleWidth - toggleHeight) * progress
        activeFillView.frame = CGRect(x: 0, y: 0, width: fillW, height: toggleHeight)
        activeFillView.alpha = min(1, progress * 1.5)
        activeGradient.frame = CGRect(x: 0, y: 0, width: toggleWidth, height: toggleHeight)
        activeTicksMask.frame = CGRect(x: 0, y: 0, width: fillW - 4, height: toggleHeight)

        thumbView.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        thumbView.center = CGPoint(x: centerX, y: toggleHeight * 0.5)
        thumbView.layer.cornerRadius = h * 0.5
        thumbView.layer.shadowPath = UIBezierPath(roundedRect: thumbView.bounds, cornerRadius: h * 0.5).cgPath
        thumbGlassGradient.frame = thumbView.bounds
        thumbGlassGradient.cornerRadius = h * 0.5
        thumbDomeHighlight.frame = thumbView.bounds
        thumbDomeHighlight.cornerRadius = h * 0.5
    }

    private func animateThumbTransition(to target: CGFloat) {
        // 中段弹性拉伸 + 到达后弹性回圆
        UIView.animate(withDuration: 0.11, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.progress = target
            self.layoutToggle(stretch: 0.92)
        } completion: { _ in
            UIView.animate(withDuration: 0.30, delay: 0, usingSpringWithDamping: 0.62, initialSpringVelocity: 0.55, options: [.allowUserInteraction]) {
                self.layoutToggle(stretch: 0)
            }
        }
    }

    public override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGesture {
            let v = panGesture.velocity(in: self)
            return abs(v.x) >= abs(v.y) * 0.5
        }
        return true
    }

    public override func accessibilityActivate() -> Bool {
        handleTap()
        return true
    }

    @objc private func handleTap() {
        let next = !isOn
        isOn = next
        accessibilityValue = next ? "已开启" : "已关闭"
        impact.impactOccurred()
        animateThumbTransition(to: next ? 1 : 0)
        sendActions(for: .valueChanged)
        onValueChanged?(next)
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let margin: CGFloat = 3
        let baseD = toggleHeight - margin * 2
        let travel = max(1, toggleWidth - margin * 2 - baseD)
        let x = gesture.location(in: self).x

        switch gesture.state {
        case .began:
            isDragging = true
            impact.prepare()
        case .changed:
            let nextProg = min(max((x - margin - baseD * 0.5) / travel, 0), 1)
            let speed = min(1, abs(nextProg - progress) * 8)
            progress = nextProg
            layoutToggle(stretch: max(0.35, speed))
        case .ended, .cancelled, .failed:
            isDragging = false
            let next = gesture.state == .ended ? progress >= 0.5 : isOn
            let changed = next != isOn
            isOn = next
            accessibilityValue = next ? "已开启" : "已关闭"
            if changed { impact.impactOccurred() }
            UIView.animate(withDuration: 0.30, delay: 0, usingSpringWithDamping: 0.66, initialSpringVelocity: 0.5) {
                self.progress = next ? 1 : 0
                self.layoutToggle(stretch: 0)
            }
            if changed {
                sendActions(for: .valueChanged)
                onValueChanged?(next)
            }
        default:
            break
        }
    }
}

private final class AccessibleSegmentButton: UIButton {
    var onActivate: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        onActivate?()
        return true
    }
}

public enum HardwareCutoutLoader {
    private struct CacheKey: Hashable {
        let formFactor: MacFormFactor
        let maxPixelSize: Int
    }

    /// Hero 展示区固定高度（pt），用于按屏幕倍率计算默认降采样像素上限。
    public static let defaultHeroDisplayHeight: CGFloat = 148

    private static let lock = NSLock()
    private static var cache: [CacheKey: UIImage] = [:]

    public static func image(for formFactor: MacFormFactor, maxPixelSize: Int? = nil) -> UIImage? {
        let scale = currentDisplayScale()
        let resolvedMaxPixelSize = max(1, maxPixelSize ?? Int(ceil(defaultHeroDisplayHeight * scale)))
        let key = CacheKey(formFactor: formFactor, maxPixelSize: resolvedMaxPixelSize)
        if let cached = lock.withLock({ cache[key] }) {
            return cached
        }

        guard let url = resourceURL(for: formFactor) else {
            return UIImage(systemName: formFactor.symbolName)
        }

        let decoded = loadDownsampledImage(from: url, maxPixelSize: resolvedMaxPixelSize, scale: scale)
            ?? UIImage(contentsOfFile: url.path)

        if let decoded {
            lock.withLock {
                cache[key] = decoded
            }
            return decoded
        }
        return UIImage(systemName: formFactor.symbolName)
    }

    public static func clearCache() {
        lock.withLock {
            cache.removeAll()
        }
    }

    private static func currentDisplayScale() -> CGFloat {
        let traitScale = UITraitCollection.current.displayScale
        if traitScale > 0 {
            return traitScale
        }
        if Thread.isMainThread {
            return MainActor.assumeIsolated {
                for scene in UIApplication.shared.connectedScenes {
                    if let windowScene = scene as? UIWindowScene, windowScene.screen.scale > 0 {
                        return windowScene.screen.scale
                    }
                }
                return 3.0
            }
        }
        return 3.0
    }

    private static func resourceURL(for formFactor: MacFormFactor) -> URL? {
        if let url = Bundle.module.url(
            forResource: formFactor.cutoutResourceName,
            withExtension: "png",
            subdirectory: "HardwareCutouts"
        ) {
            return url
        }
        return Bundle.module.url(forResource: formFactor.cutoutResourceName, withExtension: "png")
    }

    private static func loadDownsampledImage(from url: URL, maxPixelSize: Int, scale: CGFloat) -> UIImage? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            return nil
        }
        let image = UIImage(cgImage: cgImage, scale: scale, orientation: .up)
        return image.preparingForDisplay() ?? image
    }
}
#endif
