//
//  SentryView.swift
//  Sentry
//
//  Created by 秋星桥 on 5/24/25.
//  升级为 660×316 切面光学玻璃板（Armed 熔岩琥珀威慑眼 ↔ Alarming 热力绯红告警态）。
//

import CicadaUI
import ColorfulX
import SwiftUI

struct SentryView: View {
    @StateObject var sentry: Sentry
    @ObservedObject var appModel: AppModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    @State private var isRenderingPaused = false

    var body: some View {
        ZStack {
            if sentry.isAlrming {
                ColorfulView(
                    color: .sunset,
                    speed: .constant((reduceMotion || isRenderingPaused) ? 0 : 1),
                    noise: .constant(64)
                )
                .transition(.opacity)
                .ignoresSafeArea()
                Rectangle().fill(.ultraThinMaterial).opacity(0.42)
                AlarmOverlayContent(reason: appModel.alarm.reason) {
                    Task { await appModel.alarm.stop() }
                }
            } else {
                // Armed 非告警态：深黑切面玻璃 + 微弱熔岩琥珀辉光，不暴露停止按钮
                ZStack {
                    LinearGradient(
                        colors: [
                            Color(red: 0.07, green: 0.07, blue: 0.09).opacity(0.92),
                            Color(red: 0.11, green: 0.08, blue: 0.07).opacity(0.94),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    RadialGradient(
                        colors: [
                            Color(red: 0.94, green: 0.48, blue: 0.12).opacity(0.18),
                            .clear,
                        ],
                        center: UnitPoint(x: 0.80, y: 0.50),
                        startRadius: 12,
                        endRadius: 220
                    )
                }
                MonitoringOverlayContent(triggersSummary: sentry.configuration.activeTriggersSummary)
            }
        }
        .frame(width: 660, height: 316, alignment: .center)
        .foregroundStyle(.white)
        .animation(.interactiveSpring(), value: sentry.isAlrming)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 34, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 34, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            .white.opacity(sentry.isAlrming ? 0.34 : 0.22),
                            .white.opacity(0.05),
                            (sentry.isAlrming ? Color.red : Color.orange).opacity(0.28),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.2
                )
        )
        .shadow(color: .black.opacity(0.55), radius: 42, y: 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .opacity(appeared ? 1 : 0)
        .scaleEffect(reduceMotion ? 1 : (appeared ? 1 : 0.96))
        .onDisplayOrWindowPauseChanged { paused in
            isRenderingPaused = paused
        }
        .onAppear {
            DispatchQueue.main.async {
                withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.4)) {
                    appeared = true
                }
            }
        }
    }
}

#Preview {
    let s = Sentry(configuration: .init(), onAlarmingActivaty: { _ in })
    SentryView(sentry: s, appModel: AppModel())
        .onAppear { s.isAlrming = false }
        .frame(width: 720, height: 380)
}
