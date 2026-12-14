import CicadaUI
import Metal
import XCTest

final class MetalAndHardwareTests: XCTestCase {
    func testMacHardwareProfileClassifiesLaptopsAndDesktops() {
        let mbp = MacHardwareProfile.classify(modelIdentifier: "Mac15,6", hasBuiltInBattery: true)
        XCTAssertEqual(mbp.formFactor, .macBookPro)
        XCTAssertFalse(mbp.isDesktop)
        XCTAssertEqual(mbp.assetName, "MacBookProSilkVeil")
        XCTAssertEqual(mbp.sleepTileTitle, "防合盖")
        XCTAssertEqual(mbp.pairingModelTag, "macbook_pro")

        let air = MacHardwareProfile.classify(modelIdentifier: "Mac15,12", hasBuiltInBattery: true)
        XCTAssertEqual(air.formFactor, .macBookAir)
        XCTAssertFalse(air.isDesktop)
        XCTAssertEqual(air.pairingModelTag, "macbook_pro")

        let studio = MacHardwareProfile.classify(modelIdentifier: "Mac14,13", hasBuiltInBattery: false)
        XCTAssertEqual(studio.formFactor, .macStudio)
        XCTAssertTrue(studio.isDesktop)
        XCTAssertEqual(studio.assetName, "MacStudioCutout")
        XCTAssertEqual(studio.sleepTileTitle, "防休眠")
        XCTAssertEqual(studio.onboardingSleepTitle, "熄屏持续运行")
        XCTAssertEqual(studio.pairingModelTag, "mac_studio")

        let mini = MacHardwareProfile.classify(modelIdentifier: "Mac16,10", hasBuiltInBattery: false)
        XCTAssertEqual(mini.formFactor, .macMini)
        XCTAssertTrue(mini.isDesktop)
        XCTAssertEqual(mini.assetName, "MacMiniCutout")
        XCTAssertEqual(mini.pairingModelTag, "mac_mini")

        // 未知未来机型依靠内置电池自动区分笔记本与台式机
        let futureLaptop = MacHardwareProfile.classify(modelIdentifier: "Mac99,1", hasBuiltInBattery: true)
        XCTAssertFalse(futureLaptop.isDesktop)

        let futureDesktop = MacHardwareProfile.classify(modelIdentifier: "Mac99,2", hasBuiltInBattery: false)
        XCTAssertTrue(futureDesktop.isDesktop)
    }

    func testCircadianAtmosphereEvolvesContinuouslyAcrossDayAndNight() {
        let noon = CircadianAtmosphere.compute(slotOverride: .noon)
        let sunset = CircadianAtmosphere.compute(slotOverride: .sunset)
        let night = CircadianAtmosphere.compute(slotOverride: .night)

        XCTAssertFalse(noon.isDark)
        XCTAssertGreaterThan(noon.dayFactor, 0.85)
        XCTAssertGreaterThan(sunset.goldenFactor, 0.70)
        XCTAssertTrue(night.isDark)
        XCTAssertLessThan(night.dayFactor, 0.1)
        XCTAssertGreaterThan(night.snowFactor, 0.65)
        // 长虹玻璃随昼夜自动从冰晶白演进到极夜灰
        XCTAssertGreaterThan(noon.flutedBaseTint.x, 0.80)
        XCTAssertLessThan(night.flutedBaseTint.x, 0.20)
    }

    func testPhysicsWorldAdvancesDropletsAndSnowflakes() {
        let world = PrivacyShieldPhysicsWorld(dropletCount: 32, snowCount: 24)
        let initialSnowY = world.snowflakes.map(\.position.y)
        let initialDropY = world.droplets.map(\.position.y)

        for step in 0 ..< 45 {
            world.step(dt: 1.0 / 60.0, time: Float(step) / 60.0, windStrength: 1.0)
        }

        let movedDrops = zip(initialDropY, world.droplets.map(\.position.y)).filter { abs($0 - $1) > 0.001 }.count
        let movedSnow = zip(initialSnowY, world.snowflakes.map(\.position.y)).filter { abs($0 - $1) > 0.001 }.count
        XCTAssertGreaterThan(movedDrops, 0, "Sliding raindrops should move under gravity")
        XCTAssertEqual(movedSnow, 24, "All snowflakes should drift continuously under wind/gravity")
    }

    func testMetalPrivacyShieldShadersCompileAndCreatePipelines() {
        XCTAssertEqual(MemoryLayout<PhysicsDroplet>.stride, 32)
        XCTAssertEqual(MemoryLayout<PhysicsSnowflake>.stride, 32)
        guard let device = MTLCreateSystemDefaultDevice() else {
            // 无 GPU CI 环境跳过
            return
        }
        let renderer = MetalPrivacyShieldRenderer(device: device, pixelFormat: .bgra8Unorm)
        XCTAssertNotNil(renderer, "All 3 Metal fragment shaders + fog compute kernel must compile cleanly")
    }
}
