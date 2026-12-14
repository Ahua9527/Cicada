import CicadaCore
import CicadaUI
import XCTest

@MainActor
final class PrivacyShieldTests: XCTestCase {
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
        XCTAssertFalse(model.isEngaged)
        XCTAssertTrue(escalated)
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
        XCTAssertFalse(model.isEngaged)
        XCTAssertTrue(escalated)
    }

    func testRainFogWipePointsAutoRecondenseAfterDelay() async throws {
        let model = PrivacyShieldModel(autoHealNanoseconds: 80_000_000)
        model.engage(theme: .rainFog)

        model.appendWipePoint(normalizedX: 0.60, normalizedY: 0.65)
        model.appendWipePoint(normalizedX: 0.72, normalizedY: 0.64)
        XCTAssertEqual(model.wipePoints.count, 2)

        try await Task.sleep(nanoseconds: 180_000_000)
        XCTAssertTrue(model.wipePoints.isEmpty, "wipe points should auto-recondense")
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
            commands: ["status", "privacy_shield_enable", "test_run_start"],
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

        model.xcodebuildEnabled = true
        model.persistLocalPolicy()
        XCTAssertTrue(policyStore.load().xcodebuildEnabled)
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
}
