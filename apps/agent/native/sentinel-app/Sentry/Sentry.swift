//
//  Sentry.swift
//  Sentry
//
//  Created by 秋星桥 on 5/24/25.
//

import AppKit
import AVFAudio
import AVFoundation
import AVKit
import CicadaUI
import Foundation
import SkyLightWindow
import SwiftUI

enum RecordingOutputURLBuilder {
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss-SSS"
        return formatter
    }()

    static func makeURL(
        in directory: URL,
        now: Date = Date(),
        uuid: UUID = UUID()
    ) -> URL {
        let suffix = uuid.uuidString.replacingOccurrences(of: "-", with: "").prefix(8)
        let fileName = "Sentry_\(formatter.string(from: now))_\(suffix).mov"
        return directory.appendingPathComponent(fileName)
    }
}

@MainActor
final class Sentry: NSObject, ObservableObject {
    typealias WindowControllerFactory = @MainActor (Sentry) -> NSWindowController?
    typealias WindowCloseAnimator = (NSView, @escaping () -> Void) -> Void
    typealias BarkRequestSender = (URLRequest) -> Void
    typealias RuntimeStopper = (SentryMonitorRuntime?, @escaping () -> Void) -> Void
    private typealias WindowCloseContext = (controller: NSWindowController, contentView: NSView?)

    @Published var isAlrming: Bool = false

    let configuration: SentryConfiguration
    let onAlarmingActivaty: (_ reason: String) -> Void

    enum Status {
        case idle
        case running
        case alarming
        case stopping
    }

    private var status: Status = .idle
    private var windowController: NSWindowController?
    private var runtime: SentryMonitorRuntime?
    private var runtimeStartTask: Task<Void, Never>?

    private var initialSpeakerVolume: Float?
    private var initialSpeakerMuted: Bool?
    private var alarmVolumeModified: Bool = false

    private var audioPlayer: AVAudioPlayer?
    private var volumeTimer: Timer?
    private var notificationPosted: Bool = false

    private let recordingController = CameraSessionController()
    private let shouldStartRuntimeLoop: Bool
    private let makeWindowController: WindowControllerFactory
    private let animateWindowClose: WindowCloseAnimator
    private let barkRequestSender: BarkRequestSender
    private let stopMonitorRuntime: RuntimeStopper
    private let readSystemVolume: () -> Float?
    private let setSystemVolume: (Float) -> Void
    private let readSystemMuted: () -> Bool?
    private let setSystemMuted: (Bool) -> Void

    var currentStatus: Status { status }
    var hasPostedNotification: Bool { notificationPosted }

    init(
        configuration: SentryConfiguration,
        onAlarmingActivaty: @escaping (_ reason: String) -> Void,
        shouldStartRuntimeLoop: Bool = true,
        makeWindowController: @escaping WindowControllerFactory = Sentry.makeDefaultWindowController,
        animateWindowClose: @escaping WindowCloseAnimator = Sentry.defaultWindowCloseAnimator,
        barkRequestSender: @escaping BarkRequestSender = Sentry.defaultBarkRequestSender,
        stopMonitorRuntime: @escaping RuntimeStopper = Sentry.defaultStopMonitorRuntime,
        readSystemVolume: @escaping () -> Float? = AlarmEngine.readSystemVolume,
        setSystemVolume: @escaping (Float) -> Void = AlarmEngine.setSystemVolume,
        readSystemMuted: @escaping () -> Bool? = AlarmEngine.readSystemMuted,
        setSystemMuted: @escaping (Bool) -> Void = AlarmEngine.setSystemMuted
    ) {
        self.configuration = configuration
        self.onAlarmingActivaty = onAlarmingActivaty
        self.shouldStartRuntimeLoop = shouldStartRuntimeLoop
        self.makeWindowController = makeWindowController
        self.animateWindowClose = animateWindowClose
        self.barkRequestSender = barkRequestSender
        self.stopMonitorRuntime = stopMonitorRuntime
        self.readSystemVolume = readSystemVolume
        self.setSystemVolume = setSystemVolume
        self.readSystemMuted = readSystemMuted
        self.setSystemMuted = setSystemMuted
        super.init()
    }

