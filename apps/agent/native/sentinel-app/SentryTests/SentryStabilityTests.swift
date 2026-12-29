import AppKit
import CicadaCore
import CicadaRelayClient
import CicadaUI
import Combine
import CoreLocation
import Darwin
import SwiftUI
import WeatherKit
import XCTest
@testable import Sentry

final class SentryStabilityTests: XCTestCase {
    override func tearDown() {
        _ = PendingStartupDiagnostics.consume()
        super.tearDown()
    }

    func testProcessLockAllowsOnlyOneCicadaInstance() throws {
        let directory = try temporaryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("sentinel-instance.lock").path
        var firstLock: SingleInstanceProcessLock? = SingleInstanceProcessLock()
        let secondLock = SingleInstanceProcessLock()

        XCTAssertEqual(firstLock?.acquire(at: path), .acquired)
        XCTAssertEqual(secondLock.acquire(at: path), .contended)

        firstLock = nil
        XCTAssertEqual(secondLock.acquire(at: path), .acquired)
    }

    func testManagedLaunchReplacesExistingInstance() {
        let decision = SingleInstanceLaunchPolicy.evaluate(
            currentProcessIdentifier: 200,
            isManagedLaunch: true,
            runningProcessIdentifiers: [100, 200]
        )

        XCTAssertEqual(decision, .replaceExisting([100]))
    }

    func testLoginItemDuplicateActivatesExistingInstance() {
        let decision = SingleInstanceLaunchPolicy.evaluate(
            currentProcessIdentifier: 200,
            isManagedLaunch: false,
            runningProcessIdentifiers: [100, 200]
        )

        XCTAssertEqual(decision, .activateExisting(100))
    }

    func testOnlyRunningInstanceLaunchesNormally() {
        let decision = SingleInstanceLaunchPolicy.evaluate(
            currentProcessIdentifier: 200,
            isManagedLaunch: true,
            runningProcessIdentifiers: [200]
        )

        XCTAssertEqual(decision, .launch)
    }

    func testLaunchAgentEnvironmentDisablesConflictingLoginItem() {
        let environment = ["CICADA_SENTINEL_SOCKET": "/tmp/cicada-sentinel.sock"]
        var loginItemQueryCount = 0
        let isLoginItemEnabled = {
            loginItemQueryCount += 1
            return true
        }

        XCTAssertEqual(
            StartupRegistrationPolicy.action(
                isRunningTests: false,
                environment: environment,
                isLoginItemEnabled: isLoginItemEnabled
            ),
            .disableLoginItem
        )
        XCTAssertEqual(
            StartupRegistrationPolicy.action(
                isRunningTests: false,
                environment: [:],
                isLoginItemEnabled: isLoginItemEnabled
            ),
            .none
        )
        XCTAssertEqual(
            StartupRegistrationPolicy.action(
                isRunningTests: true,
                environment: environment,
                isLoginItemEnabled: isLoginItemEnabled
            ),
            .none
        )
        XCTAssertEqual(loginItemQueryCount, 1)
    }

    func testDebugLaunchWithoutSandboxAllowsAppAndProducesDiagnostic() {
        let decision = StartupLaunchPolicy.evaluate(
            isRunningTests: false,
            isDebugBuild: true,
            isSandboxEnabled: false,
            allowsLocalUnsignedLaunch: false
        )

        XCTAssertEqual(decision, .allowWithDiagnostics([.sandboxDisabledLocalBuild]))
    }

    func testReleaseLaunchWithoutSandboxBlocksStartup() {
        let decision = StartupLaunchPolicy.evaluate(
            isRunningTests: false,
            isDebugBuild: false,
            isSandboxEnabled: false,
            allowsLocalUnsignedLaunch: false
        )

        XCTAssertEqual(
            decision,
            .block(String(
                localized: "This app should not run outside of sandbox which may cause trouble.",
                bundle: Bundle(for: AppDelegate.self)
            ))
        )
    }

    func testLocalUnsignedReleaseLaunchWithoutSandboxAllowsWithDiagnostic() {
        let decision = StartupLaunchPolicy.evaluate(
            isRunningTests: false,
            isDebugBuild: false,
            isSandboxEnabled: false,
            allowsLocalUnsignedLaunch: true
        )

        XCTAssertEqual(decision, .allowWithDiagnostics([.sandboxDisabledLocalBuild]))
    }

    func testTestsBypassSandboxPolicy() {
        let decision = StartupLaunchPolicy.evaluate(
            isRunningTests: true,
            isDebugBuild: false,
            isSandboxEnabled: false,
            allowsLocalUnsignedLaunch: false
        )

        XCTAssertEqual(decision, .allow)
    }

    func testNonSandboxedDistributionAllowsUnsandboxedReleaseLaunch() {
        let decision = StartupLaunchPolicy.evaluate(
            isRunningTests: false,
            isDebugBuild: false,
            isSandboxEnabled: false,
            allowsLocalUnsignedLaunch: false,
            requiresSandbox: false
        )

        XCTAssertEqual(decision, .allow)
    }

    func testSimplifiedChineseLocalizationCatalogsAreComplete() throws {
        let localizable = try loadStringCatalog(named: "Localizable")
        let infoPlist = try loadStringCatalog(named: "InfoPlist")

        assertSimplifiedChineseCatalogIsComplete(localizable, catalogName: "Localizable")
        assertSimplifiedChineseCatalogIsComplete(infoPlist, catalogName: "InfoPlist")

        XCTAssertEqual(
            localizable.zhHansValue(for: "Cicada Control Center"),
            "Cicada 控制中心"
        )
        XCTAssertEqual(localizable.zhHansValue(for: "Relay"), "Relay")
        XCTAssertEqual(localizable.zhHansValue(for: "Relay address configuration"), "Relay 地址配置")
        XCTAssertEqual(localizable.zhHansValue(for: "Save"), "保存")
        XCTAssertEqual(localizable.zhHansValue(for: "Reload"), "重新载入")
        XCTAssertEqual(
            localizable.zhHansValue(for: "Relay URL must be an http or https URL."),
            "Relay URL 必须是 http 或 https URL。"
        )
        XCTAssertEqual(localizable.enValue(for: "Start Cicada at Login"), "Start Cicada at Login")
        XCTAssertEqual(localizable.zhHansValue(for: "Start Cicada at Login"), "登录时启动 Cicada")
        XCTAssertEqual(
            localizable.enValue(for: "Launch the Cicada app and services when you sign in."),
            "Launch the Cicada app and services when you sign in."
        )
        XCTAssertEqual(
            localizable.zhHansValue(for: "Launch the Cicada app and services when you sign in."),
            "登录时启动 Cicada app 和服务。"
        )
        XCTAssertEqual(localizable.zhHansValue(for: "Runtime"), "运行时")
        XCTAssertEqual(localizable.zhHansValue(for: "Dismiss notification"), "关闭通知")
        XCTAssertEqual(localizable.zhHansValue(for: "Startup Diagnostics"), "启动诊断")
        XCTAssertEqual(localizable.zhHansValue(for: "Open Control Center"), "打开控制中心")
        XCTAssertEqual(infoPlist.zhHansValue(for: "CFBundleDisplayName"), "Cicada")
        XCTAssertEqual(
            infoPlist.zhHansValue(for: "NSCameraUsageDescription"),
            "Cicada 需要这个权限才能录制电脑前的内容。录制内容将被保存到本地。"
        )
    }

    func testSimplifiedChineseLocalizationIsPackagedInAppBundle() throws {
        let appBundle = Bundle(for: AppDelegate.self)
        let zhHansURL = try XCTUnwrap(appBundle.url(forResource: "zh-Hans", withExtension: "lproj"))
        var isDirectory: ObjCBool = false

        XCTAssertTrue(FileManager.default.fileExists(atPath: zhHansURL.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)

        let zhHansBundle = try XCTUnwrap(Bundle(path: zhHansURL.path))
        XCTAssertEqual(
            zhHansBundle.localizedString(forKey: "Cicada Control Center", value: nil, table: nil),
            "Cicada 控制中心"
        )
        XCTAssertEqual(
            zhHansBundle.localizedString(forKey: "Start Cicada at Login", value: nil, table: nil),
            "登录时启动 Cicada"
        )
        XCTAssertEqual(
            zhHansBundle.localizedString(forKey: "Relay settings saved.", value: nil, table: nil),
            "Relay 设置已保存。"
        )
        XCTAssertEqual(
            zhHansBundle.localizedString(forKey: "NSCameraUsageDescription", value: nil, table: "InfoPlist"),
            "Cicada 需要这个权限才能录制电脑前的内容。录制内容将被保存到本地。"
        )
    }

    func testLanguagePickerOptionsAreLimitedToSupportedLanguages() {
        XCTAssertEqual(Language.allCases, [.system, .simplifiedChinese, .english])
    }

    func testLanguageDisplayNamesMatchInterfaceLanguageRules() throws {
        let localizable = try loadStringCatalog(named: "Localizable")

        XCTAssertEqual(localizable.zhHansValue(for: "Follow System"), "跟随系统")
        XCTAssertEqual(localizable.zhHansValue(for: "Simplified Chinese"), "简体中文")
        XCTAssertEqual(localizable.zhHansValue(for: "English"), "English")
        XCTAssertEqual(localizable.enValue(for: "Simplified Chinese"), "Simplified Chinese")
        XCTAssertEqual(localizable.enValue(for: "English"), "English")
    }

    func testUnsupportedStoredLanguageFallsBackToSystem() {
        for rawValue in ["German", "Traditional Chinese"] {
            let storage = MemoryKeyValueDataStore()
            storage.set(Data("\"\(rawValue)\"".utf8), forKey: AppLanguageStore.storageKey)

            let store = AppLanguageStore(storage: storage)

            XCTAssertEqual(store.currentLanguage, .system, rawValue)
        }
    }

    func testAppLanguageStoreRoundTripsSupportedLanguages() {
        let storage = MemoryKeyValueDataStore()
        let store = AppLanguageStore(storage: storage)

        XCTAssertEqual(store.currentLanguage, .system)

        store.save(.simplifiedChinese)
        XCTAssertEqual(store.currentLanguage, .simplifiedChinese)

        store.save(.english)
        XCTAssertEqual(store.currentLanguage, .english)
    }

    @MainActor
    func testStartupDiagnosticsArePublished() {
        let snapshot = StartupCheckSnapshot(
            clamshellClosed: nil,
            screenLocked: nil,
            wifiConnected: true,
            powerConnected: true,
            batteryLevel: nil,
            hasDefaultSpeaker: false,
            systemVolume: 0.5
        )
        let appDelegate = AppDelegate(startupCheckProvider: MockStartupCheckProvider(storedSnapshot: snapshot))

        appDelegate.runStartupChecks()

        XCTAssertEqual(
            appDelegate.startupDiagnostics.map(\.id),
            ["clamshell-state", "screen-lock-state", "battery-level", "default-speaker"]
        )
    }

    @MainActor
    func testDesktopMacSkipsClamshellAndBatteryStartupDiagnostics() {
        let snapshot = StartupCheckSnapshot(
            clamshellClosed: nil,
            screenLocked: false,
            wifiConnected: true,
            powerConnected: true,
            batteryLevel: nil,
            hasDefaultSpeaker: true,
            systemVolume: 0.5,
            hasClamshellAndBattery: false
        )
        let appDelegate = AppDelegate(startupCheckProvider: MockStartupCheckProvider(storedSnapshot: snapshot))

        appDelegate.runStartupChecks()

        XCTAssertTrue(appDelegate.startupDiagnostics.isEmpty)
    }

    @MainActor
    func testPendingStartupDiagnosticsArePublishedOnLaunch() {
        let snapshot = StartupCheckSnapshot(
            clamshellClosed: false,
            screenLocked: false,
            wifiConnected: true,
            powerConnected: true,
            batteryLevel: 100,
            hasDefaultSpeaker: true,
            systemVolume: 0.5
        )
        let appDelegate = AppDelegate(startupCheckProvider: MockStartupCheckProvider(storedSnapshot: snapshot))

        PendingStartupDiagnostics.publish([.sandboxDisabledLocalBuild])
        appDelegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))

