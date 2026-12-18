import SwiftUI

/// 概览页：PaneHeader + StatusHeroCard + ReadinessCard + DiagnosticStrip + VersionTag。
struct OverviewPane: View {
    @EnvironmentObject var appModel: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showHelp = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s5) {
                PaneHeader(
                    title: "控制中心",
                    subtitle: "查看守护状态与常用保护项",
                    trailing: {
                        HelpButton { showHelp = true }
                            .popover(isPresented: $showHelp, arrowEdge: .top) { HelpSheet() }
                    }
                )
                StatusHeroCard(state: appModel.sentinels.state)
                ReadinessCard(items: appModel.sentinels.readiness)
                if let diag = appModel.sentinels.diagnostic {
                    DiagnosticStrip(diag: diag)
                        .id(diag.motionKey)
                        .transition(diagnosticTransition)
                }
                VersionTag()
            }
            .animation(.easeOut(duration: 0.2), value: appModel.sentinels.diagnostic?.motionKey)
            .padding(DesignMetrics.Spacing.s6)
        }
    }

    private var diagnosticTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top))
    }
}

#Preview {
    OverviewPane()
        .environmentObject(AppModel())
        .frame(width: 640, height: 600)
}