    func run() {
        guard status == .idle else { return }
        prepareForRun()
        startMonitorRuntimeIfNeeded()
    }

    func stop() {
        guard status != .idle, status != .stopping else { return }
        status = .stopping

        // 强持有 self 直至 finishStop() 完成，防止无屏/合盖 Mac（windowController == nil）在异步停机前释放 Sentry 导致泄漏防休眠锁与 100% 音量。
        stopMonitorRuntime(detachRuntimeForStop()) {
            self.finishStop()
        }
    }

    func unlockAlarm() {
        guard status == .alarming else { return }
        status = .running
        clearAlarmState()
        stopAlarm()
        stopRecording()
        restoreInitialSpeakerVolume()

        let runtime = runtime
        Task {
            await runtime?.unlockAlarm()
        }
    }

    private func triggerAlarm(reason: String) {
        guard status == .running else { return }
        status = .alarming
        isAlrming = true
        showOverlayIfNeeded()
        notificationPosted = false
        onAlarmingActivaty(reason)
        executeAlarmActions(reason: reason)
    }

    private func executeAlarmActions(reason: String) {
        playAlarmSoundIfNeeded()
        sendAlarmNotificationIfNeeded(message: reason)
        if configuration.sentryRecordingEnabled {
            startRecording()
        }
    }

    private func playAlarmSound() {
        guard let soundURL = Bundle.main.url(forResource: "alarm", withExtension: "mp3") else {
            assertionFailure()
            return
        }

        do {
            let audioPlayer = try AVAudioPlayer(contentsOf: soundURL)
            self.audioPlayer = audioPlayer
            audioPlayer.numberOfLoops = -1 // 无限循环
            audioPlayer.volume = 0.1 // 开始时 10% 音量
            if AlarmEngine.hasBuiltInSpeaker(), let speakerUID = AlarmEngine.builtInSpeakerUID() {
                audioPlayer.currentDevice = speakerUID
            }
            audioPlayer.play()

            startVolumeTimer()
        } catch {
            print("[-] failed to play alarm sound: \(error)")
        }
    }