        XCTAssertEqual(appDelegate.startupDiagnostics.map(\.id), ["sandbox-disabled-local-build"])
    }

    @MainActor
    func testSleepHoldThrottlesRequestsAndIgnoresLateConnect() async throws {
        let client = MockSleepHoldServiceClient()
        var now = Date()
        let (configModel, cleanup) = try makeIsolatedConfigModel()
        defer { cleanup() }
        let manager = SentryConfigurationManager(
            sleepHoldClient: client,
            now: { now },
            configModel: configModel
        )

        manager.communicateWithSleepHoldServiceIfNeeded()
        manager.communicateWithSleepHoldServiceIfNeeded()
        XCTAssertEqual(client.createCallCount, 1)

        manager.disconnectFromSleepHold()
        client.completeCreate(.success("session-1"))
        await Task.yield()

        XCTAssertEqual(manager.sleepHoldServiceIdentifier, "")
        XCTAssertEqual(client.terminatedSessionIDs, ["session-1"])

        manager.communicateWithSleepHoldServiceIfNeeded()
        XCTAssertEqual(client.createCallCount, 2)

        client.completeCreate(.success("session-2"))
        await Task.yield()
        XCTAssertEqual(manager.sleepHoldServiceIdentifier, "session-2")

        manager.communicateWithSleepHoldServiceIfNeeded()
        manager.communicateWithSleepHoldServiceIfNeeded()
        XCTAssertEqual(client.extendCallCount, 0)

        now = now.addingTimeInterval(10)
        manager.communicateWithSleepHoldServiceIfNeeded()
        manager.communicateWithSleepHoldServiceIfNeeded()
        XCTAssertEqual(client.extendCallCount, 1)
    }

    @MainActor
    func testConfigurationManagerForwardsAppConfigAndChanges() throws {
        let (configModel, cleanup) = try makeIsolatedConfigModel()
        defer { cleanup() }
        let manager = SentryConfigurationManager(configModel: configModel)

        manager.cfg.sentryTriggersLidEnabled = true
        XCTAssertTrue(configModel.sentry.sentryTriggersLidEnabled)

        var changeCount = 0
        let cancellable = manager.objectWillChange.sink { changeCount += 1 }
        configModel.sentry.sentryAlarmsSoundsEnabled = true
        XCTAssertTrue(manager.cfg.sentryAlarmsSoundsEnabled)
        XCTAssertGreaterThan(changeCount, 0)
        withExtendedLifetime(cancellable) {}
    }

    @MainActor
    func testInvalidBarkEndpointDoesNotConsumeNotification() {
        var requestCount = 0
        let sentry = Sentry(
            configuration: .init(
                sentryTriggersLidEnabled: false,
                sentryTriggersInternetEnabled: false,
                sentryTriggersPowerEnabled: false,
                sentryAlarmsSoundsEnabled: false,
                sentryAlarmsNotificationType: .bark,
                sentryNotificationConfigBark: .init(endpoint: "http://["),
                sentryRecordingEnabled: false,
                sentryRecordingDevice: nil
            ),
            onAlarmingActivaty: { _ in },
            shouldStartRuntimeLoop: false,
            barkRequestSender: { _ in
                requestCount += 1
            }
        )

        sentry.sendBarkNotification(message: "test")
        XCTAssertFalse(sentry.hasPostedNotification)
        XCTAssertEqual(requestCount, 0)

        sentry.sendBarkNotification(message: "test-again")
        XCTAssertFalse(sentry.hasPostedNotification)
        XCTAssertEqual(requestCount, 0)
    }

    @MainActor
    func testStopAllowsImmediateRunBeforeOldWindowAnimationCompletes() async throws {
        let windowFactory = MockWindowFactory()
        var pendingCloseCompletions: [() -> Void] = []
        let sentry = Sentry(
            configuration: .init(),
            onAlarmingActivaty: { _ in },
            shouldStartRuntimeLoop: false,
            makeWindowController: { _ in
                windowFactory.makeWindowController()
            },
            animateWindowClose: { _, completion in
                pendingCloseCompletions.append(completion)
            },
            readSystemVolume: { 0.5 },
            setSystemVolume: { _ in }
        )

        sentry.run()
        let firstWindow = try XCTUnwrap(windowFactory.createdWindowControllers.first)
        XCTAssertEqual(sentry.currentStatus, .running)

        sentry.stop()
        await Task.yield()
        XCTAssertEqual(sentry.currentStatus, .idle)
        XCTAssertEqual(firstWindow.closeCount, 0)
        XCTAssertEqual(pendingCloseCompletions.count, 1)

        sentry.run()
        let secondWindow = try XCTUnwrap(windowFactory.createdWindowControllers.last)
        XCTAssertEqual(sentry.currentStatus, .running)
        XCTAssertTrue(firstWindow !== secondWindow)

        pendingCloseCompletions.removeFirst()()

        XCTAssertEqual(firstWindow.closeCount, 1)
        XCTAssertEqual(secondWindow.closeCount, 0)
        XCTAssertEqual(sentry.currentStatus, .running)
    }

    func testRuntimeTransitionsRemainRecoverable() async {
        let snapshots = SnapshotFeeder(
            snapshots: [
                .init(lidClosed: false, networkConnected: true, powerConnected: true),
                .init(lidClosed: true, networkConnected: true, powerConnected: true),
            ]
        )
        let alarms = AlarmRecorder()
        let runtime = SentryMonitorRuntime(
            configuration: .init(
                sentryTriggersLidEnabled: true,
                sentryTriggersInternetEnabled: false,
                sentryTriggersPowerEnabled: false
            ),
            deviceSnapshotProvider: { snapshots.next() },
            onHeartbeat: {},
            onAlarm: { reason in
                await alarms.append(reason)
            },
            sleep: {}
        )

        await runtime.start(loop: false)
        var state = await runtime.currentState()
        XCTAssertEqual(state, .running)

        await runtime.tick()
        var alarmCount = await alarms.count()
        state = await runtime.currentState()
        XCTAssertEqual(alarmCount, 0)
        XCTAssertEqual(state, .running)

        await runtime.tick()
        alarmCount = await alarms.count()
        state = await runtime.currentState()
        XCTAssertEqual(alarmCount, 1)
        XCTAssertEqual(state, .alarming)

        await runtime.unlockAlarm()
        state = await runtime.currentState()
        XCTAssertEqual(state, .running)

        await runtime.stop()
        state = await runtime.currentState()
        XCTAssertEqual(state, .idle)

        await runtime.start(loop: false)
        state = await runtime.currentState()
        XCTAssertEqual(state, .running)
    }

    func testRecordingOutputURLsAreUniqueWithinSameSecond() {
        let directory = URL(fileURLWithPath: "/tmp/VideoClip", isDirectory: true)
        let now = Date(timeIntervalSinceReferenceDate: 12345.678)
        let first = RecordingOutputURLBuilder.makeURL(
            in: directory,
            now: now,
            uuid: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        )
        let second = RecordingOutputURLBuilder.makeURL(
            in: directory,
            now: now,
            uuid: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        )

        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first.deletingLastPathComponent(), directory)
        XCTAssertEqual(second.deletingLastPathComponent(), directory)
        XCTAssertEqual(first.pathExtension, "mov")
        XCTAssertTrue(first.lastPathComponent.hasPrefix("Sentry_"))
    }

    func testSentinelIPCPayloadsRoundTrip() throws {
        let request = SentinelIPCRequest(action: .start)
        let decodedRequest = try JSONDecoder().decode(
            SentinelIPCRequest.self,
            from: try JSONEncoder().encode(request)
        )
        XCTAssertEqual(decodedRequest.action, .start)

        let response = SentinelCommandResult(
            ok: true,
            code: nil,
            message: "Sentry started",
            status: SentinelStatusSnapshot(
                state: "Running",
                activityHint: "",
                recordingEnabled: true,
                sleepHoldActive: true,
                sleepHoldSessionId: "cicada-daemon-power-assertion"
            )
        )
        let decodedResponse = try JSONDecoder().decode(
            SentinelCommandResult.self,
            from: try JSONEncoder().encode(response)
        )
        XCTAssertEqual(decodedResponse, response)
    }

    @MainActor
    func testOpenMainWindowInvokesRegisteredWindowOpener() {
        let controller = SentinelController.shared
        controller.clearMainWindowOpenerForTesting()
        // 前置条件:不存在已打开的控制中心窗口。测试宿主就是 App 本体,WindowGroup 在
        // 启动时会自动呈现一个控制中心窗口;openMainWindow 的去重逻辑对已有可见
        // 窗口只置前、不调 opener(这正是单窗口化修复的行为)。
        NSApp.windows
            .filter { SentinelController.isControlCenterWindow($0) }
            .forEach { $0.close() }
        var openCount = 0

        controller.registerMainWindowOpener {
            openCount += 1
        }
        let result = controller.openMainWindow()

        XCTAssertTrue(result.ok)
        XCTAssertEqual(openCount, 1)
        controller.clearMainWindowOpenerForTesting()
    }

    @MainActor
    func testCompletedSentinelSessionRearmsAfterUnlockAndStartsOnNextLock() {
        let controller = SentinelController.shared
        let viewModel = ViewModel.shared
        var isLocked = false
        var startCount = 0

        controller.resetForTesting()
        defer { controller.resetForTesting() }
        controller.configureForTesting(
            isMacLocked: { isLocked },
            makeSentry: {
                startCount += 1
                return Sentry(
                    configuration: .init(),
                    onAlarmingActivaty: { _ in },
                    shouldStartRuntimeLoop: false,
                    makeWindowController: { _ in nil },
                    readSystemVolume: { 0.5 },
                    setSystemVolume: { _ in }
                )
            }
        )

        viewModel.status = .completed
        controller.handleTimerTick()
        XCTAssertEqual(viewModel.status, .welcome)
        XCTAssertEqual(startCount, 0)

        isLocked = true
        controller.handleTimerTick()
        XCTAssertEqual(viewModel.status, .running)
        XCTAssertEqual(startCount, 1)
    }

    @MainActor
    func testAlarmStopButtonStopsControllerAndClearsNextSessionReason() async {
        let controller = SentinelController.shared
        controller.resetForTesting()
        defer { controller.resetForTesting() }
        controller.configureForTesting(
            isMacLocked: { true },
            makeSentry: {
                Sentry(
                    configuration: .init(),
                    onAlarmingActivaty: { _ in },
                    shouldStartRuntimeLoop: false,
                    makeWindowController: { _ in nil },
                    readSystemVolume: { 0.5 },
                    setSystemVolume: { _ in }
                )
            }
        )

        XCTAssertTrue(controller.start().ok)
        AppModel.shared.alarm.activate(reason: "电源断开")
        await AppModel.shared.alarm.stop()

        XCTAssertNil(controller.sentry)
        XCTAssertEqual(controller.viewModel.status, .completed)
        XCTAssertFalse(AppModel.shared.alarm.isActive)
        XCTAssertEqual(AppModel.shared.alarm.reason, "")

        XCTAssertTrue(controller.start().ok)
        XCTAssertFalse(AppModel.shared.alarm.isActive)
        XCTAssertEqual(AppModel.shared.alarm.reason, "")
    }

    @MainActor
    func testUnlockAlarmClearsAlarmStateAndContinuesMonitoring() {
        let controller = SentinelController.shared
        controller.resetForTesting()
        defer { controller.resetForTesting() }
        controller.configureForTesting(
            isMacLocked: { true },
            makeSentry: {
                Sentry(
                    configuration: .init(),
                    onAlarmingActivaty: { _ in },
                    shouldStartRuntimeLoop: false,
                    makeWindowController: { _ in nil },
                    readSystemVolume: { 0.5 },
                    setSystemVolume: { _ in }
                )
            }
        )

        XCTAssertTrue(controller.start().ok)
        controller.viewModel.status = .activityDetected
        AppModel.shared.alarm.activate(reason: "网络断开")

        XCTAssertTrue(controller.unlockAlarm().ok)
        XCTAssertEqual(controller.viewModel.status, .running)
        XCTAssertNotNil(controller.sentry)
        XCTAssertFalse(AppModel.shared.alarm.isActive)
        XCTAssertEqual(AppModel.shared.alarm.reason, "")
    }

    @MainActor
    func testCompletedSentinelSessionStartsNextLockWhilePreviousStopIsFinishing() {
        let controller = SentinelController.shared
        let viewModel = ViewModel.shared
        var isLocked = true
        var startCount = 0

        controller.resetForTesting()
        defer { controller.resetForTesting() }
        controller.configureForTesting(
            isMacLocked: { isLocked },
            makeSentry: {
                startCount += 1
                return Sentry(
                    configuration: .init(),
                    onAlarmingActivaty: { _ in },
                    shouldStartRuntimeLoop: false,
                    makeWindowController: { _ in nil },
                    stopMonitorRuntime: { _, _ in },
                    readSystemVolume: { 0.5 },
                    setSystemVolume: { _ in }
                )
            }
        )

        controller.handleTimerTick()
        XCTAssertEqual(viewModel.status, .running)
        XCTAssertEqual(startCount, 1)

        isLocked = false
        controller.handleTimerTick()
        XCTAssertEqual(viewModel.status, .completed)

        controller.handleTimerTick()
        XCTAssertEqual(viewModel.status, .welcome)

        isLocked = true
        controller.handleTimerTick()
        XCTAssertEqual(viewModel.status, .running)
        XCTAssertEqual(startCount, 2)
    }

    @MainActor
    func testAlarmedSentinelSessionRearmsAfterUnlockAndStartsOnNextLock() {
        let controller = SentinelController.shared
        let viewModel = ViewModel.shared
        var isLocked = true
        var startCount = 0

        controller.resetForTesting()
        defer { controller.resetForTesting() }
        controller.configureForTesting(
            isMacLocked: { isLocked },
            makeSentry: {
                startCount += 1
                return Sentry(
                    configuration: .init(),
                    onAlarmingActivaty: { _ in },
                    shouldStartRuntimeLoop: false,
                    makeWindowController: { _ in nil },
                    readSystemVolume: { 0.5 },
                    setSystemVolume: { _ in }
                )
            }
        )

        controller.handleTimerTick()
        XCTAssertEqual(viewModel.status, .running)
        XCTAssertEqual(startCount, 1)

        viewModel.status = .activityDetected
        AppModel.shared.alarm.activate(reason: "旧告警")
        isLocked = false
        controller.handleTimerTick()
        XCTAssertEqual(viewModel.status, .completed)
        XCTAssertFalse(AppModel.shared.alarm.isActive)
        XCTAssertEqual(AppModel.shared.alarm.reason, "")

        controller.handleTimerTick()
        XCTAssertEqual(viewModel.status, .welcome)

        isLocked = true
        controller.handleTimerTick()
        XCTAssertEqual(viewModel.status, .running)
        XCTAssertEqual(startCount, 2)
    }

    @MainActor
    func testSentinelNotifierHandlerValidatesPayloadAndRenders() throws {
        let renderer = RecordingNotificationRenderer()
        let handler = SentinelNotifierRequestHandler(renderer: renderer)
        let request = SentinelNotifyRequest(
            version: 1,
            id: "notify-1",
            source: "test",
            style: "dynamic_island",
            level: "warning",
            title: "Wake up",
            message: "Motion detected",
            durationMs: 100,
            timestamp: 1
        )

        let ok = handler.handle(line: String(data: try JSONEncoder().encode(request), encoding: .utf8)!)
        let invalid = handler.handle(line: "{\"version\":1,\"title\":\"   \"}")

        XCTAssertEqual(ok, SentinelNotifyResponse(ok: true, code: nil, error: nil))
        XCTAssertEqual(invalid.code, "INVALID_PAYLOAD")
        XCTAssertEqual(renderer.rendered, [
            NotchNotificationPayload(
                level: .warning,
                title: "Wake up",
                message: "Motion detected",
                durationMs: 500
            ),
        ])
    }

    @MainActor
    func testSentryOverlayKeepsScreenFrameAcrossAlarmTransitions() throws {
        let sentry = Sentry(configuration: .init(), onAlarmingActivaty: { _ in }, shouldStartRuntimeLoop: false)
        let frame = NSRect(x: -1920, y: 0, width: 1920, height: 1080)
        let window = SentryOverlayWindow(frame: frame, sentry: sentry)
        defer { window.close() }
        let host = try XCTUnwrap(window.contentView as? NSHostingView<SentryView>)
        XCTAssertTrue(host.sizingOptions.isEmpty)

        for alarming in [false, true, false] {
            sentry.isAlrming = alarming
            window.updateConstraintsIfNeeded()
            window.layoutIfNeeded()
            XCTAssertEqual(window.frame, frame)
            XCTAssertEqual(host.frame.size, frame.size)
        }
    }

    @MainActor
    func testShieldWindowFollowsScreenSizeAcrossLockTransitions() throws {
        let model = PrivacyShieldModel()
        let window = PrivacyShieldOverlayWindow()
        defer { window.close() }
        let screen = NSRect(x: 0, y: 0, width: 1512, height: 982)
        window.setFrame(screen, display: false)
        window.installContent(for: model, isPrimary: false)
        let host = try XCTUnwrap(window.contentView as? NSHostingView<PrivacyShieldOverlayView>)
        XCTAssertTrue(host.sizingOptions.isEmpty)

        model.engage()
        for mode in [PrivacyShieldInputMode.localInteractive, .authenticating, .suspended, .remote] {
            model.inputMode = mode
            window.applyInputMode(mode, filterActive: mode == .remote)
            window.updateConstraintsIfNeeded()
            window.layoutIfNeeded()
            XCTAssertEqual(host.frame.size, screen.size)
        }
    }

    /// 刘海窗口几何护栏:窗口必须贴合交互区,不再用全屏宽 frame 横贯屏幕顶部
    /// (旧 1512×200 透明无边框窗口吞掉其下方所有窗口的点击——控制中心顶部死区即此因)。
    func testNotchWindowFramesHugInteractiveRegion() {
        let screenFrame = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let notchRect = CGRect(x: 656, y: 945, width: 200, height: 37)

        let compact = NotchNotificationWindowController.compactFrame(
            screenFrame: screenFrame,
            notchRect: notchRect
        )
        XCTAssertEqual(compact, notchRect)
        XCTAssertEqual(compact.maxY, screenFrame.maxY)
        XCTAssertEqual(compact.midX, screenFrame.midX, accuracy: 0.5)

        let opened = NotchNotificationWindowController.openedFrame(
            screenFrame: screenFrame,
            openedSize: CGSize(width: 600, height: 160)
        )
        XCTAssertEqual(opened.size, CGSize(width: 700, height: 200))
        XCTAssertEqual(opened.maxY, screenFrame.maxY)
        XCTAssertEqual(opened.midX, screenFrame.midX, accuracy: 0.5)
    }

    @MainActor
    func testNotchNotificationViewModelShowAndDismissFiresOnDismissOnce() {
        let vm = NotchNotificationViewModel()
        let payload = NotchNotificationPayload(
            level: .success,
            title: "Saved",
            message: "Config updated",
            durationMs: 1200
        )
        var dismissCount = 0
        vm.onDismiss = {
            dismissCount += 1
        }

        vm.showNotification(payload)
        XCTAssertEqual(vm.status, .opened)
        XCTAssertEqual(vm.payload, payload)

        vm.dismissNotification()
        XCTAssertEqual(vm.status, .closed)
        XCTAssertNil(vm.payload)
        XCTAssertEqual(dismissCount, 1)

        vm.dismissNotification()
        vm.clearNotificationIfNeeded()
        XCTAssertEqual(dismissCount, 1)
    }

    @MainActor
    func testNotchNotificationCoordinatorSerializesNotifications() {
        let presenter = ManualCompletionNotchNotificationPresenter()
        let coordinator = NotchNotificationCoordinator(presenter: presenter)
        let first = NotchNotificationPayload(
            level: .info,
            title: "First",
            message: nil,
            durationMs: 750
        )
        let second = NotchNotificationPayload(
            level: .warning,
            title: "Second",
            message: nil,
            durationMs: 750
        )

        coordinator.render(first)
        XCTAssertEqual(presenter.presentedNotifications, [first])
        XCTAssertEqual(coordinator.pendingNotificationCount, 0)

        coordinator.render(second)
        XCTAssertEqual(presenter.presentedNotifications, [first])
        XCTAssertEqual(coordinator.pendingNotificationCount, 1)

        presenter.completeNext()
        XCTAssertEqual(presenter.presentedNotifications, [first, second])
        XCTAssertEqual(coordinator.pendingNotificationCount, 0)

        presenter.completeNext()
    }

    @MainActor
    func testNotchNotificationCoordinatorCapsPendingQueueAt100AndDropsOldest() {
        let presenter = ManualCompletionNotchNotificationPresenter()
        let coordinator = NotchNotificationCoordinator(presenter: presenter)

        coordinator.render(NotchNotificationPayload(
            level: .info,
            title: "InFlight",
            message: nil,
            durationMs: 750
        ))
        for index in 1 ... 105 {
            coordinator.render(NotchNotificationPayload(
                level: .info,
                title: "Queued-\(index)",
                message: nil,
                durationMs: 750
            ))
        }

        XCTAssertEqual(coordinator.pendingNotificationCount, 100)

        presenter.completeNext()
        XCTAssertEqual(presenter.presentedNotifications.last?.title, "Queued-6")
        XCTAssertEqual(coordinator.pendingNotificationCount, 99)

        while presenter.hasPendingCompletion {
            presenter.completeNext()
        }
        XCTAssertEqual(presenter.presentedNotifications.last?.title, "Queued-105")
        XCTAssertEqual(presenter.presentedNotifications.count, 101)
    }

    func testSentinelRuntimePathsUseInjectedEnvironment() {
        let environment = [
            "CICADA_DAEMON_SOCKET": "/tmp/cicada-daemon.sock",
            "CICADA_NOTIFIER_SOCKET": "/tmp/cicada-notifier.sock",
            "CICADA_SENTINEL_SOCKET": "/tmp/cicada-sentinel.sock",
            "CICADA_HOME": "/tmp/cicada-home",
        ]

        XCTAssertEqual(
            CicadaSentinelPaths.daemonSocketPath(environment: environment, homeDirectory: "/Users/alice"),
            "/tmp/cicada-daemon.sock"
        )
        XCTAssertEqual(
            CicadaSentinelPaths.notifierSocketPath(environment: environment, homeDirectory: "/Users/alice"),
            "/tmp/cicada-notifier.sock"
        )
        XCTAssertEqual(
            CicadaSentinelPaths.sentinelSocketPath(environment: environment, homeDirectory: "/Users/alice"),
            "/tmp/cicada-sentinel.sock"
        )
        XCTAssertEqual(
            CicadaSentinelPaths.configPath(environment: environment, homeDirectory: "/Users/alice"),
            "/tmp/cicada-home/config.json"
        )
        XCTAssertEqual(
            CicadaSentinelPaths.cicadaHomeDirectory(
                environment: environment,
                homeDirectory: "/Users/alice"
            ).path,
            "/tmp/cicada-home"
        )
    }

    func testSentinelRuntimePathsFallbackToUserCicadaHome() {
        XCTAssertEqual(
            CicadaSentinelPaths.daemonSocketPath(environment: [:], homeDirectory: "/Users/alice"),
            "/Users/alice/.cicada/run/daemon.sock"
        )
        XCTAssertEqual(
            CicadaSentinelPaths.configPath(environment: [:], homeDirectory: "/Users/alice"),
            "/Users/alice/.cicada/config.json"
        )
        XCTAssertEqual(
            CicadaSentinelPaths.cicadaHomeDirectory(environment: [:], homeDirectory: "/Users/alice").path,
            "/Users/alice/.cicada"
        )
    }

    func testRelayConfigStoreCreatesDefaultConfigAndPersistsRelayURL() throws {
        let directory = try temporaryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let path = directory.appendingPathComponent("config.json").path
        let store = CicadaRelayConfigStore(path: path)

        let config = try store.loadOrCreate()
        XCTAssertEqual(config.relayURL, "https://example.com")
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertNotNil(config.deviceId.range(of: #"^MAC_[A-F0-9]{32}$"#, options: .regularExpression))

        let saved = try store.saveRelayURL("  https://relay.example.com/api  ")

        XCTAssertEqual(saved.relayURL, "https://relay.example.com/api")
        XCTAssertEqual(try store.loadOrCreate().relayURL, "https://relay.example.com/api")
    }

    func testRelayConfigStoreRejectsInvalidRelayURLWithoutOverwriting() throws {
        let directory = try temporaryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let path = directory.appendingPathComponent("config.json").path
        let store = CicadaRelayConfigStore(path: path)
        _ = try store.loadOrCreate()
        _ = try store.saveRelayURL("https://relay.example.com")
        let before = try Data(contentsOf: URL(fileURLWithPath: path))

        XCTAssertThrowsError(try store.saveRelayURL("ftp://relay.example.com")) { error in
            XCTAssertEqual(error as? CicadaRelayConfigStore.StoreError, .invalidRelayURL)
        }
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), before)

        XCTAssertThrowsError(try store.saveRelayURL("   ")) { error in
            XCTAssertEqual(error as? CicadaRelayConfigStore.StoreError, .emptyRelayURL)
        }
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), before)
        XCTAssertEqual(try store.loadOrCreate().relayURL, "https://relay.example.com")
    }

    func testRelayConfigStorePreservesExistingCLIFieldsWhenSavingRelayURL() throws {
        let directory = try temporaryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let path = directory.appendingPathComponent("config.json").path
        let existing = CicadaRelayConfig(
            relayURL: "https://old.example.com",
            deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF",
            autoConnect: false,
            showNotifications: false,
            enableAutoReconnect: false,
            reconnectInterval: 7000,
            heartbeatInterval: 45000,
            connectionTimeout: 12000
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(existing).write(to: URL(fileURLWithPath: path), options: .atomic)

        let saved = try CicadaRelayConfigStore(path: path).saveRelayURL("https://new.example.com")

        XCTAssertEqual(saved.relayURL, "https://new.example.com")
        XCTAssertEqual(saved.deviceId, existing.deviceId)
        XCTAssertEqual(saved.autoConnect, existing.autoConnect)
        XCTAssertEqual(saved.showNotifications, existing.showNotifications)
        XCTAssertEqual(saved.enableAutoReconnect, existing.enableAutoReconnect)
        XCTAssertEqual(saved.reconnectInterval, existing.reconnectInterval)
        XCTAssertEqual(saved.heartbeatInterval, existing.heartbeatInterval)
        XCTAssertEqual(saved.connectionTimeout, existing.connectionTimeout)
    }

    func testDaemonSleepHoldClientReportsUnavailableSocket() async {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-cicada-daemon-\(UUID().uuidString).sock")
            .path
        let client = CicadaDaemonSleepHoldServiceClient(socketPath: path, timeoutMs: 100)

        let result = await withCheckedContinuation { continuation in
            client.createSession { result in
                continuation.resume(returning: result)
            }
        }

        if case .success = result {
            XCTFail("Expected missing daemon socket to fail")
        }
    }

    func testDaemonSleepHoldClientExtendReassertsPowerAssertion() async throws {
        let server = try DaemonSleepHoldTestServer(expectedRequests: 2)
        try server.start()
        defer { server.stop() }

        let client = CicadaDaemonSleepHoldServiceClient(socketPath: server.socketPath, timeoutMs: 500)
        let created = await withCheckedContinuation { continuation in
            client.createSession { result in
                continuation.resume(returning: result)
            }
        }
        let extended = await withCheckedContinuation { continuation in
            client.extendSession("cicada-daemon-power-assertion") { ok in
                continuation.resume(returning: ok)
            }
        }

        if case .failure(let error) = created {
            XCTFail("Expected create to succeed, got \(error)")
        }
        XCTAssertTrue(extended)
        XCTAssertEqual(server.recordedActions(), ["power_assertion_start", "power_assertion_start"])
    }

    func testOnboardingReturnsAfterReinstallClearsCompletionRecord() throws {
        let suiteName = "com.cicada.onboarding-tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertTrue(OnboardingCompletionPolicy.shouldAutoPresent(defaults: defaults))

        OnboardingCompletionPolicy.markCompleted(defaults: defaults)
        XCTAssertFalse(OnboardingCompletionPolicy.shouldAutoPresent(defaults: defaults))

        // 卸载会清空应用偏好，但 macOS 可能保留后台许可。
        defaults.removePersistentDomain(forName: suiteName)
        XCTAssertTrue(OnboardingCompletionPolicy.shouldAutoPresent(defaults: defaults))
    }

    func testEmbeddedDaemonHostCleansLegacyOnceStartsInProcessAndStopsCleanly() {
        let fakeRuntime = FakeEmbeddedDaemonRuntime(startOutcome: .started)
        var cleanupCount = 0
        let host = EmbeddedDaemonHost(
            runtime: fakeRuntime,
            cleanupLegacyAgent: { cleanupCount += 1 },
            isExternalDaemonResponsive: { false }
        )

        XCTAssertEqual(host.ensureRunning(), .enabled)
        XCTAssertEqual(cleanupCount, 1)
        XCTAssertEqual(fakeRuntime.startCount, 1)

        // 幂等：已在运行时不再重复清理或重启
        XCTAssertEqual(host.ensureRunning(), .enabled)
        XCTAssertEqual(cleanupCount, 1)
        XCTAssertEqual(fakeRuntime.startCount, 1)

        // 停止后不再允许迟到的启动任务重新拉起
        host.stop()
        XCTAssertEqual(fakeRuntime.stopCount, 1)
        if case .failed = host.ensureRunning() {
            // expected
        } else {
            XCTFail("expected ensureRunning after stop to fail")
        }
        XCTAssertEqual(fakeRuntime.startCount, 1)
    }

    func testEmbeddedDaemonHostReusesResponsiveExternalDaemonOrReportsConflict() {
        let busyRuntime = FakeEmbeddedDaemonRuntime(startOutcome: .lockHeldByAnotherProcess)
        let responsiveHost = EmbeddedDaemonHost(
            runtime: busyRuntime,
            cleanupLegacyAgent: {},
            isExternalDaemonResponsive: { true }
        )
        XCTAssertEqual(responsiveHost.ensureRunning(), .enabled)

        let stuckHost = EmbeddedDaemonHost(
            runtime: FakeEmbeddedDaemonRuntime(startOutcome: .lockHeldByAnotherProcess),
            cleanupLegacyAgent: {},
            isExternalDaemonResponsive: { false }
        )
        if case .failed = stuckHost.ensureRunning() {
            // expected
        } else {
            XCTFail("expected non-responsive lock conflict to fail")
        }
    }

    @MainActor
    func testSystemLockConfirmedDisengagesShieldShowsOverlayAndCompletesOnUnlock() {
        let controller = SentinelController.shared
        let viewModel = ViewModel.shared
        let shield = AppModel.shared.privacyShield
        let windowFactory = MockWindowFactory()
        var isLocked = false

        controller.resetForTesting()
        shield.disengage()
        defer {
            shield.disengage()
            controller.resetForTesting()
        }
        controller.configureForTesting(
            isMacLocked: { isLocked },
            makeSentry: {
                Sentry(
                    configuration: .init(),
                    onAlarmingActivaty: { _ in },
                    shouldStartRuntimeLoop: false,
                    makeWindowController: { _ in windowFactory.makeWindowController() },
                    readSystemVolume: { 0.5 },
                    setSystemVolume: { _ in }
                )
            }
        )

        // 先开幕帘再启动守护（尚未锁屏）：此时浮层被幕帘隐藏。
        shield.engage()
        XCTAssertTrue(shield.isEngaged)
        XCTAssertTrue(controller.start().ok)
        XCTAssertEqual(windowFactory.createdWindowControllers.count, 0)

        // 确认进入系统锁屏后：幕帘立即撤除，锁屏守护浮层立刻展示。
        isLocked = true
        controller.systemLockConfirmed()
        XCTAssertFalse(shield.isEngaged)
        XCTAssertEqual(windowFactory.createdWindowControllers.count, 1)

        // 重复 start（例如 sleep_displays 的第二步）保持幂等且不重复创建浮层。
        let repeatedStart = controller.start()
        XCTAssertTrue(repeatedStart.ok)
        XCTAssertEqual(repeatedStart.code, "already_running")
        XCTAssertEqual(windowFactory.createdWindowControllers.count, 1)

        // 用户解一次系统锁后，守护自动收尾且幕帘保持关闭（无需二次解锁）。
        isLocked = false
        controller.handleTimerTick()
        XCTAssertEqual(viewModel.status, .completed)
        XCTAssertFalse(shield.isEngaged)
    }

    // MARK: - PR-7 Performance & Hardening Regression Tests

    func testStartupLaunchPolicySkipsSandboxProbeWhenNotRequired() {
        var probeCount = 0
        func probe() -> Bool {
            probeCount += 1
            return false
        }

        let decision = StartupLaunchPolicy.evaluate(
            isRunningTests: false,
            isDebugBuild: false,
            isSandboxEnabled: probe(),
            allowsLocalUnsignedLaunch: false,
            requiresSandbox: false
        )

        XCTAssertEqual(decision, .allow)
        XCTAssertEqual(probeCount, 0)

        let testDecision = StartupLaunchPolicy.evaluate(
            isRunningTests: true,
            isDebugBuild: false,
            isSandboxEnabled: probe(),
            allowsLocalUnsignedLaunch: false,
            requiresSandbox: true
        )
        XCTAssertEqual(testDecision, .allow)
        XCTAssertEqual(probeCount, 0)
    }

    @MainActor
    func testAppDelegateRunStartupChecksAsyncRunsOffMainThreadAndPublishes() async {
        let tracker = ThreadRecordingStartupCheckProvider(
            storedSnapshot: StartupCheckSnapshot(
                clamshellClosed: false,
                screenLocked: false,
                wifiConnected: true,
                powerConnected: true,
                batteryLevel: 90,
                hasDefaultSpeaker: false,
                systemVolume: nil
            )
        )
        let appDelegate = AppDelegate(startupCheckProvider: tracker)

        await appDelegate.runStartupChecksAsync()

        XCTAssertEqual(tracker.ranOnMainThread, false)
        XCTAssertEqual(appDelegate.startupDiagnostics.map(\.id), ["default-speaker"])
    }

    func testEmbeddedDaemonHostMigrationMarkerSkipsRepeatedSMAppServiceChecks() throws {
        let suiteName = "com.cicada.migration-tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let dir = try temporaryTestDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let missingPlistPath = dir.appendingPathComponent("com.cicada.agent.plist").path
        let socketPath = dir.appendingPathComponent("daemon.sock").path

        var smQueryCount = 0
        EmbeddedDaemonHost.cleanupLegacyStandaloneAgent(
            daemonSocketPath: socketPath,
            defaults: defaults,
            legacyPlistPath: missingPlistPath,
            unregisterLegacySMService: {
                smQueryCount += 1
                return true
            }
        )
        XCTAssertEqual(smQueryCount, 1)
        XCTAssertTrue(defaults.bool(forKey: EmbeddedDaemonHost.legacyMigrationDefaultsKey))

        // 迁移完成后冷启动不再查询 SMAppService.status。
        EmbeddedDaemonHost.cleanupLegacyStandaloneAgent(
            daemonSocketPath: socketPath,
            defaults: defaults,
            legacyPlistPath: missingPlistPath,
            unregisterLegacySMService: {
                smQueryCount += 1
                return true
            }
        )
        XCTAssertEqual(smQueryCount, 1)

        // 若磁盘再次出现旧版 plist，仍会触发清理并移除文件。
        FileManager.default.createFile(atPath: missingPlistPath, contents: Data("{}".utf8))
        EmbeddedDaemonHost.cleanupLegacyStandaloneAgent(
            daemonSocketPath: socketPath,
            defaults: defaults,
            legacyPlistPath: missingPlistPath,
            unregisterLegacySMService: {
                smQueryCount += 1
                return true
            }
        )
        XCTAssertEqual(smQueryCount, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingPlistPath))
    }

    func testOnboardingQRCodeCacheMemoizesAndUpdatesOnPayloadChange() throws {
        OnboardingQRCodeCache.resetForTesting()
        defer { OnboardingQRCodeCache.resetForTesting() }

        let payloadA = "cicada://pair?code=111111"
        let payloadB = "cicada://pair?code=222222"

        let imgA1 = try XCTUnwrap(OnboardingQRCodeCache.image(for: payloadA))
        let imgA2 = try XCTUnwrap(OnboardingQRCodeCache.image(for: payloadA))
        XCTAssertTrue(imgA1 === imgA2, "Identical payload must return cached NSImage instance")

        let imgB = try XCTUnwrap(OnboardingQRCodeCache.image(for: payloadB))
        XCTAssertFalse(imgA1 === imgB, "Changed payload must regenerate QR image")
    }

    func testDeviceCheckPowerAndBatterySnapshotMatchesIndividualQueries() {
        let snapshot = DeviceCheck.powerAndBatterySnapshot()
        XCTAssertEqual(snapshot.isConnectedToPower, DeviceCheck.isConnectedToPower())
        if let level = snapshot.batteryLevel {
            XCTAssertGreaterThanOrEqual(level, 0)
            XCTAssertLessThanOrEqual(level, 100)
        }
    }

    func testAlarmEngineSpeakerCacheInvalidationAndLeakFreeUID() {
        AlarmEngine.resetCacheForTesting()
        defer { AlarmEngine.resetCacheForTesting() }

        let dev1 = AlarmEngine.defaultSpeakerDevice()
        _ = AlarmEngine.hasBuiltInSpeaker()
        _ = AlarmEngine.readSystemVolume()
        _ = AlarmEngine.readSystemMuted()
        let dev2 = AlarmEngine.defaultSpeakerDevice()

        XCTAssertEqual(dev1, dev2)
        XCTAssertEqual(AlarmEngine.speakerEnumerationCountForTesting, 1)

        AlarmEngine.invalidateSpeakerCache()
        let dev3 = AlarmEngine.defaultSpeakerDevice()
        XCTAssertEqual(dev3, dev1)
        XCTAssertEqual(AlarmEngine.speakerEnumerationCountForTesting, 2)

        for _ in 0 ..< 50 {
            _ = AlarmEngine.builtInSpeakerUID()
        }
        XCTAssertEqual(AlarmEngine.speakerEnumerationCountForTesting, 2)
    }

    func testAppLanguagePrivateBundleCacheAndSwitchInvalidation() throws {
        let suiteName = "com.cicada.lang-cache-tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let appBundle = Bundle(for: AppDelegate.self)
        let resolver = LanguageBundleResolver()

        resolver.setLanguage("zh-Hans", defaults: defaults)
        let zh1 = try XCTUnwrap(resolver.resolvedBundle(for: appBundle, defaults: defaults))
        let zh2 = try XCTUnwrap(resolver.resolvedBundle(for: appBundle, defaults: defaults))
        XCTAssertTrue(zh1 === zh2)
        XCTAssertEqual(resolver.resolveCountForTesting, 1)
        XCTAssertEqual(
            zh1.localizedString(forKey: "Cicada Control Center", value: nil, table: nil),
            "Cicada 控制中心"
        )

        resolver.setLanguage("en", defaults: defaults)
        let en1 = try XCTUnwrap(resolver.resolvedBundle(for: appBundle, defaults: defaults))
        let en2 = try XCTUnwrap(resolver.resolvedBundle(for: appBundle, defaults: defaults))
        XCTAssertTrue(en1 === en2)
        XCTAssertEqual(resolver.resolveCountForTesting, 2)
        XCTAssertEqual(
            en1.localizedString(forKey: "Cicada Control Center", value: nil, table: nil),
            "Cicada Control Center"
        )

        resolver.setLanguage(nil, defaults: defaults)
        XCTAssertNil(resolver.resolvedBundle(for: appBundle, defaults: defaults))
        XCTAssertEqual(resolver.resolveCountForTesting, 3)
    }

    func testSingleInstanceKqueueExitWaitHandlesLiveExitedAndTimeout() throws {
        // 1. Live short-lived child exits promptly via kqueue NOTE_EXIT (well below 50ms sleep overhead)
        let shortChild = Process()
        shortChild.executableURL = URL(fileURLWithPath: "/bin/sleep")
        shortChild.arguments = ["0.02"]
        try shortChild.run()
        let shortPID = shortChild.processIdentifier
        let t0 = DispatchTime.now().uptimeNanoseconds
        kill(shortPID, SIGTERM)
        let exited = SingleInstanceLaunchCoordinator.waitForTermination(of: [shortPID], timeout: 1.0)
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds &- t0) / 1_000_000.0
        shortChild.waitUntilExit()
        XCTAssertTrue(exited)
        XCTAssertLessThan(elapsedMs, 40.0, "kqueue NOTE_EXIT should wake well under legacy 50ms polling")

        // 2. Already-exited PID (ESRCH) returns immediately
        XCTAssertTrue(SingleInstanceLaunchCoordinator.waitForTermination(of: [shortPID], timeout: 0.5))

        // 3. Running process that does not exit within timeout returns false
        let longChild = Process()
        longChild.executableURL = URL(fileURLWithPath: "/bin/sleep")
        longChild.arguments = ["5"]
        try longChild.run()
        defer {
            if longChild.isRunning { longChild.terminate() }
            longChild.waitUntilExit()
        }
        let timedOutResult = SingleInstanceLaunchCoordinator.waitForTermination(
            of: [longChild.processIdentifier],
            timeout: 0.08
        )
        XCTAssertFalse(timedOutResult)
    }

    func testSentinelNotifierServerHoLResilienceTimeoutAndSplitWriteFraming() async throws {
        let socketPath = "/tmp/cicada-nt-\(UUID().uuidString.prefix(8)).sock"
        let renderer = await MainActor.run { RecordingNotificationRenderer() }
        let server = SentinelNotifierServer(
            socketPath: socketPath,
            ioTimeout: 0.25,
            maxConcurrentClients: 8,
            handlerProvider: { SentinelNotifierRequestHandler(renderer: renderer) }
        )
        server.start()
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(30))

        let validPayload = Data(
            #"{"version":1,"style":"dynamic_island","level":"info","title":"Split OK","message":"Chunked"}"#.utf8
        ) + Data([0x0A])

        // 1. Split-write framing across 3 delayed chunks
        let splitReply = await Task.detached {
            Self.sendUDS(socketPath: socketPath, chunks: [
                validPayload.prefix(20),
                validPayload.dropFirst(20).prefix(25),
                validPayload.dropFirst(45),
            ], chunkDelaySeconds: 0.01)
        }.value
        XCTAssertTrue(splitReply.contains("\"ok\":true"), "Split JSON write must succeed: \(splitReply)")

        // 2. Head-of-Line resilience: 1 stalled client holds 450ms while 10 normal requests complete immediately
        let holResult = await Task.detached { () -> (okCount: Int, wallMs: Double) in
            let stallGroup = DispatchGroup()
            let queue = DispatchQueue(label: "test.notifier.hol", attributes: .concurrent)
            stallGroup.enter()
            queue.async {
                defer { stallGroup.leave() }
                let fd = Self.connectUDS(socketPath: socketPath)
                guard fd >= 0 else { return }
                defer { close(fd) }
                Thread.sleep(forTimeInterval: 0.45)
            }
            Thread.sleep(forTimeInterval: 0.02)

            let start = DispatchTime.now().uptimeNanoseconds
            let group = DispatchGroup()
            let lock = NSLock()
            var okCount = 0
            for _ in 0 ..< 10 {
                group.enter()
                queue.async {
                    let reply = Self.sendUDS(socketPath: socketPath, chunks: [validPayload], chunkDelaySeconds: 0)
                    if reply.contains("\"ok\":true") {
                        lock.lock(); okCount += 1; lock.unlock()
                    }
                    group.leave()
                }
            }
            group.wait()
            let wallMs = Double(DispatchTime.now().uptimeNanoseconds &- start) / 1_000_000.0
            stallGroup.wait()
            return (okCount, wallMs)
        }.value
        XCTAssertEqual(holResult.okCount, 10)
        XCTAssertLessThan(holResult.wallMs, 200.0, "Normal notifications must not stall behind a slow client")

        // 3. Non-sending client times out cleanly on server SO_RCVTIMEO (no infinite hang)
        let timeoutElapsedMs = await Task.detached { () -> Double in
            let fd = Self.connectUDS(socketPath: socketPath)
            guard fd >= 0 else { return -1 }
            defer { close(fd) }
            let start = DispatchTime.now().uptimeNanoseconds
            var buf = [UInt8](repeating: 0, count: 64)
            _ = recv(fd, &buf, buf.count, 0)
            return Double(DispatchTime.now().uptimeNanoseconds &- start) / 1_000_000.0
        }.value
        XCTAssertGreaterThanOrEqual(timeoutElapsedMs, 150.0)
        XCTAssertLessThan(timeoutElapsedMs, 1000.0)

        try await Task.sleep(for: .milliseconds(30))
        let renderedCount = await MainActor.run { renderer.rendered.count }
        XCTAssertEqual(renderedCount, 11)
    }

    func testSentinelIPCServerConcurrentBurstAndSplitWriteFraming() async throws {
        let socketPath = "/tmp/cicada-ip-\(UUID().uuidString.prefix(8)).sock"
        let server = SentinelIPCServer(
            socketPath: socketPath,
            ioTimeout: 1.0,
            dispatchTimeout: 2.0,
            actionHandler: { request in
                SentinelCommandResult(ok: true, code: nil, message: request.action.rawValue, status: nil)
            }
        )
        server.start()
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(30))

        // 1. Split-write JSON framing
        let payload = Data(#"{"action":"sentry_status"}"#.utf8) + Data([0x0A])
        let splitReply = await Task.detached {
            Self.sendUDS(socketPath: socketPath, chunks: [
                payload.prefix(11),
                payload.dropFirst(11),
            ], chunkDelaySeconds: 0.01)
        }.value
        XCTAssertTrue(splitReply.contains("\"ok\":true"), "IPC split write must succeed: \(splitReply)")
        XCTAssertTrue(splitReply.contains("sentry_status"))

        // 2. 60 concurrent clients while @MainActor is busy 100ms (non-blocking continuation, zero thread explosion)
        let burstResult = await Task.detached { () -> (okCount: Int, threadDelta: Int) in
            let baselineThreads = Self.currentMachThreadCount()
            DispatchQueue.main.async {
                Thread.sleep(forTimeInterval: 0.1)
            }

            var fds: [Int32] = []
            fds.reserveCapacity(60)
            for _ in 0 ..< 60 {
                let fd = Self.connectUDS(socketPath: socketPath)
                if fd >= 0 {
                    _ = payload.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, payload.count, 0) }
                    fds.append(fd)
                }
            }

            var peakThreads = baselineThreads
            for _ in 0 ..< 10 {
                Thread.sleep(forTimeInterval: 0.01)
                peakThreads = max(peakThreads, Self.currentMachThreadCount())
            }

            var okCount = 0
            for fd in fds {
                var buf = [UInt8](repeating: 0, count: 512)
                let n = recv(fd, &buf, buf.count, 0)
                if n > 0, String(decoding: buf.prefix(Int(n)), as: UTF8.self).contains("\"ok\":true") {
                    okCount += 1
                }
                close(fd)
            }
            return (okCount, max(0, peakThreads - baselineThreads))
        }.value

        XCTAssertEqual(burstResult.okCount, 60)
        XCTAssertLessThan(burstResult.threadDelta, 12, "Non-blocking IPC server must not spawn per-client threads")
    }

    @MainActor
    func testViewModelIdleTimerIsZeroHzUntilActive() {
        let vm = ViewModel()
        vm.status = .welcome
        vm.setExternalActivityActive(false)
        vm.setTimerCallback {}

        XCTAssertFalse(vm.isActiveTimerRunning)

        vm.status = .running
        XCTAssertTrue(vm.isActiveTimerRunning)

        vm.status = .welcome
        XCTAssertFalse(vm.isActiveTimerRunning)

        vm.setExternalActivityActive(true)
        XCTAssertTrue(vm.isActiveTimerRunning)

        vm.setExternalActivityActive(false)
        XCTAssertFalse(vm.isActiveTimerRunning)
    }

    func testSentryMonitorRuntimeThrottlesHeartbeatAndSkipsDisabledTriggers() async {
        let desktopSnapshot = SentryDeviceSnapshot.current(
            for: SentryConfiguration(
                sentryTriggersLidEnabled: true,
                sentryTriggersInternetEnabled: false,
                sentryTriggersPowerEnabled: false
            ),
            isDesktop: true
        )
        XCTAssertNil(desktopSnapshot.lidClosed)
        XCTAssertTrue(desktopSnapshot.networkConnected)
        XCTAssertTrue(desktopSnapshot.powerConnected)

        let counter = HeartbeatCounter()
        let runtime = SentryMonitorRuntime(
            configuration: .init(
                sentryTriggersLidEnabled: false,
                sentryTriggersInternetEnabled: false,
                sentryTriggersPowerEnabled: false
            ),
            deviceSnapshotProvider: {
                .init(lidClosed: nil, networkConnected: true, powerConnected: true)
            },
            onHeartbeatWithNextDelay: {
                await counter.increment()
                return 10.0
            },
            onAlarm: { _ in },
            sleep: {}
        )

        await runtime.start(loop: false)
        await runtime.tick()
        await runtime.tick()
        await runtime.tick()

        let calls = await counter.value()
        XCTAssertEqual(calls, 1, "Subsequent ticks within heartbeat interval must not hop to @MainActor")
        await runtime.stop()
    }

    private static func connectUDS(socketPath: String) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 3, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.initializeMemory(as: CChar.self, repeating: 0)
            _ = socketPath.withCString { src in
                strncpy(buf.baseAddress?.assumingMemoryBound(to: CChar.self), src, maxLen - 1)
            }
        }
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
        if !connected {
            close(fd)
            return -1
        }
        return fd
    }

    private static func sendUDS(
        socketPath: String,
        chunks: [Data],
        chunkDelaySeconds: TimeInterval
    ) -> String {
        let fd = connectUDS(socketPath: socketPath)
        guard fd >= 0 else { return "" }
        defer { close(fd) }

        for (index, chunk) in chunks.enumerated() {
            if index > 0 && chunkDelaySeconds > 0 {
                Thread.sleep(forTimeInterval: chunkDelaySeconds)
            }
            _ = chunk.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, chunk.count, 0) }
        }

        var buffer = [UInt8](repeating: 0, count: 1024)
        let n = recv(fd, &buffer, buffer.count, 0)
        guard n > 0 else { return "" }
        return String(decoding: buffer.prefix(Int(n)), as: UTF8.self)
    }

    private static func currentMachThreadCount() -> Int {
        var list: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        let kr = task_threads(mach_task_self_, &list, &count)
        guard kr == KERN_SUCCESS, let list else { return 0 }
        let n = Int(count)
        vm_deallocate(
            mach_task_self_,
            vm_address_t(bitPattern: list),
            vm_size_t(n * MemoryLayout<thread_t>.stride)
        )
        return n
    }

    @MainActor
    func testShieldWeatherRefreshDelayEnforcesFloorAndBackoff() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)

        // 临近过期强制保底 >= 30s，彻底杜绝 0.01s 死循环
        XCTAssertEqual(ShieldWeatherController.refreshDelay(expiresAt: now.addingTimeInterval(0.01), now: now), 30, accuracy: 0.001)
        XCTAssertEqual(ShieldWeatherController.refreshDelay(expiresAt: now.addingTimeInterval(0.5), now: now), 30, accuracy: 0.001)
        XCTAssertEqual(ShieldWeatherController.refreshDelay(expiresAt: now.addingTimeInterval(15), now: now), 30, accuracy: 0.001)
        XCTAssertEqual(ShieldWeatherController.refreshDelay(expiresAt: now.addingTimeInterval(65), now: now), 30, accuracy: 0.001)
        XCTAssertEqual(ShieldWeatherController.refreshDelay(expiresAt: now.addingTimeInterval(59), now: now), 59, accuracy: 0.001)
        XCTAssertEqual(ShieldWeatherController.refreshDelay(expiresAt: now.addingTimeInterval(1800), now: now), 1740, accuracy: 0.001)
        XCTAssertEqual(ShieldWeatherController.refreshDelay(expiresAt: now.addingTimeInterval(3600), now: now), 1800, accuracy: 0.001)
        XCTAssertEqual(ShieldWeatherController.refreshDelay(expiresAt: now.addingTimeInterval(-5), now: now), 120, accuracy: 0.001)
        XCTAssertEqual(ShieldWeatherController.refreshDelay(expiresAt: nil, now: now), 120, accuracy: 0.001)

        // 连续失败指数退避：60s → 120s → 300s → 900s（封顶）
        let expectedBackoff: [TimeInterval] = [60, 120, 300, 900, 900]
        for (index, expected) in expectedBackoff.enumerated() {
            XCTAssertEqual(
                ShieldWeatherController.refreshDelay(expiresAt: now.addingTimeInterval(1800), now: now, consecutiveFailures: index + 1),
                expected,
                accuracy: 0.001
            )
        }
    }

    func testShieldWeatherFallbackSkipsOfflineTimeoutAndPermissionErrors() {
        XCTAssertFalse(ShieldWeatherController.shouldFallbackToCurrentOnly(after: URLError(.notConnectedToInternet)))
        XCTAssertFalse(ShieldWeatherController.shouldFallbackToCurrentOnly(after: URLError(.timedOut)))
        XCTAssertFalse(ShieldWeatherController.shouldFallbackToCurrentOnly(after: URLError(.cannotFindHost)))
        XCTAssertFalse(ShieldWeatherController.shouldFallbackToCurrentOnly(after: WeatherError.permissionDenied))
        XCTAssertFalse(ShieldWeatherController.shouldFallbackToCurrentOnly(after: CancellationError()))

        let wrappedOffline = NSError(
            domain: "WeatherKitTest",
            code: 1,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: URLError.notConnectedToInternet.rawValue)]
        )
        XCTAssertFalse(ShieldWeatherController.shouldFallbackToCurrentOnly(after: wrappedOffline))

        let hourlyDataUnavailable = NSError(domain: "WeatherKitHourlyDataset", code: 42)
        XCTAssertTrue(ShieldWeatherController.shouldFallbackToCurrentOnly(after: hourlyDataUnavailable))
    }

    @MainActor
    func testShieldWeatherControllerBacksOffOfflineAndStopsPermanentlyOnPermissionDenied() async {
        let model = PrivacyShieldModel()
        model.engage(theme: .rainFog)

        final class FetchTracker: @unchecked Sendable {
            private let lock = NSLock()
            var attempts = 0
            var sleeps: [TimeInterval] = []
            func nextAttempt() -> Int {
                lock.withLock {
                    attempts += 1
                    return attempts
                }
            }
            func recordSleep(_ s: TimeInterval) {
                lock.withLock { sleeps.append(s) }
            }
            func snapshot() -> (Int, [TimeInterval]) {
                lock.withLock { (attempts, sleeps) }
            }
        }

        let tracker = FetchTracker()
        let controller = ShieldWeatherController(
            model: model,
            weatherFetcher: { _, _ in
                let attempt = tracker.nextAttempt()
                if attempt <= 4 {
                    throw URLError(.notConnectedToInternet)
                }
                throw WeatherError.permissionDenied
            },
            sleep: { seconds in
                tracker.recordSleep(seconds)
                await Task.yield()
            }
        )
        defer { controller.stop() }

        let location = CLLocation(latitude: 31.2, longitude: 121.5)
        controller.startWeatherRefreshLoop(for: location, initialDelay: 0)

        for _ in 0 ..< 50 where !controller.isPermissionDenied {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        let (attempts, sleeps) = tracker.snapshot()
        XCTAssertTrue(controller.isPermissionDenied, "permissionDenied must mark permanent stop")
        XCTAssertEqual(attempts, 5)
        XCTAssertEqual(sleeps, [60, 120, 300, 900], "Offline failures must follow 60 -> 120 -> 300 -> 900s backoff")
        XCTAssertEqual(model.environment.status, "当前构建没有 WeatherKit 权限")

        // 永久停机后再次触发不得再发请求
        controller.startWeatherRefreshLoop(for: location, initialDelay: 0)
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(tracker.snapshot().0, 5)
    }

    @MainActor
    func testNotchBackgroundShapeEliminatesOffscreenMaskAndShadowWithoutPath() {
        let shape = NotchBackgroundShape(cornerRadius: 32)
        let path = shape.path(in: CGRect(x: 0, y: 0, width: 664, height: 160))
        XCTAssertFalse(path.isEmpty)
        XCTAssertEqual(path.boundingRect.width, 664, accuracy: 1)
        XCTAssertEqual(path.boundingRect.height, 160, accuracy: 1)

        let vm = NotchNotificationViewModel()
        vm.showNotification(NotchNotificationPayload(level: .info, title: "Test", message: "Body", durationMs: 1000))
        let host = NSHostingView(rootView: NotchNotificationWindowView(vm: vm))
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 200)
        host.wantsLayer = true
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        defer {
            win.contentView = nil
            win.close()
        }
        host.layoutSubtreeIfNeeded()

        var maskedLayers = 0
        var shadowsWithoutPath = 0
        func walk(_ layer: CALayer?) {
            guard let layer else { return }
            if layer.mask != nil { maskedLayers += 1 }
            if layer.shadowOpacity > 0 && layer.shadowPath == nil { shadowsWithoutPath += 1 }
            for sub in layer.sublayers ?? [] { walk(sub) }
        }
        walk(host.layer)
        XCTAssertEqual(maskedLayers, 0, "Notch shape must not allocate offscreen CALayer.mask")
        XCTAssertEqual(shadowsWithoutPath, 0, "Notch shadow must not fall back to shadow-without-path")
    }

    @MainActor
    func testNotchCoordinatorScreenParametersChangeDoesNotEagerlyCreateWindow() async {
        let coordinator = NotchNotificationCoordinator()
        coordinator.start()
        defer { coordinator.stop() }

        XCTAssertFalse(coordinator.hasWindowController)
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertFalse(coordinator.hasWindowController, "Screen parameter changes must not eagerly create a notch window")
    }
}

