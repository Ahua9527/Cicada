import AppKit
@testable import CicadaUI
import Metal
import MetalKit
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
        XCTAssertEqual(studio.onboardingSleepTitle, "熄屏运行")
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

    func testAllThreeMetalThemesRenderWithoutNoonOverexposure() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let renderer = MetalPrivacyShieldRenderer(device: device, pixelFormat: .bgra8Unorm)
        else {
            return
        }
        let w = 320
        let h = 200
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: w,
            height: h,
            mipmapped: false
        )
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else {
            XCTFail("Failed to allocate offscreen validation texture")
            return
        }

        renderer.solarSlot = .noon
        let brightDesktop = MTLClearColor(red: 0.84, green: 0.84, blue: 0.85, alpha: 1.0)

        for theme in PrivacyShieldTheme.allCases {
            renderer.activeTheme = theme
            XCTAssertTrue(renderer.renderOffscreen(into: tex, clearColor: brightDesktop, dt: 0.5))

            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)

            var sumLum: Double = 0
            var minLum: Double = 1
            var maxLum: Double = 0
            var over97Count = 0
            let pixelCount = w * h

            for i in stride(from: 0, to: bytes.count, by: 4) {
                let b = Double(bytes[i]) / 255.0
                let g = Double(bytes[i + 1]) / 255.0
                let r = Double(bytes[i + 2]) / 255.0
                let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                sumLum += lum
                minLum = min(minLum, lum)
                maxLum = max(maxLum, lum)
                if lum > 0.97 { over97Count += 1 }
            }

            let meanLum = sumLum / Double(pixelCount)
            let over97Ratio = Double(over97Count) / Double(pixelCount)

            XCTAssertGreaterThan(maxLum - minLum, 0.08, "\(theme) must preserve visible sculptural contrast")
            XCTAssertLessThan(over97Ratio, 0.01, "\(theme) must not clip/overexpose above 0.97 luminance")
            if theme == .flutedGlass {
                XCTAssertLessThan(meanLum, 0.76, "Noon flutedGlass over bright backdrop must stay well below overexposure")
            }
        }
    }

    func testShieldEnvironmentSceneAtmosphereAndLiveSolarCalculation() {
        let dayAtmo = CircadianAtmosphere.compute(environment: ShieldEnvironment(.day))
        let nightAtmo = CircadianAtmosphere.compute(environment: ShieldEnvironment(.night))
        let duskAtmo = CircadianAtmosphere.compute(environment: ShieldEnvironment(.dusk))
        let rainAtmo = CircadianAtmosphere.compute(environment: ShieldEnvironment(.rain))

        XCTAssertFalse(dayAtmo.isDark)
        XCTAssertGreaterThan(dayAtmo.dayFactor, 0.9)
        XCTAssertTrue(nightAtmo.isDark)
        XCTAssertLessThan(nightAtmo.dayFactor, 0.1)
        XCTAssertGreaterThan(duskAtmo.goldenFactor, 0.3)
        XCTAssertGreaterThan(rainAtmo.dayFactor, 0.8)

        // 夏至 UTC 04:00 = 北京 12:00（东经 116.4°、北纬 39.9°）太阳应高悬；UTC 16:00 = 北京 00:00 应为黑夜
        let noonUTC = Date(timeIntervalSince1970: 1_782_014_400) // 2026-06-21T04:00:00Z
        let midnightUTC = Date(timeIntervalSince1970: 1_782_057_600) // 2026-06-21T16:00:00Z
        let beijing = ShieldEnvironment(latitude: 39.9, longitude: 116.4, status: "")

        let beijingNoon = CircadianAtmosphere.compute(date: noonUTC, environment: beijing)
        let beijingMidnight = CircadianAtmosphere.compute(date: midnightUTC, environment: beijing)
        XCTAssertFalse(beijingNoon.isDark)
        XCTAssertGreaterThan(beijingNoon.dayFactor, 0.9)
        XCTAssertTrue(beijingMidnight.isDark)
        XCTAssertLessThan(beijingMidnight.dayFactor, 0.1)
    }

    func testTargetDrawableSizeAdaptsPerThemeAndCapsSoftThemes() {
        // MBP 14" 2x (1512x982) -> 原生 Retina 3024x1964（在 3840x2160 上限内，保留清晰度）
        XCTAssertEqual(
            MetalPrivacyShieldRenderer.targetDrawableSize(
                forBoundsSize: CGSize(width: 1512, height: 982),
                backingScaleFactor: 2,
                theme: .sheerSilk
            ),
            CGSize(width: 3024, height: 1964)
        )
        XCTAssertEqual(
            MetalPrivacyShieldRenderer.targetDrawableSize(
                forBoundsSize: CGSize(width: 1512, height: 982),
                backingScaleFactor: 2,
                theme: .rainFog
            ),
            CGSize(width: 3024, height: 1964)
        )
        XCTAssertEqual(
            MetalPrivacyShieldRenderer.targetDrawableSize(
                forBoundsSize: CGSize(width: 1512, height: 982),
                backingScaleFactor: 2,
                theme: .flutedGlass
            ),
            CGSize(width: 3024, height: 1964)
        )

        // 5K Studio Display 2x (2560x1440 -> 5120x2880) -> soft themes capped to 4K 3840x2160, flutedGlass stays native
        XCTAssertEqual(
            MetalPrivacyShieldRenderer.targetDrawableSize(
                forBoundsSize: CGSize(width: 2560, height: 1440),
                backingScaleFactor: 2,
                theme: .sheerSilk
            ),
            CGSize(width: 3840, height: 2160)
        )
        XCTAssertEqual(
            MetalPrivacyShieldRenderer.targetDrawableSize(
                forBoundsSize: CGSize(width: 2560, height: 1440),
                backingScaleFactor: 2,
                theme: .flutedGlass
            ),
            CGSize(width: 5120, height: 2880)
        )

        // 6K Pro Display XDR 2x (3008x1692 -> 6016x3384) -> capped to 3840x2160 for soft themes, native 6016x3384 for flutedGlass
        XCTAssertEqual(
            MetalPrivacyShieldRenderer.targetDrawableSize(
                forBoundsSize: CGSize(width: 3008, height: 1692),
                backingScaleFactor: 2,
                theme: .sheerSilk
            ),
            CGSize(width: 3840, height: 2160)
        )
        XCTAssertEqual(
            MetalPrivacyShieldRenderer.targetDrawableSize(
                forBoundsSize: CGSize(width: 3008, height: 1692),
                backingScaleFactor: 2,
                theme: .flutedGlass
            ),
            CGSize(width: 6016, height: 3384)
        )
    }

    func testSheerSilkHighResolutionHasSmoothDerivativesWithoutFP16BlockNoise() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let renderer = MetalPrivacyShieldRenderer(device: device, pixelFormat: .bgra8Unorm)
        else {
            return
        }
        // 在 >1024px 宽度下（曾触发 half(clothUV.x) ULP 塌缩与 dfdx 块状噪点），校验相邻像素梯度平滑无棋盘格抖动。
        let w = 1512
        let h = 982
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: w,
            height: h,
            mipmapped: false
        )
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else {
            XCTFail("Failed to allocate high-res validation texture")
            return
        }

        renderer.solarSlot = .noon
        renderer.activeTheme = .sheerSilk
        XCTAssertTrue(renderer.renderOffscreen(into: tex, dt: 0.5))

        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)

        func lum(_ x: Int, _ y: Int) -> Double {
            let idx = (y * w + x) * 4
            return (0.2126 * Double(bytes[idx + 2]) + 0.7152 * Double(bytes[idx + 1]) + 0.0722 * Double(bytes[idx])) / 255.0
        }

        // 统计右半屏 [0.55..0.95] 中段（clothUV.x ∈ [0.5, 1.0] 是 FP16 最粗糙区间）二阶差分抖动幅度
        var secondDiffSum = 0.0
        var spikeCount = 0
        var sampleCount = 0
        for y in stride(from: h / 4, to: (h * 3) / 4, by: 4) {
            for x in (w * 55 / 100) ..< (w * 95 / 100) {
                let d2 = abs(lum(x - 1, y) - 2.0 * lum(x, y) + lum(x + 1, y))
                secondDiffSum += d2
                if d2 > 0.04 { spikeCount += 1 }
                sampleCount += 1
            }
        }
        let meanSecondDiff = secondDiffSum / Double(max(1, sampleCount))
        let spikeRatio = Double(spikeCount) / Double(max(1, sampleCount))

        XCTAssertLessThan(meanSecondDiff, 0.008, "High-res sheerSilk must not exhibit FP16 quad stair-stepping (mean |d2|=\(meanSecondDiff))")
        XCTAssertLessThan(spikeRatio, 0.005, "High-res sheerSilk must not have derivative spike artifacts (spikeRatio=\(spikeRatio))")
    }

    func testMetalRendererLazyFogTexturesIdleComputeSkipAndOpenSlitEarlyOut() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let renderer = MetalPrivacyShieldRenderer(device: device, pixelFormat: .bgra8Unorm)
        else {
            return
        }

        XCTAssertTrue(MetalPrivacyShieldRenderer.isWarmedUp(for: device, pixelFormat: .bgra8Unorm))
        XCTAssertFalse(renderer.hasAllocatedFogTextures, "Default sheerSilk must not allocate 5MB fogTexA/B")
        XCTAssertFalse(renderer.hasAllocatedRainStaticMap)

        let w = 256
        let h = 160
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else {
            XCTFail("Failed to allocate test texture")
            return
        }

        // 1. sheerSilk + flutedGlass 渲染不应分配雨窗纹理
        renderer.activeTheme = .sheerSilk
        renderer.environment = ShieldEnvironment(.day)
        XCTAssertTrue(renderer.renderOffscreen(into: tex, dt: 1.0 / 30.0))
        XCTAssertFalse(renderer.hasAllocatedFogTextures)
        XCTAssertFalse(renderer.hasAllocatedRainStaticMap)

        // 验证白纱拉开中央缝隙早退：中央低 alpha，两侧不透明
        renderer.allowsDesktopReveal = true
        renderer.peekFraction = 0.5
        for _ in 0 ..< 15 {
            XCTAssertTrue(renderer.renderOffscreen(into: tex, dt: 0.05))
        }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let centerIdx = ((h / 2) * w + (w / 2)) * 4
        let edgeIdx = ((h / 2) * w + 8) * 4
        XCTAssertLessThanOrEqual(bytes[centerIdx + 3], 15, "Open sheerSilk slit center must be nearly transparent")
        XCTAssertGreaterThanOrEqual(bytes[edgeIdx + 3], 240, "SheerSilk curtain wing must remain opaque")
        renderer.allowsDesktopReveal = false

        renderer.activeTheme = .flutedGlass
        XCTAssertTrue(renderer.renderOffscreen(into: tex, dt: 1.0 / 30.0))
        XCTAssertFalse(renderer.hasAllocatedFogTextures)
        XCTAssertEqual(renderer.preferredFPS, 1, "Static dry flutedGlass must drop to 1 FPS")

        // 2. 切到 rainFog 按需分配，干燥稳态后跳过 fogStepKernel，擦拭时重新执行，切离即释放
        renderer.activeTheme = .rainFog
        renderer.environment = ShieldEnvironment(.day)
        XCTAssertTrue(renderer.renderOffscreen(into: tex, dt: 1.0 / 30.0))
        XCTAssertTrue(renderer.hasAllocatedFogTextures)
        XCTAssertTrue(renderer.hasAllocatedRainStaticMap)

        XCTAssertTrue(renderer.renderOffscreen(into: tex, dt: 1.0 / 30.0))
        XCTAssertTrue(renderer.lastFrameSkippedFogCompute, "Settled dry rainFog must skip fogStepKernel")

        renderer.allowsDesktopReveal = true
        renderer.stampWipe(from: [0.3, 0.5], to: [0.6, 0.5])
        XCTAssertTrue(renderer.renderOffscreen(into: tex, dt: 1.0 / 30.0))
        XCTAssertFalse(renderer.lastFrameSkippedFogCompute, "Active wipe must dispatch fogStepKernel")

        renderer.activeTheme = .sheerSilk
        XCTAssertFalse(renderer.hasAllocatedFogTextures, "Switching away from rainFog must release fogTexA/B")
        XCTAssertFalse(renderer.hasAllocatedRainStaticMap, "Switching away from rainFog must release rainStaticMap")
    }

    @MainActor
    func testMetalRendererDrawPausesOccludedOrDisplayPausedMTKView() {
        _ = NSApplication.shared
        guard let device = MTLCreateSystemDefaultDevice(),
              let renderer = MetalPrivacyShieldRenderer(device: device, pixelFormat: .bgra8Unorm)
        else {
            return
        }

        let mtkView = MTKView(frame: NSRect(x: 0, y: 0, width: 320, height: 200), device: device)
        let hiddenWindow = NSWindow(
            contentRect: mtkView.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        hiddenWindow.isReleasedWhenClosed = false
        hiddenWindow.contentView = mtkView
        defer {
            mtkView.isPaused = true
            hiddenWindow.contentView = nil
            hiddenWindow.close()
        }

        // 未显示（被遮挡/不可见）窗口调用 draw(in:) 必须立刻将 view.isPaused 置为 true，防止 CVDisplayLink 空转
        mtkView.isPaused = false
        renderer.draw(in: mtkView)
        XCTAssertTrue(mtkView.isPaused, "Occluded window must pause MTKView instead of spinning CVDisplayLink")

        // 无窗口但处于 isDisplayPaused 时同样立刻暂停
        let standaloneView = MTKView(frame: NSRect(x: 0, y: 0, width: 320, height: 200), device: device)
        standaloneView.isPaused = false
        renderer.isDisplayPaused = true
        renderer.draw(in: standaloneView)
        XCTAssertTrue(standaloneView.isPaused, "Display-paused renderer must pause MTKView")
    }
}
