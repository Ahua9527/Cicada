import SwiftUI

/// 集中定义 Cicada 全端共享的间距、圆角、阴影、排版与质感常量，作为单一事实源消除散落魔数。
public enum DesignMetrics {
    /// 4pt / 8pt 网格间距体系。
    public enum Spacing {
        public static let s1: CGFloat = 4
        public static let s2: CGFloat = 8
        public static let s3: CGFloat = 12
        public static let s4: CGFloat = 16
        public static let s5: CGFloat = 20
        public static let s6: CGFloat = 24
        public static let s7: CGFloat = 28
        public static let s8: CGFloat = 32
        public static let s10: CGFloat = 40
        public static let s12: CGFloat = 48
    }

    /// 连续曲率（`.continuous` squircle）圆角层级，遵循嵌套同心圆角原则 `R_inner = R_outer - padding`。
    public enum Radius {
        public static let xs: CGFloat = 8
        public static let sm: CGFloat = 10
        public static let md: CGFloat = 14
        public static let lg: CGFloat = 18
        public static let xl: CGFloat = 22
        public static let x2l: CGFloat = 26
    }

    /// 双层物理阴影参数（接触影 + 环境漫散射影）。
    public enum Shadow {
        public static let sm = (radius: CGFloat(2), x: CGFloat(0), y: CGFloat(1), opacity: Double(0.05))
        public static let md = (radius: CGFloat(14), x: CGFloat(0), y: CGFloat(5), opacity: Double(0.06))
        public static let lg = (radius: CGFloat(28), x: CGFloat(0), y: CGFloat(12), opacity: Double(0.14))
        /// 弥散阴影，卡片浮起。
        public static let diff = (radius: CGFloat(18), x: CGFloat(0), y: CGFloat(6), opacity: Double(0.07))
        /// 彩色 accent 阴影。
        public static let accent = (radius: CGFloat(16), x: CGFloat(0), y: CGFloat(6), opacity: Double(0.18), color: Color.cicadaAccent)
    }

    /// 侧栏宽度。
    public static let sidebarWidth: CGFloat = 240
    /// 进度环尺寸。
    public static let progressRingSize: CGFloat = 56
}

/// 精炼字阶体系（克制 7 档语义字体，杜绝任意散落字号与中文等宽混排）。
public enum CicadaTypography {
    /// 左上角品牌字标（`cicada.`）。
    public static let brand = Font.system(size: 17, weight: .bold)
    /// 租约倒计时等主指标数字（配合 `.monospacedDigit()` 使用）。
    public static let displayMetric = Font.system(size: 34, weight: .semibold)
    /// 舞台主标题 / 引导大标题。
    public static let heroTitle = Font.system(size: 24, weight: .bold)
    /// 区块/卡片/弹窗标题。
    public static let sectionTitle = Font.system(size: 18, weight: .bold)
    /// 瓷质磁贴、表单项、列表行主标题。
    public static let cardTitle = Font.system(size: 14.5, weight: .semibold)
    /// 标准正文、副标题、控件主标签。
    public static let body = Font.system(size: 13, weight: .regular)
    /// 强调型正文（按钮文字、分段标签）。
    public static let bodyStrong = Font.system(size: 13, weight: .semibold)
    /// 次级说明、状态元数据（数字场景叠加 `.monospacedDigit()`，避免中文回退等宽）。
    public static let caption = Font.system(size: 12, weight: .medium)
    /// 纯 URL / ID / 命令等代码级等宽字样。
    public static let code = Font.system(size: 12.5, weight: .regular, design: .monospaced)
}