private final class ThreadRecordingStartupCheckProvider: StartupCheckProviding, @unchecked Sendable {
    private let lock = NSLock()
    private let storedSnapshot: StartupCheckSnapshot
    private var _ranOnMainThread: Bool?

    var ranOnMainThread: Bool? {
        lock.lock()
        defer { lock.unlock() }
        return _ranOnMainThread
    }

    init(storedSnapshot: StartupCheckSnapshot) {
        self.storedSnapshot = storedSnapshot
    }

    func snapshot() -> StartupCheckSnapshot {
        lock.lock()
        _ranOnMainThread = Thread.isMainThread
        lock.unlock()
        return storedSnapshot
    }
}

private actor HeartbeatCounter {
    private var count = 0

    func increment() {
        count += 1
    }

    func value() -> Int {
        count
    }
}

private final class FakeEmbeddedDaemonRuntime: EmbeddedDaemonRuntimeControlling {
    var isRunning = false
    let startOutcome: CicadaDaemonStartOutcome
    private(set) var startCount = 0
    private(set) var stopCount = 0

    init(startOutcome: CicadaDaemonStartOutcome) {
        self.startOutcome = startOutcome
    }

    func start(enableFileLogging: Bool) -> CicadaDaemonStartOutcome {
        startCount += 1
        if startOutcome == .started || startOutcome == .alreadyRunning {
            isRunning = true
        }
        return startOutcome
    }