    private func startVolumeTimer() {
        volumeTimer?.invalidate()
        var currentStep = 0
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.status == .alarming else {
                    timer.invalidate()
                    return
                }
                self.alarmVolumeModified = true
                self.setSystemVolume(1)

                currentStep += 1
                if currentStep <= 3 { return }

                let newVolume = min(1.0, 0.1 + Float(currentStep - 3) * 0.2)
                self.audioPlayer?.volume = newVolume

                print("[*] alarm sound volume: \(newVolume)")

                if newVolume >= 1.0 {
                    timer.invalidate()
                }
            }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        volumeTimer = timer
    }

    private func stopAlarm() {
        volumeTimer?.invalidate()
        volumeTimer = nil
        audioPlayer?.stop()
        audioPlayer = nil
    }

    private func playAlarmSoundIfNeeded() {
        guard configuration.sentryAlarmsSoundsEnabled else { return }
        playAlarmSound()
    }

    func sendBarkNotification(message: String) {
        guard !notificationPosted else { return }
        guard configuration.sentryAlarmsNotificationType == .bark else { return }
        guard let request = makeBarkRequest(message: message) else { return }
        notificationPosted = true
        barkRequestSender(request)
    }

    private func sendAlarmNotificationIfNeeded(message: String) {
        guard configuration.sentryAlarmsNotificationType == .bark else { return }
        sendBarkNotification(message: message)
    }

    private func makeBarkRequest(message: String) -> URLRequest? {
        let trimmedEndpoint = configuration.sentryNotificationConfigBark.endpoint
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEndpoint.isEmpty,
              var comps = URLComponents(string: trimmedEndpoint),
              let host = comps.host, !host.isEmpty
        else {
            return nil
        }
        // 路径段需 percent-encoding；从允许集去掉 `/`，避免 message 里的斜杠变成额外路径段。
        var pathSegmentAllowed = CharacterSet.urlPathAllowed
        pathSegmentAllowed.remove(charactersIn: "/")
        let brand = String(localized: "Cicada - Mac")
        let brandSegment = brand.addingPercentEncoding(withAllowedCharacters: pathSegmentAllowed) ?? brand
        let messageSegment = message.addingPercentEncoding(withAllowedCharacters: pathSegmentAllowed) ?? message
        // 已编码的段必须写入 percentEncodedPath；赋给 path 会把 % 二次转义（%20 → %2520）。
        comps.percentEncodedPath = comps.percentEncodedPath
            + (comps.percentEncodedPath.hasSuffix("/") ? "" : "/")
            + brandSegment + "/" + messageSegment
        let alarmItems: [URLQueryItem] = [
            .init(name: "level", value: "critical"),
            .init(name: "volume", value: "5"),
            .init(name: "group", value: String(localized: "Cicada - Mac")),
            .init(name: "isArchive", value: "1"),
            .init(name: "call", value: "1"),
        ]
        let alarmKeys = Set(alarmItems.map(\.name))
        let preserved = (comps.queryItems ?? []).filter { !alarmKeys.contains($0.name) }
        comps.queryItems = preserved + alarmItems
        guard let url = comps.url else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        return request
    }

    private func startRecording() {
        print("[*] start recording camera...")

        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            print("[*] camera permission not granted")
            return
        }
        let outputURL = makeRecordingOutputURL()

        recordingController.startRecording(
            deviceID: configuration.sentryRecordingDevice,
            outputURL: outputURL
        ) { outputURL, error in
            self.logRecordingCompletion(outputURL: outputURL, error: error)
        }

        print("[*] recording started to: \(outputURL.path)")
    }

    private func stopRecording() {
        print("[*] stop recording camera...")
        recordingController.stop()
    }

    private func finishStop() {
        let windowContext = detachWindowForClosing()
        restoreIdleState()
        closeWindowIfNeeded(windowContext)
    }

    private func prepareForRun() {
        status = .running
        clearAlarmState()
        // 熄屏后可能短暂进入锁屏会话。已有幕帘时继续监测，只在真正告警或明确锁屏时显示浮层。
        if !AppModel.shared.privacyShield.isEngaged { showOverlayIfNeeded() }
        initialSpeakerVolume = readSystemVolume()
        initialSpeakerMuted = readSystemMuted()
        alarmVolumeModified = false
    }

    func showOverlayIfNeeded() {
        guard windowController == nil, status == .running || status == .alarming else { return }
        windowController = makeWindowController(self)
    }

    private func startMonitorRuntimeIfNeeded() {
        guard shouldStartRuntimeLoop else { return }
        let runtime = makeMonitorRuntime()
        self.runtime = runtime
        runtimeStartTask = Task {
            guard !Task.isCancelled else { return }
            await runtime.start()
        }
    }

    private func makeMonitorRuntime() -> SentryMonitorRuntime {
        SentryMonitorRuntime(
            configuration: configuration,
            onHeartbeatWithNextDelay: {
                await MainActor.run {
                    SentryConfigurationManager.shared.communicateWithSleepHoldServiceAndReturnNextDelay()
                }
            },
            onAlarm: { [weak self] reason in
                await MainActor.run {
                    self?.triggerAlarm(reason: reason)
                }
            }
        )
    }

    private static func defaultStopMonitorRuntime(_ runtime: SentryMonitorRuntime?, completion: @escaping () -> Void) {
        guard let runtime else {
            completion()
            return
        }

        Task {
            await runtime.stop()
            await MainActor.run {
                completion()
            }
        }
    }

    private func detachRuntimeForStop() -> SentryMonitorRuntime? {
        runtimeStartTask?.cancel()
        runtimeStartTask = nil
        let currentRuntime = runtime
        runtime = nil
        return currentRuntime
    }

    private func restoreIdleState() {
        stopActiveOutputs()
        disconnectFromSleepHold()
        restoreInitialSpeakerVolume()
        clearAlarmState()
        status = .idle
    }

    private func stopActiveOutputs() {
        stopAlarm()
        stopRecording()
    }

    private func disconnectFromSleepHold() {
        SentryConfigurationManager.shared.disconnectFromSleepHold()
    }

    private func restoreInitialSpeakerVolume() {
        // 仅当告警确实调高过系统音量时才恢复；未响警报的正常锁屏/解锁绝不触碰用户静音或音量设置。
        guard alarmVolumeModified else { return }
        alarmVolumeModified = false
        if let volume = initialSpeakerVolume {
            setSystemVolume(volume)
        }
        if initialSpeakerMuted == true {
            setSystemMuted(true)
        }
    }

    private func detachWindowForClosing() -> WindowCloseContext? {
        guard let currentWindowController = windowController else { return nil }
        let contentView = currentWindowController.window?.contentView
        windowController = nil
        return (currentWindowController, contentView)
    }

    private func closeWindowIfNeeded(_ context: WindowCloseContext?) {
        guard let context else { return }
        guard let contentView = context.contentView else {
            context.controller.close()
            return
        }

        animateWindowClose(contentView) {
            context.controller.close()
        }
    }

    private func clearAlarmState() {
        notificationPosted = false
        isAlrming = false
    }

    private func makeRecordingOutputURL() -> URL {
        try? FileManager.default.createDirectory(
            at: videoClipDir,
            withIntermediateDirectories: true,
            attributes: nil
        )
        return RecordingOutputURLBuilder.makeURL(in: videoClipDir)
    }

    private func logRecordingCompletion(outputURL: URL, error: Error?) {
        if let error {
            print("[*] recording finished with error: \(error)")
        } else {
            print("[*] recording finished successfully: \(outputURL.path)")
        }
    }

    private static func makeDefaultWindowController(for sentry: Sentry) -> NSWindowController? {
        guard let screen = NSScreen.main else { return nil }
        let window = SentryOverlayWindow(frame: screen.frame, sentry: sentry)
        let controller = NSWindowController(window: window)
        SkyLightOperator.shared.delegateWindow(window)
        window.makeKeyAndOrderFront(nil)
        return controller
    }

    nonisolated private static func defaultWindowCloseAnimator(_ contentView: NSView, _ completion: @escaping () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            contentView.animator().alphaValue = 0
        } completionHandler: {
            completion()
        }
    }

    nonisolated private static func defaultBarkRequestSender(_ request: URLRequest) {
        URLSession.shared.dataTask(with: request) { _, _, error in
            if let error {
                print("[*] bark push error: \(error)")
            }
        }.resume()
    }
}

final class SentryOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    init(frame: NSRect, sentry: Sentry) {
        super.init(contentRect: frame, styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        isMovable = false
        hasShadow = false
        collectionBehavior = [.fullScreenAuxiliary, .stationary, .canJoinAllSpaces, .ignoresCycle]
        canBecomeVisibleWithoutLogin = true
        // 保持 SkyLightWindow 原有的锁屏窗口层级。
        level = .init(rawValue: Int(Int32.max - 2))

        // 警戒卡片在全屏窗口内动画。首次显示前就关闭内容测量，避免动画反复改变窗口的最小尺寸。
        let host = NSHostingView(rootView: SentryView(sentry: sentry, appModel: AppModel.shared))
        host.sizingOptions = []
        contentView = host
    }
}
