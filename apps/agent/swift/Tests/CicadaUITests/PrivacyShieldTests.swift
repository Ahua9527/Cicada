import CicadaCore
import CicadaIPC
@testable import CicadaUI
import SwiftUI
import XCTest

@MainActor
final class PrivacyShieldTests: XCTestCase {
    func testThemeHubKeepsHeightWhenSelectionChanges() {
        let model = PrivacyShieldModel()
        for isDark in [false, true] {
            let heights = PrivacyShieldTheme.allCases.map { theme in
                model.activeTheme = theme
                let hub = PrivacyShieldThemeHubView(model: model, isDark: isDark)
                return NSHostingView(rootView: hub).fittingSize.height
            }
            XCTAssertEqual(Set(heights).count, 1, "isDark=\(isDark), heights=\(heights)")
        }
    }

    func testRemoteShieldAllowsViewingWithoutLocalControls() {
        let model = PrivacyShieldModel()
        model.engage(theme: .rainFog)
        XCTAssertFalse(model.prefersLocalInteraction)
        XCTAssertFalse(model.allowsDesktopReveal)

        model.inputMode = .remote
        XCTAssertTrue(model.allowsDesktopReveal)
        XCTAssertFalse(model.inputMode.allowsLocalControls)
        for mode in [PrivacyShieldInputMode.authenticating, .suspended, .localOnly("输入过滤不可用")] {
            model.inputMode = mode
            XCTAssertFalse(model.allowsDesktopReveal)
        }
    }

    func testSolarLightingTracksDawnNoonSunsetAndNight() {
        let dawn = SolarLighting.compute(slot: .dawn)
        XCTAssertFalse(dawn.isNight)
        XCTAssertTrue(dawn.isGolden)
        XCTAssertFalse(dawn.isWest)
        XCTAssertLessThan(dawn.sunX, 0.35)

        let noon = SolarLighting.compute(slot: .noon)
        XCTAssertFalse(noon.isNight)
        XCTAssertFalse(noon.isGolden)
        XCTAssertGreaterThan(noon.sunX, 0.45)
        XCTAssertLessThan(noon.sunX, 0.65)
        XCTAssertLessThan(noon.sunY, dawn.sunY)

        let sunset = SolarLighting.compute(slot: .sunset)
        XCTAssertFalse(sunset.isNight)
        XCTAssertTrue(sunset.isGolden)
        XCTAssertTrue(sunset.isWest)
        XCTAssertGreaterThan(sunset.sunX, 0.75)

        let night = SolarLighting.compute(slot: .night)
        XCTAssertTrue(night.isNight)
        XCTAssertFalse(night.isGolden)
    }

    func testEngageDisengageAndThemeSwitching() {
        let model = PrivacyShieldModel(autoHealNanoseconds: 50_000_000)
        var events: [Bool] = []
        model.onEngageChanged = { events.append($0) }

        model.engage(theme: .flutedGlass)
        XCTAssertTrue(model.isEngaged)
        XCTAssertEqual(model.activeTheme, .flutedGlass)
        XCTAssertFalse(model.isThemeHubOpen)
        XCTAssertEqual(events, [true])

        model.isThemeHubOpen = true
        model.disengage()
        XCTAssertFalse(model.isEngaged)
        XCTAssertFalse(model.isThemeHubOpen)
        XCTAssertEqual(events, [true, false])
    }

    func testRequestUnlockHonorsAuthenticationResult() async {
        let model = PrivacyShieldModel()
        model.engage(theme: .sheerSilk)

        model.onAuthenticateUnlock = { false }
        await model.requestUnlock()
        XCTAssertTrue(model.isEngaged)
        XCTAssertNotNil(model.authErrorMessage)

        model.onAuthenticateUnlock = { true }
        await model.requestUnlock()
        XCTAssertFalse(model.isEngaged)
        XCTAssertNil(model.authErrorMessage)
    }

    func testOldAuthenticationCannotUnlockANewShield() async {
        let model = PrivacyShieldModel()
        model.engage()
        model.onAuthenticateUnlock = {
            model.disengage()
            model.engage(theme: .rainFog)
            return true
        }
        await model.requestUnlock()
        XCTAssertTrue(model.isEngaged)
        XCTAssertEqual(model.activeTheme, .rainFog)
        XCTAssertEqual(model.failedUnlockAttempts, 0)
        model.onAuthenticateUnlock = nil
    }