    func stop() {
        stopCount += 1
        isRunning = false
    }
}

@MainActor
private func makeIsolatedConfigModel() throws -> (ConfigModel, () -> Void) {
    let directory = try temporaryTestDirectory()
    let suiteName = "com.cicada.sentry-tests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    let model = ConfigModel(
        store: ConfigStore(path: directory.appendingPathComponent("config.json").path),
        sentryStore: SentryConfigStore(
            path: directory.appendingPathComponent("sentry-config.json").path,
            legacyDefaults: defaults
        )
    )
    return (model, {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
    })
}

private func temporaryTestDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("cicada-sentry-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func loadStringCatalog(named name: String) throws -> StringCatalog {
    let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let catalogURL = testsDirectory
        .deletingLastPathComponent()
        .appendingPathComponent("Sentry")
        .appendingPathComponent("\(name).xcstrings")
    let data = try Data(contentsOf: catalogURL)
    return try JSONDecoder().decode(StringCatalog.self, from: data)
}

private func assertSimplifiedChineseCatalogIsComplete(
    _ catalog: StringCatalog,
    catalogName: String,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    var missing: [String] = []
    var untranslated: [String] = []
    var empty: [String] = []
    var legacyBranding: [String] = []

    for (key, entry) in catalog.strings {
        guard let unit = entry.localizations?["zh-Hans"]?.stringUnit else {
            missing.append(key)
            continue
        }
        if unit.state != "translated" {
            untranslated.append(key)
        }
        if unit.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            empty.append(key)
        }
        if unit.value.contains("Sentry") || unit.value.contains("哨兵") {
            legacyBranding.append(key)
        }
    }

    XCTAssertTrue(missing.isEmpty, "\(catalogName) missing zh-Hans: \(missing.sorted())", file: file, line: line)
    XCTAssertTrue(
        untranslated.isEmpty,
        "\(catalogName) has untranslated zh-Hans entries: \(untranslated.sorted())",
        file: file,
        line: line
    )
    XCTAssertTrue(empty.isEmpty, "\(catalogName) has empty zh-Hans entries: \(empty.sorted())", file: file, line: line)
    XCTAssertTrue(
        legacyBranding.isEmpty,
        "\(catalogName) has legacy user-facing branding: \(legacyBranding.sorted())",
        file: file,
        line: line
    )
}

