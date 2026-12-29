#if canImport(UIKit)
import UIKit

/// 哨兵熔岩琥珀一体成型液态玻璃滑动锁屏控件（Sentry Amber-Ember Liquid Glass Slide-to-Lock）：
/// - 与时间滑块完全同源的一体化玻璃舱体语言（零丑陋独立圆块）
/// - 熔岩琥珀（`#B83B0B → #EA580C → #FB923C`）高能液柱推进 + 前沿微光竖向拨杆 `|`
/// - 左侧挂锁图标在推进超过 72% 时平滑闭合 + 右侧引导箭头 `› ›` + 居中像素级反色提示文字
public final class SlideToLockView: UIView, UIGestureRecognizerDelegate {
    public var onConfirmed: (() -> Void)?

    private let trackView = UIView()
    private let fillContainer = UIView()
    private let fillGradientLayer = CAGradientLayer()
    private let fillSheenLayer = CAGradientLayer()
    private let grabberBar = UIView()
    private let lockIconView = UIImageView()
    private let promptEmberLabel = UILabel()
    private let promptWhiteLabel = UILabel()
    private let promptWhiteMask = CALayer()
    private let chevronLabel = UILabel()
    private let rimView = UIView()

    private let tickHaptic = UISelectionFeedbackGenerator()
    private let confirmHaptic = UIImpactFeedbackGenerator(style: .heavy)
    private var progress: CGFloat = 0
    private var lastTickBucket: Int = 0
    private var isLockClosed = false
    private var isPendingLock = false

    private lazy var panGesture: UIPanGestureRecognizer = {
        let g = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        g.cancelsTouchesInView = true
        g.delegate = self
        return g
    }()

    private let capsuleHeight: CGFloat = 52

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