    func testFailedUnlocksAutoEscalateToSystemLock() async {
        let model = PrivacyShieldModel(maxFailedUnlocksBeforeEscalation: 3)
        var escalated = false
        model.onAuthenticateUnlock = { false }
        model.onEscalateToSystemLock = { escalated = true }
        model.engage(theme: .sheerSilk)

        await model.requestUnlock()
        await model.requestUnlock()
        XCTAssertTrue(model.isEngaged)
        XCTAssertFalse(escalated)
        XCTAssertEqual(model.failedUnlockAttempts, 2)

        await model.requestUnlock()
        XCTAssertTrue(escalated)
        XCTAssertTrue(model.isEngaged, "发出锁屏请求时，登录窗口还未确认接管")
        model.disengage()
        XCTAssertFalse(model.isEngaged)
    }

    func testCancelledUnlockDoesNotIncrementStrikesOrEscalate() async {
        let model = PrivacyShieldModel(maxFailedUnlocksBeforeEscalation: 2)
        var escalated = false
        model.onAuthenticateUnlockOutcome = { .cancelled }
        model.onEscalateToSystemLock = { escalated = true }
        model.engage(theme: .flutedGlass)

        for _ in 0..<5 {
            await model.requestUnlock()
        }
        XCTAssertTrue(model.isEngaged)
        XCTAssertEqual(model.failedUnlockAttempts, 0)
        XCTAssertNil(model.authErrorMessage)
        XCTAssertFalse(escalated)

        model.onAuthenticateUnlockOutcome = { .failed("密码错误") }
        await model.requestUnlock()
        XCTAssertEqual(model.failedUnlockAttempts, 1)
        XCTAssertTrue(model.authErrorMessage?.contains("密码错误") == true)

        model.onAuthenticateUnlockOutcome = { .authenticated }
        await model.requestUnlock()
        XCTAssertFalse(model.isEngaged)
        XCTAssertEqual(model.failedUnlockAttempts, 0)
    }

    func testDisengageStopsWeatherPollingWithoutWipingLiveScene() {
        let model = PrivacyShieldModel()
        var stopCount = 0
        model.onStopWeather = { stopCount += 1 }
        model.environment = ShieldEnvironment(latitude: 31.2, longitude: 121.5, status: "")
        model.engage(theme: .rainFog)

        model.disengage()
        XCTAssertEqual(stopCount, 1)
        XCTAssertEqual(model.environment.scene, .live)
    }

    func testPassiveTouchIDUnlockAndEscalationHelpers() {
        let model = PrivacyShieldModel(maxFailedUnlocksBeforeEscalation: 2)
        var escalated = false
        model.onEscalateToSystemLock = { escalated = true }
        model.engage(theme: .flutedGlass)

        model.recordFailedUnlockAttempt(reason: "指纹未匹配")
        XCTAssertTrue(model.isEngaged)
        XCTAssertEqual(model.failedUnlockAttempts, 1)
        XCTAssertTrue(model.authErrorMessage?.contains("指纹未匹配") == true)

        model.completeAuthenticatedUnlock()
        XCTAssertFalse(model.isEngaged)
        XCTAssertEqual(model.failedUnlockAttempts, 0)
        XCTAssertNil(model.authErrorMessage)

        model.engage(theme: .rainFog)
        model.recordFailedUnlockAttempt(reason: "指纹未匹配")
        model.recordFailedUnlockAttempt(reason: "指纹未匹配")
        XCTAssertTrue(escalated)
        XCTAssertTrue(model.isEngaged, "被动指纹失败升级锁屏也必须等待确认")
        model.disengage()
        XCTAssertFalse(model.isEngaged)
    }

    func testRainFogWipePointsAutoRecondenseAfterDelay() async throws {
        let model = PrivacyShieldModel(autoHealNanoseconds: 80_000_000)
        model.engage(theme: .rainFog)

        model.appendWipePoint(normalizedX: 0.60, normalizedY: 0.65)
        model.appendWipePoint(normalizedX: 0.72, normalizedY: 0.64)
        XCTAssertEqual(model.wipePoints.count, 2)
        XCTAssertTrue(model.hasActiveWipes)

        try await Task.sleep(nanoseconds: 180_000_000)
        XCTAssertTrue(model.wipePoints.isEmpty, "wipe points should auto-recondense")
        XCTAssertFalse(model.hasActiveWipes, "hasActiveWipes should reset after auto-recondense")
    }