private struct StringCatalog: Decodable {
    let strings: [String: StringCatalogEntry]

    func zhHansValue(for key: String) -> String? {
        strings[key]?.localizations?["zh-Hans"]?.stringUnit?.value
    }

    func enValue(for key: String) -> String? {
        strings[key]?.localizations?["en"]?.stringUnit?.value
    }
}

private struct StringCatalogEntry: Decodable {
    let localizations: [String: StringCatalogLocalization]?
}

private struct StringCatalogLocalization: Decodable {
    let stringUnit: StringCatalogStringUnit?
}

private struct StringCatalogStringUnit: Decodable {
    let state: String
    let value: String
}

private struct MockStartupCheckProvider: StartupCheckProviding {
    let storedSnapshot: StartupCheckSnapshot

    func snapshot() -> StartupCheckSnapshot {
        storedSnapshot
    }
}

private final class MockSleepHoldServiceClient: SleepHoldServiceClient {
    private var createCompletions: [(Result<String, Error>) -> Void] = []
    private var extendCompletions: [(Bool) -> Void] = []

    private(set) var createCallCount = 0
    private(set) var extendCallCount = 0
    private(set) var terminateCallCount = 0
    private(set) var terminatedSessionIDs: [String] = []

    func createSession(completion: @escaping (Result<String, Error>) -> Void) {
        createCallCount += 1
        createCompletions.append(completion)
    }

