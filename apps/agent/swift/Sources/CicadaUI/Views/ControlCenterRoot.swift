import SwiftUI

/// 主窗口入口：承载定稿画廊极简版 macOS 本机控制仪（920×600，无侧栏，三分区顶栏胶囊）。
///
/// `public` 暴露：宿主 `App.swift` 的 `WindowGroup(id:"main")` 直接引用，
/// 保持 `ControlCenterRouter` 与 `AppModel` 既有注入契约完全不变。
public struct ControlCenterRoot: View {
    @EnvironmentObject var appModel: AppModel
    @EnvironmentObject var router: ControlCenterRouter

    public init() {}

    public var body: some View {
        GalleryControlCenterView(
            localInstrument: appModel.localInstrument,
            privacyShield: appModel.privacyShield,
            config: appModel.config,
            sentinels: appModel.sentinels,
            sleepHold: appModel.sleepHold
        )
        .onAppear {
            appModel.registerVisibleSurface()
        }
        .onDisappear {
            appModel.unregisterVisibleSurface()
        }
    }
}

#Preview {
    ControlCenterRoot()
        .environmentObject(AppModel())
        .environmentObject(ControlCenterRouter())
        .frame(width: 920, height: 600)
}