    func testRainFogWipePublishesOnlyEmptyTransitionsAndPreservesWipePoints() async throws {
        let model = PrivacyShieldModel(autoHealNanoseconds: 90_000_000)
        model.engage(theme: .rainFog)

        var publishCount = 0
        let cancellable = model.objectWillChange.sink { _ in
            publishCount += 1
        }
        defer { withExtendedLifetime(cancellable) {} }

        XCTAssertFalse(model.hasActiveWipes)
        XCTAssertTrue(model.wipePoints.isEmpty)

        // 连续 60 次跨屏擦拭：仅在 empty -> non-empty 触发 1 次发布，且仍保留最多 28 个兼容记录点。
        for i in 0 ..< 60 {
            let x = 0.05 + Double(i) * 0.015
            let y = 0.5 + sin(Double(i) * 0.3) * 0.2
            model.appendWipePoint(normalizedX: x, normalizedY: y)
        }
        XCTAssertTrue(model.hasActiveWipes)
        XCTAssertEqual(model.wipePoints.count, 28)
        XCTAssertEqual(publishCount, 1, "appendWipePoint must publish only on empty -> non-empty transition")

        // 手动清除只在 non-empty -> empty 触发 1 次发布，重复清除不再发布。
        model.clearWipes()
        XCTAssertFalse(model.hasActiveWipes)
        XCTAssertTrue(model.wipePoints.isEmpty)
        XCTAssertEqual(publishCount, 2)

        model.clearWipes()
        XCTAssertEqual(publishCount, 2)

        // 合并复雾计时器：中途追加擦点会延后截止时间，不提前清空。
        model.appendWipePoint(normalizedX: 0.2, normalizedY: 0.3)
        XCTAssertEqual(publishCount, 3)
        try await Task.sleep(nanoseconds: 50_000_000)
        model.appendWipePoint(normalizedX: 0.5, normalizedY: 0.5)
        XCTAssertEqual(publishCount, 3)
        try await Task.sleep(nanoseconds: 55_000_000)
        XCTAssertTrue(model.hasActiveWipes, "extended deadline should still keep wipes active")
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertFalse(model.hasActiveWipes)
        XCTAssertTrue(model.wipePoints.isEmpty)
        XCTAssertEqual(publishCount, 4)
    }

    func testAlarmOverlayContentAndMonitoringOverlayContentConstructCleanly() {
        _ = MonitoringOverlayContent()
        _ = AlarmOverlayContent(reason: "合盖告警") {}
        _ = AlarmEye(mode: .armed)
        _ = AlarmEye(mode: .alarming)
    }

    func testLocalInstrumentLeaseDurationAndClientRevocation() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-ui-inst-\(UUID().uuidString)")
        let policyStore = LocalPolicyStore(path: tempDir.appendingPathComponent("policy.json").path)
        let grantStore = ClientGrantStore(path: tempDir.appendingPathComponent("grants.json").path)
        let identityStore = RelayIdentityStore(path: tempDir.appendingPathComponent("identity.json").path)
        let deviceId = "MAC_0123456789ABCDEF0123456789ABCDEF"
        let identity = try identityStore.loadOrCreate(identityId: deviceId)
        let created = try grantStore.create(
            deviceId: deviceId,
            name: "iPhone 16 Pro",
            commands: ["status", "privacy_shield_enable", "lock"],
            ttlMs: ClientGrantStore.defaultTtlMs
        )

        let model = LocalInstrumentModel(
            pairingCode: "482 · 917",
            policyStore: policyStore,
            grantStore: grantStore,
            identityStore: identityStore
        )
        XCTAssertEqual(model.fullPublicKeyFingerprint, identity.publicKeyFingerprint)
        XCTAssertEqual(model.publicKeyFingerprint, identity.shortPublicKeyFingerprint)

        model.leaseFraction = 0.0
        XCTAssertEqual(model.leaseMinutes, 30)
        XCTAssertEqual(model.formattedLeaseDuration, "00:30")

        model.leaseFraction = 0.57
        XCTAssertEqual(model.leaseMinutes, 150)
        XCTAssertEqual(model.formattedLeaseDuration, "02:30")

        model.leaseFraction = 1.0
        XCTAssertEqual(model.leaseMinutes, 240)
        XCTAssertEqual(model.formattedLeaseDuration, "04:00")

        model.autoLockOnLeaseExpiry = true
        model.persistLocalPolicy()
        XCTAssertTrue(policyStore.load().autoLockOnLeaseExpiry)
        XCTAssertEqual(policyStore.load().defaultLeaseMinutes, 240)

        let qr = model.pairingQRPayload(deviceId: deviceId, relayURL: "https://relay.cicada.app")
        XCTAssertTrue(qr.contains("code=482917"))
        XCTAssertTrue(qr.contains("device=\(deviceId)"))
        XCTAssertTrue(qr.contains("fp=\(identity.publicKeyFingerprint)"))
        XCTAssertFalse(qr.contains("127.0.0.1"), "QR code must never advertise loopback 127.0.0.1")

        XCTAssertEqual(model.authorizedClients.count, 1)
        model.revokeClient(id: created.grant.grantId)
        XCTAssertEqual(model.authorizedClients.count, 0)
        XCTAssertEqual(try grantStore.activeGrants().count, 0)