    func extendSession(_: String, completion: @escaping (Bool) -> Void) {
        extendCallCount += 1
        extendCompletions.append(completion)
    }

    func terminateSession(_ sessionId: String, completion: @escaping (Bool) -> Void) {
        terminateCallCount += 1
        terminatedSessionIDs.append(sessionId)
        completion(true)
    }

    func completeCreate(_ result: Result<String, Error>) {
        guard !createCompletions.isEmpty else { return }
        createCompletions.removeFirst()(result)
    }

    func completeExtend(_ ok: Bool) {
        guard !extendCompletions.isEmpty else { return }
        extendCompletions.removeFirst()(ok)
    }
}

private final class MemoryKeyValueDataStore: KeyValueDataStoring {
    private var storage: [String: Data] = [:]

    func data(forKey key: String) -> Data? {
        storage[key]
    }

    func set(_ data: Data?, forKey key: String) {
        storage[key] = data
    }
}

private actor AlarmRecorder {
    private var reasons: [String] = []

    func append(_ reason: String) {
        reasons.append(reason)
    }

    func count() -> Int {
        reasons.count
    }
}

private final class SnapshotFeeder {
    private var snapshots: [SentryDeviceSnapshot]
    private var index = 0

    init(snapshots: [SentryDeviceSnapshot]) {
        self.snapshots = snapshots
    }

