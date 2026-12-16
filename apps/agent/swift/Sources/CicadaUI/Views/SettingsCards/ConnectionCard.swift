import SwiftUI

/// 连接设置卡：Relay 地址输入 + 保存按钮 + InlineMessage。
struct ConnectionCard: View {
    @ObservedObject var model: ConfigModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presentedSaveState: ConfigModel.SaveState

    init(model: ConfigModel) {
        self.model = model
        _presentedSaveState = State(initialValue: model.connectionSaveState)
    }

    var body: some View {
        Card(title: "远程连接") {
            VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s4) {
                CicadaTextField(
                    title: "服务地址",
                    text: $model.draft.relayURL,
                    hint: "填写远程连接地址，不在同网也能控制"
                )
                HStack {
                    Button("保存") {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            presentedSaveState = .saving
                        }
                        Task { @MainActor in
                            await model.saveConnection()
                            withAnimation(.easeInOut(duration: 0.2)) {
                                presentedSaveState = model.connectionSaveState
                            }
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    if let msg = inlineMessage {
                        InlineMessage(kind: msg.kind, text: msg.text)
                            .transition(inlineMessageTransition)
                    }
                }
            }
        }
        .onChange(of: model.draft.relayURL) { _ in
            guard presentedSaveState != .idle else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                presentedSaveState = .idle
            }
        }
    }

    private var inlineMessage: (kind: InlineMessage.Kind, text: String)? {
        switch presentedSaveState {
        case .ok:     return (.ok, "设置已保存")
        case .saving: return nil
        case .err(let e): return (.err, "保存未成功：" + e)
        case .idle:   return nil
        }
    }

    private var inlineMessageTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top))
    }
}

#Preview {
    ConnectionCard(model: ConfigModel())
        .padding()
        .background(.cicadaBgSurface)
        .frame(width: 500)
}