        model.approveClient(
            AuthorizedClientRecord(
                id: "ios-primary",
                name: "iPhone 16 Pro",
                kind: .ios,
                scopeSummary: "白纱幕帘 · 局域网 3ms",
                publicKeyFingerprint: "ed25519:a4f9…22b1"
            )
        )
        XCTAssertEqual(model.authorizedClients.count, 1)
    }

    func testSetLidSleepPreventionAsyncHandlesSuccessAndFailureOffMainThread() async throws {
        let socketPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("cicada-ui-lid-\(UUID().uuidString.prefix(8)).sock")
            .path
        let server = UdsDaemonControlServer(socketPath: socketPath)
        var receivedActions: [DaemonControlAction] = []
        let actionLock = NSLock()
        try server.start { request in
            actionLock.lock()
            receivedActions.append(request.action)
            actionLock.unlock()
            return DaemonControlResponse(ok: true)
        }
        defer { server.stop() }

        let client = UdsDaemonControlClient(socketPath: socketPath, timeoutMs: 1000)
        let model = LocalInstrumentModel(daemonClient: client)

        let expectedStartToast = MacHardwareProfile.current.isDesktop ? "已开启保持常亮防休眠保护" : "已开启防合盖防休眠保护"
        let expectedStopToast = MacHardwareProfile.current.isDesktop ? "已关闭防休眠保护，恢复系统休眠" : "已关闭防合盖保护，恢复系统休眠"

        let started = await model.setLidSleepPreventionAsync(enabled: true)
        XCTAssertTrue(started)
        XCTAssertFalse(model.isTogglingLidSleepPrevention)
        XCTAssertEqual(model.toastMessage, expectedStartToast)

        let stopped = await model.setLidSleepPreventionAsync(enabled: false)
        XCTAssertTrue(stopped)
        XCTAssertFalse(model.isTogglingLidSleepPrevention)
        XCTAssertEqual(model.toastMessage, expectedStopToast)

        let captured = actionLock.withLock { receivedActions }
        XCTAssertEqual(captured, [.powerAssertionStart, .powerAssertionStop])

        let missingClient = UdsDaemonControlClient(
            socketPath: FileManager.default.temporaryDirectory
                .appendingPathComponent("missing-\(UUID().uuidString.prefix(8)).sock")
                .path,
            timeoutMs: 100
        )
        let offlineModel = LocalInstrumentModel(daemonClient: missingClient)
        let failed = await offlineModel.setLidSleepPreventionAsync(enabled: true)
        XCTAssertFalse(failed)
        XCTAssertFalse(offlineModel.isTogglingLidSleepPrevention)
        XCTAssertTrue(offlineModel.toastMessage?.contains("无法连接") == true)
    }

    func testToggleLidSleepPreventionDetectsUnavailableSleepHoldOnLaptop() async throws {
        let socketPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("cicada-ui-sh-\(UUID().uuidString.prefix(8)).sock")
            .path
        let server = UdsDaemonControlServer(socketPath: socketPath)
        try server.start { _ in
            DaemonControlResponse(
                ok: true,
                commandResult: CommandExecutionResult(
                    success: true,
                    message: "已开启原生防休眠（合盖防休眠未激活：No such file or directory）",
                    data: [
                        "no_sleep_state": "started",
                        "sleep_hold_state": "unavailable",
                        "sleep_hold_error": "No such file or directory",
                    ]
                )
            )
        }
        defer { server.stop() }

        let model = LocalInstrumentModel(daemonClient: UdsDaemonControlClient(socketPath: socketPath, timeoutMs: 1000))
        let laptopOutcome = await model.toggleLidSleepPreventionAsync(enabled: true, requireSleepHold: true)
        XCTAssertEqual(laptopOutcome, .sleepHoldUnavailable("No such file or directory"))
        // 笔记本要求合盖防休眠但 SleepHold 未就绪时应回滚原生断言，避免控制中心与菜单栏状态矛盾。
        XCTAssertFalse(model.nativePowerAssertionActive)

        let desktopOutcome = await model.toggleLidSleepPreventionAsync(enabled: true, requireSleepHold: false)
        XCTAssertEqual(desktopOutcome, .activated)
    }

    func testSelectSceneDoesNotOverrideActiveTheme() {
        let model = PrivacyShieldModel()
        model.activeTheme = .flutedGlass
        model.selectScene(.dusk)
        XCTAssertEqual(model.environment.scene, .dusk)
        XCTAssertEqual(model.activeTheme, .flutedGlass)

        model.activeTheme = .sheerSilk
        model.selectScene(.rain)
        XCTAssertEqual(model.environment.scene, .rain)
        XCTAssertEqual(model.activeTheme, .sheerSilk)
    }
}
