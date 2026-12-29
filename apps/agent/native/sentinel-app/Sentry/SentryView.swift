//
//  SentryView.swift
//  Sentry
//
//  Created by 秋星桥 on 5/24/25.
//  升级为 660×316 切面光学玻璃板（Armed 熔岩琥珀威慑眼 ↔ Alarming 热力绯红告警态）。
//

import AppKit
import CicadaUI
import SwiftUI

enum AlarmBackdropMotionPolicy {
    static func shouldAnimate(isVisible: Bool, isScreenAsleep: Bool, reduceMotion: Bool) -> Bool {
        isVisible && !isScreenAsleep && !reduceMotion
    }
}

@MainActor
final class AlarmBackdropSleepObserver: ObservableObject {
    @Published private(set) var isScreenAsleep = false

    private let notificationCenter: NotificationCenter
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?

    init(notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.notificationCenter = notificationCenter
        sleepObserver = notificationCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isScreenAsleep = true
            }
        }
        wakeObserver = notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isScreenAsleep = false
            }
        }
    }

    deinit {
        if let sleepObserver {
            notificationCenter.removeObserver(sleepObserver)
        }
        if let wakeObserver {
            notificationCenter.removeObserver(wakeObserver)
        }
    }
}

/// 零 Metal 运行时编译、零 1×1 Threadgroup 调度、零空转 CVDisplayLink 的原生 SwiftUI 日落告警背景层。
/// 保留原 `.sunset` 四色色盘（琥珀橙、暖金、深绯红、朱红），仅在可见、未息屏且未开启“减弱动态效果”时由 CoreAnimation 缓动漂移。
struct AlarmSunsetBackdrop: View {
    let reduceMotion: Bool

    @StateObject private var sleepObserver: AlarmBackdropSleepObserver
    @State private var isVisible = false
    @State private var drift = false

    init(
        reduceMotion: Bool,
        notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.reduceMotion = reduceMotion
        _sleepObserver = StateObject(
            wrappedValue: AlarmBackdropSleepObserver(notificationCenter: notificationCenter)
        )
    }

    private var shouldAnimate: Bool {
        AlarmBackdropMotionPolicy.shouldAnimate(
            isVisible: isVisible,
            isScreenAsleep: sleepObserver.isScreenAsleep,
            reduceMotion: reduceMotion
        )
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 233.0 / 255.0, green: 129.0 / 255.0, blue: 28.0 / 255.0),
                    Color(red: 208.0 / 255.0, green: 63.0 / 255.0, blue: 29.0 / 255.0),
                    Color(red: 169.0 / 255.0, green: 31.0 / 255.0, blue: 43.0 / 255.0),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            ZStack {
                RadialGradient(
                    colors: [
                        Color(red: 244.0 / 255.0, green: 172.0 / 255.0, blue: 86.0 / 255.0).opacity(0.74),
                        .clear,
                    ],
                    center: .center,
                    startRadius: 18,
                    endRadius: 280
                )
                .scaleEffect(drift ? 1.12 : 0.96)
                .offset(x: drift ? 130 : -130, y: drift ? -42 : 42)

                RadialGradient(
                    colors: [
                        Color(red: 169.0 / 255.0, green: 31.0 / 255.0, blue: 43.0 / 255.0).opacity(0.80),
                        .clear,
                    ],
                    center: .center,
                    startRadius: 12,
                    endRadius: 260
                )
                .scaleEffect(drift ? 0.95 : 1.10)
                .offset(x: drift ? -120 : 120, y: drift ? 46 : -46)

                RadialGradient(
                    colors: [
                        Color(red: 233.0 / 255.0, green: 129.0 / 255.0, blue: 28.0 / 255.0).opacity(0.45),
                        .clear,
                    ],
                    center: .center,
                    startRadius: 10,
                    endRadius: 220
                )
                .opacity(drift ? 0.85 : 0.45)
                .offset(x: drift ? -40 : 60, y: drift ? -55 : 35)
            }
            // shouldAnimate 变为 false 时重建静态层，立刻拆除 CoreAnimation repeatForever 动画，确保息屏/减弱动效期间 0Hz 唤醒。
            .id(shouldAnimate)
        }
        .clipped()
        .onAppear {
            isVisible = true
            syncAnimation()
        }
        .onDisappear {
            isVisible = false
            syncAnimation()
        }
        .onChange(of: shouldAnimate) { _ in
            syncAnimation()
        }
    }

    private func syncAnimation() {
        if shouldAnimate {
            var reset = Transaction()
            reset.disablesAnimations = true
            withTransaction(reset) {
                drift = false
            }
            withAnimation(.easeInOut(duration: 4.5).repeatForever(autoreverses: true)) {
                drift = true
            }
        } else {
            var reset = Transaction()
            reset.disablesAnimations = true
            withTransaction(reset) {
                drift = false
            }
        }
    }
}

struct SentryView: View {
    @StateObject var sentry: Sentry
    @ObservedObject var appModel: AppModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    @State private var isRenderingPaused = false

    var body: some View {
        ZStack {
            if sentry.isAlrming {
                AlarmSunsetBackdrop(reduceMotion: reduceMotion || isRenderingPaused)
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