    private func configure() {
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = "滑动锁屏"
        accessibilityHint = "双击立即锁定电脑屏幕"

        trackView.isUserInteractionEnabled = false
        trackView.clipsToBounds = true
        trackView.layer.cornerRadius = capsuleHeight / 2
        trackView.layer.cornerCurve = .continuous
        addSubview(trackView)

        fillContainer.isUserInteractionEnabled = false
        fillContainer.clipsToBounds = true
        fillContainer.layer.cornerCurve = .continuous
        addSubview(fillContainer)

        fillGradientLayer.startPoint = CGPoint(x: 0, y: 0.5)
        fillGradientLayer.endPoint = CGPoint(x: 1, y: 0.5)
        fillGradientLayer.colors = [
            GalleryPalette.emberDeep.cgColor,
            GalleryPalette.emberMid.cgColor,
            GalleryPalette.emberBright.cgColor,
        ]
        fillContainer.layer.addSublayer(fillGradientLayer)

        fillSheenLayer.startPoint = CGPoint(x: 0.5, y: 0)
        fillSheenLayer.endPoint = CGPoint(x: 0.5, y: 0.65)
        fillSheenLayer.colors = [
            UIColor.white.withAlphaComponent(0.32).cgColor,
            UIColor.white.withAlphaComponent(0.0).cgColor,
        ]
        fillContainer.layer.addSublayer(fillSheenLayer)

        grabberBar.backgroundColor = UIColor.white.withAlphaComponent(0.88)
        grabberBar.layer.cornerRadius = 1.5
        grabberBar.layer.shadowColor = UIColor.white.cgColor
        grabberBar.layer.shadowOpacity = 0.70
        grabberBar.layer.shadowRadius = 4
        grabberBar.layer.shadowOffset = .zero
        grabberBar.isUserInteractionEnabled = false
        fillContainer.addSubview(grabberBar)

        lockIconView.image = UIImage(
            systemName: "lock.open.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        )
        lockIconView.tintColor = .white
        lockIconView.contentMode = .scaleAspectFit
        lockIconView.isUserInteractionEnabled = false
        addSubview(lockIconView)

        for label in [promptEmberLabel, promptWhiteLabel] {
            label.text = "滑动锁屏"
            label.font = GalleryTypography.bodyStrong
            label.adjustsFontForContentSizeCategory = true
            label.textAlignment = .center
            label.isUserInteractionEnabled = false
            addSubview(label)
        }
        promptWhiteLabel.textColor = .white
        promptWhiteMask.backgroundColor = UIColor.black.cgColor
        promptWhiteLabel.layer.mask = promptWhiteMask

        chevronLabel.text = "› ›"
        chevronLabel.font = .systemFont(ofSize: 15, weight: .bold)
        chevronLabel.textAlignment = .right
        chevronLabel.isUserInteractionEnabled = false
        addSubview(chevronLabel)

        rimView.isUserInteractionEnabled = false
        rimView.backgroundColor = .clear
        rimView.layer.cornerRadius = capsuleHeight / 2
        rimView.layer.cornerCurve = .continuous
        rimView.layer.borderWidth = 1
        addSubview(rimView)

        addGestureRecognizer(panGesture)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: SlideToLockView, _) in
            self.applyTheme()
        }
        applyTheme()
    }

    private func applyTheme() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        trackView.backgroundColor = isDark
            ? UIColor(red: 0.14, green: 0.10, blue: 0.09, alpha: 1)
            : UIColor(red: 0.992, green: 0.962, blue: 0.942, alpha: 1)
        promptEmberLabel.textColor = isDark
            ? GalleryPalette.emberBright.withAlphaComponent(0.90)
            : GalleryPalette.emberDeep.withAlphaComponent(0.88)
        chevronLabel.textColor = isDark ? GalleryPalette.emberBright : GalleryPalette.emberMid
        rimView.layer.borderColor = GalleryPalette.emberMid.withAlphaComponent(isDark ? 0.38 : 0.26).cgColor
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        layoutCapsule()
    }

    private func layoutCapsule() {
        guard bounds.width > capsuleHeight else { return }
        let h = bounds.height
        let inset: CGFloat = 2
        let minFillW = h + 8
        let fillW = minFillW + (bounds.width - inset * 2 - minFillW) * progress

        trackView.frame = bounds
        trackView.layer.cornerRadius = h / 2
        rimView.frame = bounds
        rimView.layer.cornerRadius = h / 2

        let fillRect = CGRect(x: inset, y: inset, width: fillW, height: h - inset * 2)
        fillContainer.frame = fillRect
        fillContainer.layer.cornerRadius = fillRect.height / 2
        fillGradientLayer.frame = fillContainer.bounds
        fillSheenLayer.frame = fillContainer.bounds

        let barH = fillRect.height * 0.40
        grabberBar.frame = CGRect(x: fillRect.width - 13, y: (fillRect.height - barH) / 2, width: 3, height: barH)
        grabberBar.layer.shadowPath = UIBezierPath(roundedRect: grabberBar.bounds, cornerRadius: 1.5).cgPath

        lockIconView.frame = CGRect(x: 18, y: (h - 20) / 2, width: 20, height: 20)

        let promptRect = CGRect(x: 20, y: 0, width: bounds.width - 20, height: h)
        promptEmberLabel.frame = promptRect
        promptWhiteLabel.frame = promptRect
        promptWhiteMask.frame = CGRect(x: 0, y: 0, width: max(0, fillRect.maxX - 20), height: h)

        chevronLabel.frame = CGRect(x: bounds.width - 44, y: 0, width: 28, height: h)
        chevronLabel.alpha = max(0, 1 - progress * 2.2)

        let shouldClose = progress > 0.72
        if shouldClose != isLockClosed {
            isLockClosed = shouldClose
            lockIconView.image = UIImage(
                systemName: shouldClose ? "lock.fill" : "lock.open.fill",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            )
            UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.62, initialSpringVelocity: 0.6) {
                self.lockIconView.transform = shouldClose ? CGAffineTransform(scaleX: 1.12, y: 1.12) : .identity
            }
        }
    }

    public func setPending(_ pending: Bool) {
        isPendingLock = pending
        panGesture.isEnabled = !pending
        let labelText = pending ? "正在锁屏…" : "滑动锁屏"
        promptEmberLabel.text = labelText
        promptWhiteLabel.text = labelText
        if pending {
            progress = 1
            layoutCapsule()
        } else {
            resetAnimated()
        }
    }

    public func reset(animated: Bool = true) {
        isPendingLock = false
        panGesture.isEnabled = true
        promptEmberLabel.text = "滑动锁屏"
        promptWhiteLabel.text = "滑动锁屏"
        if animated {
            resetAnimated()
        } else {
            lastTickBucket = 0
            progress = 0
            layoutCapsule()
        }
    }

    public override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGesture {
            guard !isPendingLock else { return false }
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

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let minFillW = bounds.height + 8
        let usable = max(1, bounds.width - 4 - minFillW)

        switch gesture.state {
        case .began:
            tickHaptic.prepare()
            confirmHaptic.prepare()
            if !UIAccessibility.isReduceMotionEnabled {
                UIView.animate(withDuration: 0.16) {
                    self.transform = CGAffineTransform(scaleX: 1.005, y: 0.975)
                }
            }
        case .changed:
            let tx = gesture.translation(in: self).x
            progress = min(max(tx / usable, 0), 1)
            let bucket = Int(progress * 5)
            if bucket != lastTickBucket {
                lastTickBucket = bucket
                tickHaptic.selectionChanged()
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layoutCapsule()
            CATransaction.commit()
        case .ended, .cancelled, .failed:
            let confirmed = gesture.state == .ended && progress >= 0.84
            UIView.animate(withDuration: 0.24) {
                self.transform = .identity
            }
            if confirmed {
                confirmHaptic.impactOccurred()
                setPending(true)
                onConfirmed?()
            } else {
                resetAnimated()
            }
        default:
            break
        }
    }

    public override func accessibilityActivate() -> Bool {
        guard !isPendingLock else { return false }
        confirmHaptic.impactOccurred()
        setPending(true)
        onConfirmed?()
        return true
    }

    private func resetAnimated() {
        lastTickBucket = 0
        if UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.16) {
                self.progress = 0
                self.layoutCapsule()
            }
            return
        }
        UIView.animate(withDuration: 0.36, delay: 0, usingSpringWithDamping: 0.72, initialSpringVelocity: 0.45) {
            self.progress = 0
            self.layoutCapsule()
        }
    }
}
#endif