    func next() -> SentryDeviceSnapshot {
        guard !snapshots.isEmpty else {
            return .init(lidClosed: nil, networkConnected: true, powerConnected: true)
        }

        let currentIndex = min(index, snapshots.count - 1)
        if index < snapshots.count - 1 {
            index += 1
        }
        return snapshots[currentIndex]
    }
}

@MainActor
private final class RecordingNotificationRenderer: SentinelNotificationRendering {
    private(set) var rendered: [NotchNotificationPayload] = []

    func render(_ payload: NotchNotificationPayload) {
        rendered.append(payload)
    }
}

@MainActor
private final class ManualCompletionNotchNotificationPresenter: NotchNotificationPresenting {
    private(set) var presentedNotifications: [NotchNotificationPayload] = []
    private var completions: [() -> Void] = []

    var hasPendingCompletion: Bool {
        !completions.isEmpty
    }

    func presentNotification(_ payload: NotchNotificationPayload, completion: @escaping () -> Void) {
        presentedNotifications.append(payload)
        completions.append(completion)
    }

    func completeNext() {
        guard !completions.isEmpty else { return }
        completions.removeFirst()()
    }
}

private final class DaemonSleepHoldTestServer {
    let socketPath: String

    private let expectedRequests: Int
    private let queue = DispatchQueue(label: "com.cicada.sentinel.tests.daemon-sleephold")
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var actions: [String] = []

    init(expectedRequests: Int) throws {
        self.expectedRequests = expectedRequests
        socketPath = "/tmp/cicada-\(UUID().uuidString).sock"
    }

    func start() throws {
        _ = unlink(socketPath)
        let socketFd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard socketFd >= 0 else {
            throw SleepHoldServiceClientError.unavailable("test socket create failed")
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        try copySocketPath(socketPath, into: &addr)

        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socketFd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(socketFd, 4) == 0 else {
            close(socketFd)
            throw SleepHoldServiceClientError.unavailable("test socket bind failed")
        }

        fd = socketFd
        queue.async { [weak self] in
            self?.acceptLoop()
        }
    }

    func stop() {
        if fd >= 0 {
            close(fd)
            fd = -1
        }
        _ = unlink(socketPath)
    }

    func recordedActions() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return actions
    }

    private func acceptLoop() {
        for _ in 0 ..< expectedRequests {
            let clientFd = accept(fd, nil, nil)
            guard clientFd >= 0 else { return }
            handle(clientFd)
            close(clientFd)
        }
    }

    private func handle(_ clientFd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let readSize = recv(clientFd, &buffer, buffer.count, 0)
        guard readSize > 0 else { return }

        let raw = String(decoding: buffer.prefix(Int(readSize)), as: UTF8.self)
        let line = raw.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true)
            .first.map(String.init) ?? ""
        if let data = line.data(using: .utf8),
           let request = try? JSONDecoder().decode(DaemonSleepHoldTestRequest.self, from: data) {
            lock.lock()
            actions.append(request.action)
            lock.unlock()
        }

        let response = #"{"ok":true}"# + "\n"
        response.withCString { pointer in
            _ = Darwin.send(clientFd, pointer, strlen(pointer), 0)
        }
    }

    private func copySocketPath(_ path: String, into addr: inout sockaddr_un) throws {
        let maxPathLength = MemoryLayout.size(ofValue: addr.sun_path)
        guard path.utf8.count < maxPathLength else {
            throw SleepHoldServiceClientError.socketPathTooLong
        }

        withUnsafeMutableBytes(of: &addr.sun_path) { buffer in
            buffer.initializeMemory(as: CChar.self, repeating: 0)
            _ = path.withCString { src in
                strncpy(buffer.baseAddress?.assumingMemoryBound(to: CChar.self), src, maxPathLength - 1)
            }
        }
    }

    private struct DaemonSleepHoldTestRequest: Decodable {
        let action: String
    }
}

@MainActor
private final class MockWindowFactory {
    private(set) var createdWindowControllers: [MockWindowController] = []

    func makeWindowController() -> NSWindowController {
        let controller = MockWindowController()
        createdWindowControllers.append(controller)
        return controller
    }
}

@MainActor
private final class MockWindowController: NSWindowController {
    private(set) var closeCount = 0

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.contentView = NSView(frame: window.contentRect(forFrameRect: window.frame))
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func close() {
        closeCount += 1
        super.close()
    }
}

