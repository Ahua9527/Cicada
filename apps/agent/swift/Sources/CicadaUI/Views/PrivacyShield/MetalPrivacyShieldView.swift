import AppKit
import ImageIO
import Metal
import MetalKit
import simd
import SwiftUI

// MARK: - 实时昼夜大气与光学参数（全自动连续物理模型）

/// 根据真实系统时钟连续演化的全自动昼夜大气参数：
/// 驱动日照白纱太阳高度/色温、长虹玻璃冰晶白→暖烟茶→极夜灰过渡，以及擦雾雨窗昼夜光场与夜间飘雪。
public struct CircadianAtmosphere: Equatable, Sendable {
    /// 当天连续小时数 `0.0 ..< 24.0`。
    public let hour: Float
    /// 太阳/月亮在屏幕归一化坐标系中的位置 `(x, y)`。
    public let lightPos: SIMD2<Float>
    /// 太阳高度角归一化强度（`0` 为极夜，`1` 为正午）。
    public let dayFactor: Float
    /// 日出/日落黄金暖光权重（`0..1`）。
    public let goldenFactor: Float
    /// 夜间/寒暮飘雪与微霜权重（`0..1`，夜间与清晨自然飘雪）。
    public let snowFactor: Float
    /// 主光源 RGB 色温（清晨杏暖 / 正午日光白 / 日落琥珀 / 月夜银蓝）。
    public let sunColor: SIMD3<Float>
    /// 环境底色 RGB。
    public let ambientColor: SIMD3<Float>
    /// 长虹玻璃昼夜材质色：正午冰晶白 → 晨昏暖烟茶 → 深夜极夜灰。
    public let flutedBaseTint: SIMD3<Float>
    /// 当前整体是否处于深色夜间观感（用于自适应时钟与 HUD 图标颜色）。
    public let isDark: Bool

    public static func compute(date: Date = Date(), slotOverride: SolarSlot = .auto) -> CircadianAtmosphere {
        let cal = Calendar.current
        let comps = cal.dateComponents([.hour, .minute, .second], from: date)
        let realHour = Float(comps.hour ?? 12) + Float(comps.minute ?? 0) / 60.0 + Float(comps.second ?? 0) / 3600.0
        let h: Float
        switch slotOverride {
        case .auto: h = realHour
        case .dawn: h = 7.25
        case .noon: h = 12.75
        case .sunset: h = 17.80
        case .night: h = 22.40
        }

        // 太阳轨线：05:30 东升 → 12:30 天顶 → 19:30 西沉
        let dayProgress = max(0, min(1, (h - 5.5) / 14.0))
        let sunElevation = sin(dayProgress * .pi)
        let dayFactor = max(0, min(1, smoothstep(0.02, 0.42, sunElevation)))

        // 清晨 (6:00~8:30) 与 黄昏 (16:30~19:15) 黄金暖光包络
        let dawnBell = exp(-pow((h - 7.1) / 1.35, 2))
        let sunsetBell = exp(-pow((h - 17.7) / 1.45, 2))
        let goldenFactor = max(0, min(1, max(dawnBell, sunsetBell)))

        // 夜间 / 清冷暮色触发物理飘雪与冰晶微霜（20:00~07:00 最明显，阴雨午后也有极轻冷雾）
        let nightness = 1.0 - dayFactor
        let snowFactor = max(0, min(1, smoothstep(0.28, 0.85, nightness) * 0.92 + dawnBell * 0.25))

        // 光源屏幕坐标
        let lightX: Float
        let lightY: Float
        if dayFactor > 0.08 {
            lightX = 0.14 + dayProgress * 0.72
            lightY = 0.50 - sunElevation * 0.36
        } else {
            let nightWrap = h >= 19.5 ? (h - 19.5) / 10.0 : (h + 4.5) / 10.0
            lightX = 0.22 + max(0, min(1, nightWrap)) * 0.56
            lightY = 0.18 + abs(nightWrap - 0.5) * 0.18
        }

        // 光源色温混合
        let noonSun = SIMD3<Float>(1.00, 0.99, 0.96)
        let goldSun = SIMD3<Float>(1.00, 0.74, 0.44)
        let moonLight = SIMD3<Float>(0.68, 0.80, 0.96)
        let daySun = mix(noonSun, goldSun, goldenFactor * 0.88)
        let sunColor = mix(moonLight, daySun, dayFactor)

        let noonAmbient = SIMD3<Float>(0.93, 0.95, 0.98)
        let goldAmbient = SIMD3<Float>(0.94, 0.85, 0.76)
        let nightAmbient = SIMD3<Float>(0.07, 0.10, 0.16)
        let ambientColor = mix(nightAmbient, mix(noonAmbient, goldAmbient, goldenFactor * 0.78), dayFactor)

        // 长虹玻璃三态自动演化：冰晶白（日间）→ 暖烟茶（晨昏）→ 极夜灰（夜间）
        let iceCrystal = SIMD3<Float>(0.93, 0.96, 0.99)
        let warmSmokedTea = SIMD3<Float>(0.24, 0.18, 0.13)
        let deepObsidian = SIMD3<Float>(0.06, 0.08, 0.12)
        let dayFluted = mix(iceCrystal, warmSmokedTea, goldenFactor * 0.86)
        let flutedBaseTint = mix(deepObsidian, dayFluted, smoothstep(0.15, 0.75, dayFactor))

        let isDark = dayFactor < 0.38

        return CircadianAtmosphere(
            hour: h,
            lightPos: SIMD2<Float>(lightX, lightY),
            dayFactor: dayFactor,
            goldenFactor: goldenFactor,
            snowFactor: snowFactor,
            sunColor: sunColor,
            ambientColor: ambientColor,
            flutedBaseTint: flutedBaseTint,
            isDark: isDark
        )
    }

    private static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = max(0, min(1, (x - edge0) / max(0.0001, edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }

    private static func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> {
        a + (b - a) * max(0, min(1, t))
    }
}

// MARK: - GPU 物理结构体（与 MSL 内存布局严格对齐）

struct ShieldUniforms {
    var resolution: SIMD2<Float>
    var time: Float
    var themeIndex: UInt32
    var lightPos: SIMD2<Float>
    var dayFactor: Float
    var goldenFactor: Float
    var snowFactor: Float
    var peekFraction: Float
    var cursorPos: SIMD2<Float>
    var loupePos: SIMD2<Float>
    var loupeActive: Float
    var taskProgress: Float
    var sunColor: SIMD4<Float>
    var ambientColor: SIMD4<Float>
    var flutedTint: SIMD4<Float>
    var dropletCount: UInt32
    var snowCount: UInt32
    var reduceMotion: Float
    var pad0: Float
}

/// 单颗物理仿真雨滴/滑动水珠（重力 + 表面张力粘滞-滑移 + 速度拉长 + 尾迹擦雾）。
public struct PhysicsDroplet {
    public var position: SIMD2<Float>   // 归一化坐标 (0..1, 0..1)
    public var velocity: SIMD2<Float>   // 归一化速度 / 秒
    public var radius: Float            // 像素等效半径系数 (0.003..0.018)
    public var stretch: Float           // 速度驱动水滴泪滴形拉长 (1.0..2.4)
    public var stickTimer: Float        // 表面张力粘滞计时器（>0 静止蓄力，<=0 滑落）
    public var wobblePhase: Float       // 下滑微摆动相位

    public init(position: SIMD2<Float>, velocity: SIMD2<Float>, radius: Float, stretch: Float, stickTimer: Float, wobblePhase: Float) {
        self.position = position
        self.velocity = velocity
        self.radius = radius
        self.stretch = stretch
        self.stickTimer = stickTimer
        self.wobblePhase = wobblePhase
    }
}

/// 单片物理飘雪/冰晶粒子（3 层视差 + 风场湍流 + 晶面闪烁）。
public struct PhysicsSnowflake {
    public var position: SIMD2<Float>
    public var velocity: SIMD2<Float>
    public var size: Float
    public var depth: Float
    public var phase: Float
    public var spin: Float

    public init(position: SIMD2<Float>, velocity: SIMD2<Float>, size: Float, depth: Float, phase: Float, spin: Float) {
        self.position = position
        self.velocity = velocity
        self.size = size
        self.depth = depth
        self.phase = phase
        self.spin = spin
    }
}

struct FogStepUniforms {
    var prevWipe: SIMD2<Float>
    var currWipe: SIMD2<Float>
    var wipeRadius: Float
    var wipeActive: Float
    var recondenseRate: Float
    var clearAll: Float
    var dropletCount: UInt32
    var pad0: UInt32
}

// MARK: - 真实物理粒子仿真器（独立可单测）

/// 管理擦雾雨窗的重力雨滴粘滞-滑移动力学与夜间飘雪湍流动力学。
public final class PrivacyShieldPhysicsWorld {
    public private(set) var droplets: [PhysicsDroplet] = []
    public private(set) var snowflakes: [PhysicsSnowflake] = []
    private var rngState: UInt64 = 0xC1CADA_2026_0421

    public init(dropletCount: Int = 96, snowCount: Int = 64) {
        droplets.reserveCapacity(dropletCount)
        let runnerCount = max(4, min(10, dropletCount / 8))
        let mediumCount = max(runnerCount + 6, (dropletCount * 45) / 100)
        for i in 0 ..< dropletCount {
            if i < runnerCount {
                // 少量凝结变重的滑落水珠：缓慢积聚、沉静下滑，绝不形成满屏灰条
                let activeNow = i < max(3, runnerCount / 2)
                let r = nextRange(0.0052, 0.0094)
                droplets.append(
                    PhysicsDroplet(
                        position: SIMD2<Float>(nextRange(0.06, 0.94), nextRange(0.05, 0.88)),
                        velocity: SIMD2<Float>(0, activeNow ? nextRange(0.018, 0.052) : 0),
                        radius: r,
                        stretch: activeNow ? nextRange(1.02, 1.14) : 1.0,
                        stickTimer: activeNow ? 0 : nextRange(1.2, 6.0),
                        wobblePhase: nextRange(0, 100.0)
                    )
                )
            } else if i < mediumCount {
                // 中等饱满挂壁晶珠：静置为主，偶发缓慢轻移几毫米即被表面张力拉住
                let r = nextRange(0.0032, 0.0062)
                droplets.append(
                    PhysicsDroplet(
                        position: SIMD2<Float>(nextRange(0.03, 0.97), nextRange(0.03, 0.97)),
                        velocity: .zero,
                        radius: r,
                        stretch: 1.0,
                        stickTimer: nextRange(4.0, 18.0),
                        wobblePhase: nextRange(0, 100.0)
                    )
                )
            } else {
                // 晶莹小挂壁珠：稳定附着，随微凝结缓慢长大
                let r = nextRange(0.0018, 0.0036)
                droplets.append(
                    PhysicsDroplet(
                        position: SIMD2<Float>(nextRange(0.02, 0.98), nextRange(0.02, 0.98)),
                        velocity: .zero,
                        radius: r,
                        stretch: 1.0,
                        stickTimer: nextRange(8.0, 26.0),
                        wobblePhase: nextRange(0, 100.0)
                    )
                )
            }
        }

        snowflakes.reserveCapacity(snowCount)
        for _ in 0 ..< snowCount {
            let depth = nextRange(0.25, 1.0)
            snowflakes.append(
                PhysicsSnowflake(
                    position: SIMD2<Float>(nextRange(0, 1), nextRange(0, 1)),
                    velocity: SIMD2<Float>(nextRange(-0.028, 0.014) * depth, nextRange(0.022, 0.058) * depth),
                    size: (0.0022 + depth * 0.0046),
                    depth: depth,
                    phase: nextRange(0, .pi * 2),
                    spin: nextRange(-2.4, 2.4)
                )
            )
        }
    }

    /// 推进一帧真实物理仿真（`dt` 限幅避免切后台后粒子飞跃）。
    public func step(dt rawDt: Float, time: Float, windStrength: Float = 1.0) {
        let dt = min(max(rawDt, 0.001), 0.05)
        let runnerCount = max(4, min(10, droplets.count / 8))

        // 1. 真实玻璃水珠表面张力粘滞-滑移（克制、有机微偏，绝无呆板直轨或周期蛇形）
        for i in droplets.indices {
            var d = droplets[i]
            let isRunner = i < runnerCount
            let massFactor = pow(d.radius / 0.0072, 2.4)
            if d.stickTimer > 0 {
                d.stickTimer -= dt * (0.42 + massFactor * 0.40)
                let maxGrow: Float = isRunner ? 0.0098 : 0.0064
                d.radius = min(maxGrow, d.radius + dt * 0.000055)
                d.velocity *= max(0, 1.0 - dt * 12.0)
                d.stretch += (1.0 - d.stretch) * min(1, dt * 8)
            } else {
                let gravity: Float = 0.14 * massFactor
                let drag: Float = 2.45 * d.velocity.y
                let minSpeed: Float = isRunner ? 0.018 : 0.010
                let maxSpeed: Float = isRunner ? 0.18 : 0.075
                d.velocity.y = max(minSpeed, min(maxSpeed, d.velocity.y + (gravity - drag) * dt))

                let microSurface = sin(d.position.y * 9.5 + d.wobblePhase) * 0.55
                    + cos(d.position.y * 21.0 + d.position.x * 17.0 + d.wobblePhase * 1.7) * 0.45
                let lateralSlope = microSurface * 0.11 * (0.45 + 0.55 * windStrength)
                let targetVx = clamp(d.velocity.y * lateralSlope, -0.014, 0.014)
                d.velocity.x += (targetVx - d.velocity.x) * min(1, dt * 4.5)

                d.position += d.velocity * dt
                let targetStretch = 1.0 + min(0.28, d.velocity.y * 1.45)
                d.stretch += (targetStretch - d.stretch) * min(1, dt * 8)

                d.radius = max(0.0024, d.radius - dt * 0.00008 * d.velocity.y * 5.0)
                let stopChance: Float = isRunner ? 0.46 : 1.55
                if nextUnit() < dt * stopChance && d.radius < 0.0082 {
                    d.stickTimer = isRunner ? nextRange(0.9, 3.6) : nextRange(3.5, 10.0)
                }
            }

            if d.position.y > 1.06 {
                d.position = SIMD2<Float>(
                    nextRange(0.05, 0.95),
                    isRunner ? nextRange(-0.04, 0.14) : nextRange(0.04, 0.55)
                )
                d.radius = isRunner ? nextRange(0.0052, 0.0094) : nextRange(0.0024, 0.0054)
                d.velocity = SIMD2<Float>(0, isRunner ? nextRange(0.016, 0.042) : 0)
                d.stickTimer = isRunner ? nextRange(0.6, 4.0) : nextRange(4.0, 14.0)
                d.stretch = 1.0
                d.wobblePhase = nextRange(0, 100.0)
            }
            if d.position.x < 0.02 { d.position.x = 0.02 }
            if d.position.x > 0.98 { d.position.x = 0.98 }
            droplets[i] = d
        }

        // 2. 夜间/寒暮飘雪空气阻力 + 风场湍流动力学
        let gust = sin(time * 0.72) * 0.032 + cos(time * 1.45) * 0.014
        for i in snowflakes.indices {
            var s = snowflakes[i]
            let flutter = sin(time * 2.1 + s.phase) * 0.016 * s.depth
            s.position.x += (s.velocity.x + (gust + flutter) * windStrength) * dt
            s.position.y += s.velocity.y * dt
            s.phase += s.spin * dt
            if s.position.y > 1.05 {
                s.position.y = -0.04
                s.position.x = nextRange(0, 1)
            }
            if s.position.x < -0.05 { s.position.x += 1.10 }
            if s.position.x > 1.05 { s.position.x -= 1.10 }
            snowflakes[i] = s
        }
    }

    private func clamp(_ value: Float, _ lo: Float, _ hi: Float) -> Float {
        min(max(value, lo), hi)
    }

    private func nextUnit() -> Float {
        // xorshift64* 确定性高速随机数
        rngState ^= rngState >> 12
        rngState ^= rngState << 25
        rngState ^= rngState >> 27
        let v = rngState &* 2685821657736338717
        return Float(v & 0x00FF_FFFF) / Float(0x0100_0000)
    }

    private func nextRange(_ lo: Float, _ hi: Float) -> Float {
        lo + (hi - lo) * nextUnit()
    }
}

// MARK: - 真实 MSL 着色器源码（运行时编译，兼容 SwiftPM 单测与 Xcode Release）

public enum MetalPrivacyShieldShaders {
    /// 全部三套主题片元着色器 + 雾气凝结/擦除计算内核（MSL 2.4）。
    public static let source: String = #"""
#include <metal_stdlib>
using namespace metal;

struct ShieldUniforms {
    float2 resolution;
    float time;
    uint themeIndex;
    float2 lightPos;
    float dayFactor;
    float goldenFactor;
    float snowFactor;
    float peekFraction;
    float2 cursorPos;
    float2 loupePos;
    float loupeActive;
    float taskProgress;
    float4 sunColor;
    float4 ambientColor;
    float4 flutedTint;
    uint dropletCount;
    uint snowCount;
    float reduceMotion;
    float pad0;
};

struct PhysicsDroplet {
    float2 position;
    float2 velocity;
    float radius;
    float stretch;
    float stickTimer;
    float wobblePhase;
};

struct PhysicsSnowflake {
    float2 position;
    float2 velocity;
    float size;
    float depth;
    float phase;
    float spin;
};

struct FogStepUniforms {
    float2 prevWipe;
    float2 currWipe;
    float wipeRadius;
    float wipeActive;
    float recondenseRate;
    float clearAll;
    uint dropletCount;
    uint pad0;
};

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

// 3-vertex fullscreen triangle
vertex VertexOut fullscreenVertex(uint vid [[vertex_id]]) {
    float2 pos[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0)
    };
    VertexOut out;
    out.position = float4(pos[vid], 0.0, 1.0);
    // Metal texture coordinates: top-left (0, 0), bottom-right (1, 1)
    out.uv = float2(pos[vid].x * 0.5 + 0.5, 0.5 - pos[vid].y * 0.5);
    return out;
}

// MARK: - Utility Noise & Math

static float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static float2 hash22(float2 p) {
    float3 p3 = fract(float3(p.xyx) * float3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.xx + p3.yz) * p3.zy);
}

static float noise2D(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float a = hash21(i);
    float b = hash21(i + float2(1.0, 0.0));
    float c = hash21(i + float2(0.0, 1.0));
    float d = hash21(i + float2(1.0, 1.0));
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

static float fbm(float2 p) {
    float sum = 0.0;
    float amp = 0.5;
    for (int i = 0; i < 4; i++) {
        sum += amp * noise2D(p);
        p = p * 2.03 + float2(13.7, 7.3);
        amp *= 0.5;
    }
    return sum;
}

static float distToSegment(float2 p, float2 a, float2 b) {
    float2 pa = p - a;
    float2 ba = b - a;
    float denom = max(dot(ba, ba), 1e-6);
    float h = clamp(dot(pa, ba) / denom, 0.0, 1.0);
    return length(pa - ba * h);
}

// 柔和胶片高光肩部压缩（ACES/AgX 风格软滚降，彻底杜绝日间长虹玻璃与高光死白过曝）
static float3 softHighlightRolloff(float3 c) {
    float3 x = max(float3(0.0), c);
    return x / (1.0 + max(float3(0.0), x - 0.56) * 0.92);
}

// 二次多项式平滑上确界与下确界（C∞ 液态水珠表面张力平滑融合 Metaball SDF Union）
static float smaxPoly(float a, float b, float k) {
    float h = clamp(0.5 + 0.5 * (b - a) / max(1e-5, k), 0.0, 1.0);
    return mix(a, b, h) + k * h * (1.0 - h);
}

static float sminPoly(float a, float b, float k) {
    float h = clamp(0.5 + 0.5 * (b - a) / max(1e-5, k), 0.0, 1.0);
    return mix(b, a, h) - k * h * (1.0 - h);
}

// 建筑长虹玻璃环境折射底光（克制中灰动态范围，峰值 <= 0.72，严禁日间过曝泛白）
static float3 sampleRefractedEnvironment(float2 uv, constant ShieldUniforms& u) {
    float2 p = clamp(uv, 0.0, 1.0);
    float3 skyTop = mix(
        float3(0.04, 0.07, 0.13),
        mix(float3(0.36, 0.45, 0.54), float3(0.48, 0.33, 0.22), u.goldenFactor * 0.80),
        u.dayFactor
    );
    float3 skyBot = mix(
        float3(0.07, 0.10, 0.16),
        mix(float3(0.50, 0.56, 0.62), float3(0.42, 0.30, 0.23), u.goldenFactor * 0.75),
        u.dayFactor
    );
    float3 col = mix(skyTop, skyBot, smoothstep(0.0, 1.0, p.y));

    float2 dSun = (p - u.lightPos) * float2(u.resolution.x / max(1.0, u.resolution.y), 1.0);
    float sunDist = length(dSun);
    float sunGlow = exp(-sunDist * sunDist * 3.6);
    col += u.sunColor.rgb * sunGlow * (0.12 + 0.10 * u.dayFactor);

    float2 bokeh1 = (p - float2(0.24, 0.36)) * float2(1.4, 1.0);
    float2 bokeh2 = (p - float2(0.76, 0.30)) * float2(1.4, 1.0);
    float b1 = exp(-dot(bokeh1, bokeh1) * 14.0);
    float b2 = exp(-dot(bokeh2, bokeh2) * 12.0);
    col += mix(float3(0.12, 0.58, 0.44), float3(0.68, 0.74, 0.80), u.dayFactor) * b1 * 0.14;
    col += mix(float3(0.76, 0.48, 0.22), u.sunColor.rgb * 0.65, u.dayFactor * 0.5) * b2 * 0.16;
    return col;
}

// MARK: - Compute Kernel: 物理水雾/融霜凝结 + 纤细清澈湿道 + 手指温热擦除（RGBA16F: R=fog, G=meltBeads, B=userWipe, A=rainChannel）

kernel void fogStepKernel(
    texture2d<float, access::read> fogIn [[texture(0)]],
    texture2d<float, access::write> fogOut [[texture(1)]],
    constant FogStepUniforms& u [[buffer(0)]],
    constant PhysicsDroplet* droplets [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = fogOut.get_width();
    uint h = fogOut.get_height();
    if (gid.x >= w || gid.y >= h) return;

    float2 uv = (float2(gid) + 0.5) / float2(w, h);
    float aspect = float(w) / max(1.0, float(h));

    if (u.clearAll > 0.5) {
        fogOut.write(float4(1.0, 0.0, 0.0, 0.0), gid);
        return;
    }

    float4 prev = fogIn.read(gid);
    float fog = prev.r;
    float meltBeads = prev.g;
    float userWipe = prev.b;
    float rainChannel = prev.a;

    // 柔和缓慢复霜：先退去融化水珠，再由晶干向外重新结霜
    fog = min(1.0, fog + (1.0 - fog) * (u.recondenseRate * 0.52));
    meltBeads = max(0.0, meltBeads - u.recondenseRate * 0.34);
    userWipe = max(0.0, userWipe - u.recondenseRate * 0.44);
    rainChannel = max(0.0, rainChannel - u.recondenseRate * 0.90);

    // 1. 用户拖拽温热融霜刷：中心融成澄澈透窗，边缘及融化带析出晶莹细密水珠群（Rime 融霜效应）
    if (u.wipeActive > 0.5) {
        float2 pA = float2(uv.x * aspect, uv.y);
        float2 a = float2(u.prevWipe.x * aspect, u.prevWipe.y);
        float2 b = float2(u.currWipe.x * aspect, u.currWipe.y);
        float d = distToSegment(pA, a, b);
        float clearHole = 1.0 - smoothstep(u.wipeRadius * 0.32, u.wipeRadius * 1.02, d);
        float beadBloom = 1.0 - smoothstep(u.wipeRadius * 0.20, u.wipeRadius * 1.48, d);
        fog = min(fog, 1.0 - clearHole * 0.98);
        userWipe = max(userWipe, clearHole);
        meltBeads = max(meltBeads, beadBloom * 0.98);
    }

    // 2. 少量重水珠缓慢滑过时仅柔和湿润水雾（无锐利竖线裂痕）
    uint count = min(u.dropletCount, 8u);
    for (uint i = 0; i < count; i++) {
        PhysicsDroplet drop = droplets[i];
        if (drop.stickTimer > 0.0 || drop.velocity.y < 0.018 || drop.radius < 0.0056) continue;
        float2 dVec = (uv - drop.position) * float2(aspect, 1.0);
        dVec.y += drop.radius * 0.40;
        float wakeR = drop.radius * 1.15;
        float dist = length(dVec);
        if (dist < wakeR * 1.65) {
            float clear = 1.0 - smoothstep(wakeR * 0.05, wakeR * 1.60, dist);
            fog = min(fog, 1.0 - clear * 0.14);
            rainChannel = max(rainChannel, clear * 0.65);
            meltBeads = max(meltBeads, clear * 0.42);
        }
    }

    fogOut.write(float4(
        clamp(fog, 0.0, 1.0),
        clamp(meltBeads, 0.0, 1.0),
        clamp(userWipe, 0.0, 1.0),
        clamp(rainChannel, 0.0, 1.0)
    ), gid);
}

// MARK: - Theme 1: 真丝/欧根纱物理幕帘（Round 3 终极打磨：开窗微风大弧度飘拂曲线 + 逆光立体纱折 + 丝袜级清透显影）

// 2D 流体微风场：顶部滑轨锚定垂直，中下段随窗外吹入的微风优雅向侧方大弧度飘扬、鼓荡浮动
static float2 curtainBreezeOffset(float2 uv, float t, float motionScale, float2 cursorPos, float layerPhase) {
    float tm = t * motionScale;
    float y = clamp(uv.y, 0.0, 1.0);
    // 顶部 (y=0) 严格锚定，y > 0.12 后如柔软轻纱般顺风弯出优美大弧线
    float hang = pow(y, 1.35);

    // 阵风呼吸节奏（微风一阵阵吹入室内，既有整体向一侧飘扬的主风向，又有柔和回落与涟漪）
    float breezeBreath = 0.62 + 0.38 * sin(tm * 0.48 - uv.x * 1.15 + layerPhase * 0.5);
    float gustFront = 0.64
        + 0.36 * sin(uv.x * 2.20 + y * 1.35 - tm * 0.82 + layerPhase)
        + 0.22 * cos(uv.x * 3.70 - y * 1.70 + tm * 1.12 + layerPhase * 0.7);

    // 核心“随风飘扬”弧线：主风力将纱帘中下部吹出柔和舒展的斜向大弯弧 (~0.18..0.26 屏幕宽度)，叠加灵动 S 形风波
    float mainWindArc = (0.145 + 0.065 * sin(tm * 0.42 - uv.x * 1.1 + layerPhase)) * breezeBreath;
    float flowingSCurve = sin(y * 2.15 - tm * 0.88 - uv.x * 1.75 + layerPhase) * 0.105
        + sin(y * 4.10 - tm * 1.46 + uv.x * 2.90 - layerPhase * 0.8) * 0.036;
    float swayX = (mainWindArc + flowingSCurve * gustFront) * hang;

    // 微风从背后充盈托起白纱的轻盈上浮感
    float liftY = (0.5 + 0.5 * sin(uv.x * 2.60 - tm * 0.90 + y * 2.20 + layerPhase))
        * 0.054 * pow(y, 1.42) * gustFront;

    // 鼠标轻拂白纱的连续丝柔推波
    float2 dc = uv - cursorPos;
    float cursorWave = dc.x * 13.0 * exp(-dot(dc, dc) * 14.5) * 0.032 * hang;
    swayX += cursorWave;

    return float2(swayX, liftY);
}

// 3D 落地轻纱曲面：顶部挂钩自然捏褶 + 顺风斜飘扇形散开 + S 折回叠切边 + 斜向风帆涟漪
static float3 evaluateCurtainCloth(
    float2 clothUV,
    float t,
    float motionScale,
    float2 cursorPos,
    float freqScale,
    float layerPhase
) {
    float tm = t * motionScale;
    float2 disp = curtainBreezeOffset(clothUV, t, motionScale, cursorPos, layerPhase);
    float2 p = float2(clothUV.x - disp.x, clamp(clothUV.y - disp.y, 0.0, 1.0));

    float y = p.y;
    float hang = smoothstep(0.0, 0.14, y) * (0.18 + 0.82 * pow(y, 1.04));

    // 随风扬起时纱裙向下方自然扇形舒展散开
    float fanSpread = 1.0 / (1.0 + 0.22 * pow(y, 1.30));
    float fannedX = (p.x - 0.46) * fanSpread + 0.46;

    float hookWarp = (fbm(float2(fannedX * 2.30 + layerPhase, y * 0.32)) - 0.5) * 0.16;
    float clusterEnv = 0.62 + 0.52 * noise2D(float2(fannedX * 3.0 + layerPhase * 0.7, y * 0.34));
    float xCoord = fannedX + hookWarp;

    // 1. 顶部挂钩精致收褶（仅在 y < 0.16 紧密，向下自然化入随风斜飘的大垂褶）
    float topPinchEnv = exp(-y * 12.5);
    float pinch1 = sin(xCoord * (102.0 * freqScale) + sin(xCoord * 24.0) * 0.65);
    float pinch2 = sin(xCoord * (158.0 * freqScale) + 1.2) * 0.48;
    float headerPinchZ = (pinch1 + pinch2) * 0.20 * topPinchEnv;

    // 2. 随风弯曲的主垂褶 S 形回折（褶线随风呈优美斜弧线流动，不再垂直僵立！）
    float swayPhase = sin(y * 2.40 - tm * 0.96 + p.x * 2.25 + layerPhase) * 1.55 * hang;
    float th1 = xCoord * (35.0 * freqScale) + swayPhase;
    float th2 = xCoord * (59.0 * freqScale) + swayPhase * 1.18 + 1.40;

    float sFold1 = sin(th1 - 0.58 * sin(th1));
    float sFold2 = sin(th2 - 0.40 * sin(th2)) * 0.46;
    float mainDrapeZ = (sFold1 + sFold2) * (0.34 + 0.46 * smoothstep(0.02, 0.24, y)) * clusterEnv;

    float foldTurn1 = smoothstep(0.36, 0.93, sFold1);
    float foldTurn2 = smoothstep(0.32, 0.88, sFold2 * 2.0) * 0.52;
    float overlapLayers = clamp((foldTurn1 * 0.80 + foldTurn2 + topPinchEnv * smoothstep(0.25, 0.9, pinch1) * 0.40) * clusterEnv, 0.0, 1.0);

    // 3. 饱满风帆鼓荡 + 斜向悬链风纹（风从侧面吹起薄纱时特有的斜向飘逸波浪！）
    float windSail = sin(p.x * 4.6 + y * 2.1 - tm * 1.08 + layerPhase) * 0.96 * hang
        + cos(p.x * 8.2 - y * 3.4 - tm * 1.52 - layerPhase) * 0.42 * hang;
    float catenaryRipple = sin(xCoord * (22.0 * freqScale) - y * 7.6 + tm * 2.05 + layerPhase) * 0.28 * hang
        + sin(xCoord * (50.0 * freqScale) + y * 4.6 - tm * 1.58) * 0.12 * hang;
    float skirtBillow = sin(xCoord * (13.5 * freqScale) - tm * 1.80 + y * 4.6 + layerPhase) * 0.38 * pow(y, 1.55);

    float totalZ = headerPinchZ + mainDrapeZ + windSail + catenaryRipple + skirtBillow;
    float billow = clamp((windSail + skirtBillow) * 0.42 + 0.50, 0.0, 1.0);
    return float3(totalZ, overlapLayers, billow);
}

// 单层真丝欧根纱/白丝袜级薄纱着色（顺滑非周期真丝微光泽 + 阳光逆光透射 + 折峰/薄湾鲜明通透对比）
static float4 shadeSheerLayer(
    float2 clothUV,
    constant ShieldUniforms& u,
    float motionScale,
    float freqScale,
    float layerPhase,
    float singlePlyAlpha,
    float foldedPlyAlpha
) {
    float epsX = 0.0022;
    float epsY = 0.0032;
    float3 cC = evaluateCurtainCloth(clothUV, u.time, motionScale, u.cursorPos, freqScale, layerPhase);
    float3 cX = evaluateCurtainCloth(clothUV + float2(epsX, 0.0), u.time, motionScale, u.cursorPos, freqScale, layerPhase);
    float3 cY = evaluateCurtainCloth(clothUV + float2(0.0, epsY), u.time, motionScale, u.cursorPos, freqScale, layerPhase);

    float dHdx = (cX.x - cC.x) / epsX;
    float dHdy = (cY.x - cC.x) / epsY;
    float3 N = normalize(float3(-dHdx * 0.038, -dHdy * 0.030, 1.0));
    float3 V = float3(0.0, 0.0, 1.0);
    float3 L = normalize(float3(0.76 * (u.lightPos.x >= 0.5 ? 1.0 : -1.0), -0.22, 0.61));
    float3 H = normalize(L + V);

    float ndl = dot(N, L);
    float smoothLight = clamp(ndl * 0.5 + 0.5, 0.0, 1.0);
    float grazing = clamp(1.0 - N.z, 0.0, 1.0);
    float grazingTurnback = smoothstep(0.08, 0.56, grazing);

    // 100% 非周期顺滑真丝长纤微纹理（零摩尔纹）
    float2 disp = curtainBreezeOffset(clothUV, u.time, motionScale, u.cursorPos, layerPhase);
    float2 fabricP = float2(clothUV.x - disp.x, clothUV.y - disp.y);
    float warpFiber = fbm(float2(fabricP.x * 115.0, fabricP.y * 5.2)) * 0.68
        + noise2D(float2(fabricP.x * 230.0, fabricP.y * 9.5)) * 0.32;
    float weftSlub = fbm(float2(fabricP.x * 7.5, fabricP.y * 82.0));
    float silkFiberTex = warpFiber * 0.68 + weftSlub * 0.32;

    // 昼夜真丝白纱色阶（引入真实多层叠纱背光自遮挡暗谷：即使底层是全屏纯白网页，背光折沟依然呈现清晰冷珍珠灰立体阴影，绝不糊成白板！）
    float3 dayShadow = mix(float3(0.46, 0.53, 0.64), float3(0.60, 0.45, 0.35), u.goldenFactor * 0.82);
    float3 dayMid    = mix(float3(0.84, 0.88, 0.93), float3(0.92, 0.80, 0.68), u.goldenFactor * 0.78);
    float3 dayLight  = mix(float3(0.99, 0.994, 0.998), float3(0.996, 0.93, 0.83), u.goldenFactor * 0.76);

    float3 nightShadow = float3(0.09, 0.14, 0.23);
    float3 nightMid    = float3(0.28, 0.38, 0.53);
    float3 nightLight  = float3(0.68, 0.79, 0.94);

    float3 sCol = mix(nightShadow, dayShadow, u.dayFactor);
    float3 mCol = mix(nightMid, dayMid, u.dayFactor);
    float3 lCol = mix(nightLight, dayLight, u.dayFactor);

    // 背光折叠槽自遮挡 (self-occlusion)：背向光源的折转侧壁阻挡光线穿透，形成真丝窗帘在亮白窗前标志性的柔润银灰折槽
    float shadowTuck = clamp((1.0 - smoothLight) * (0.45 + 0.55 * grazingTurnback), 0.0, 1.0);
    float shade = clamp(smoothLight * 0.64 + cC.y * 0.20 + cC.z * 0.16 - shadowTuck * 0.22, 0.0, 1.0);
    float3 col = mix(sCol, mCol, smoothstep(0.06, 0.52, shade));
    col = mix(col, lCol, smoothstep(0.44, 0.88, shade));

    // 真丝受光侧折脊逆光银白透射边（仅在受光侧点亮，保留背光侧折槽立体暗影！）
    float anisoSpec = pow(max(0.0, 1.0 - abs(dot(normalize(float3(N.x, N.y * 0.22, N.z)), L))), 4.0) * 0.12;
    float silkSpec = pow(max(0.0, dot(N, H)), 16.0) * 0.15 + anisoSpec;
    float3 rimTint = mix(float3(0.78, 0.88, 0.99), mix(float3(1.0, 0.997, 0.993), u.sunColor.rgb, u.goldenFactor * 0.50), u.dayFactor);
    float litRim = grazingTurnback * smoothstep(0.28, 0.88, smoothLight) * 0.76;
    col = mix(col, rimTint, clamp(litRim, 0.0, 0.78));
    col += u.sunColor.rgb * silkSpec * (0.30 + 0.70 * u.dayFactor);

    float2 lightVec = (clothUV - u.lightPos) * float2(u.resolution.x / max(1.0, u.resolution.y), 1.0);
    float sunBrush = exp(-dot(lightVec, lightVec) * 1.40) * (0.25 + 0.75 * cC.z);
    col += u.sunColor.rgb * sunBrush * (0.04 + 0.09 * u.dayFactor);
    col *= mix(0.978, 1.022, silkFiberTex);

    // 平展单层纱湾保持极低 alpha (丝袜般透景)，而受光折脊与背光自遮挡折槽均具备真实多层叠纱密度
    float clothPly = clamp(cC.y * 0.54 + grazingTurnback * 0.72 + shadowTuck * 0.24 + (silkFiberTex - 0.5) * 0.05, 0.0, 1.0);
    float layerAlpha = mix(singlePlyAlpha, foldedPlyAlpha, clothPly);
    layerAlpha = mix(layerAlpha, min(0.82, layerAlpha + 0.12 * cC.y), 1.0 - smoothstep(0.0, 0.07, clothUV.y));

    return float4(clamp(col, 0.0, 1.0), clamp(layerAlpha, 0.0, 0.85));
}

fragment float4 sheerSilkFragment(
    VertexOut in [[stage_in]],
    constant ShieldUniforms& u [[buffer(0)]]
) {
    float2 uv = in.uv;
    float motionScale = (u.reduceMotion > 0.5) ? 0.20 : 1.0;

    float halfGap = u.peekFraction * 0.46;
    float centerDist = abs(uv.x - 0.5);
    if (halfGap > 0.002 && centerDist < halfGap - 0.020) {
        return float4(0.0, 0.0, 0.0, 0.0);
    }

    float2 clothUV = uv;
    if (halfGap > 0.002) {
        float side = (uv.x < 0.5) ? -1.0 : 1.0;
        float wingSpan = max(0.08, 0.5 - halfGap);
        float localWingX = (side < 0.0)
            ? (uv.x / wingSpan)
            : ((uv.x - (0.5 + halfGap)) / wingSpan);
        clothUV = float2(clamp(localWingX, 0.0, 1.0) * 0.5 + (side > 0.0 ? 0.5 : 0.0), uv.y);
    }

    // 双层落地真丝飘纱：单层平展处总 alpha ≈ 0.13（丝袜般通透显露桌面），折边交叠处 ≈ 0.68..0.78（立体奶白飘纱）
    float4 backLayer = shadeSheerLayer(clothUV, u, motionScale, 0.72, 2.40, 0.05, 0.36);
    float4 frontLayer = shadeSheerLayer(clothUV, u, motionScale, 1.0, 0.0, 0.09, 0.66);

    float outAlpha = frontLayer.a + backLayer.a * (1.0 - frontLayer.a);
    float3 outRGB = (frontLayer.rgb * frontLayer.a + backLayer.rgb * backLayer.a * (1.0 - frontLayer.a)) / max(0.001, outAlpha);
    // 顶部暗装窗帘槽柔和微影
    outRGB *= mix(0.93, 1.0, smoothstep(0.0, 0.038, uv.y));
    outRGB = outRGB / (1.0 + max(float3(0.0), outRGB - 0.92) * 0.75);

    if (halfGap > 0.002) {
        float edgeFeather = smoothstep(halfGap - 0.018, halfGap + 0.014, centerDist);
        outAlpha *= edgeFeather;
    }

    return float4(clamp(outRGB, 0.0, 1.0), clamp(outAlpha, 0.0, 0.84));
}

// MARK: - Theme 2: 超白建筑长虹玻璃（Round 2：零过曝 + 单柱内焦点横向倒像折射 + 晶透水晶棱高光 + 柱面折射任务光丝）

fragment float4 flutedGlassFragment(
    VertexOut in [[stage_in]],
    constant ShieldUniforms& u [[buffer(0)]],
    texture2d<float, access::sample> backdropTex [[texture(0)]]
) {
    constexpr sampler mipSampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    float2 uv = in.uv;
    float2 px = uv * u.resolution;
    float aspect = u.resolution.x / max(1.0, u.resolution.y);

    float loupeMask = 1.0;
    float loupeRim = 0.0;
    if (u.loupeActive > 0.5) {
        float2 dLoupe = (uv - u.loupePos) * float2(aspect, 1.0);
        float dist = length(dLoupe);
        float r = 0.115;
        loupeMask = smoothstep(r * 0.86, r * 1.03, dist);
        loupeRim = exp(-pow((dist - r) / 0.007, 2.0));
    }

    // 1. 精磨建筑柱面棱条几何（24~32px 棱宽 + 棱缝精密倒角）
    float pitchPx = clamp(u.resolution.x / 56.0, 20.0, 34.0);
    float uReed = fract(px.x / pitchPx) * 2.0 - 1.0;
    float seamCrevice = smoothstep(0.85, 0.99, abs(uReed));
    float nx = clamp(uReed * 0.92, -0.95, 0.95);
    float nz = sqrt(max(0.05, 1.0 - nx * nx));

    float verticalDraw = (noise2D(float2(px.x * 0.50, px.y * 0.014)) - 0.5) * 0.024;
    float3 N = normalize(float3(nx + verticalDraw, verticalDraw * 0.25, nz));
    float3 V = float3(0.0, 0.0, 1.0);

    // 2. 单柱内焦点横向倒像折射 + Cauchy RGB 棱边色散（每根竖玻璃柱内都呈现清透立体的S形横向光学折射层次！）
    float3 rR = refract(-V, N, 1.0 / 1.504);
    float3 rG = refract(-V, N, 1.0 / 1.522);
    float3 rB = refract(-V, N, 1.0 / 1.544);

    // 增强单棱横向聚光偏移 + 柱面透镜纵向微阶梯波折（使水平线条透过每根竖棱呈现真实建筑长虹玻璃的错位波折！）
    float dispX = 0.21;
    float dispY = 0.024;
    float reedStepY = sin(uReed * 3.14159) * 0.011;
    float2 uvR = clamp(uv + float2(rR.x * dispX, rR.y * dispY + reedStepY * 1.06), 0.002, 0.998);
    float2 uvG = clamp(uv + float2(rG.x * dispX, rG.y * dispY + reedStepY), 0.002, 0.998);
    float2 uvB = clamp(uv + float2(rB.x * dispX, rB.y * dispY + reedStepY * 0.94), 0.002, 0.998);

    float3 wpRefracted;
    wpRefracted.r = backdropTex.sample(mipSampler, uvR, level(1.4)).r;
    wpRefracted.g = backdropTex.sample(mipSampler, uvG, level(1.4)).g;
    wpRefracted.b = backdropTex.sample(mipSampler, uvB, level(1.4)).b;

    float3 envRefracted;
    envRefracted.r = sampleRefractedEnvironment(uvR, u).r;
    envRefracted.g = sampleRefractedEnvironment(uvG, u).g;
    envRefracted.b = sampleRefractedEnvironment(uvB, u).b;

    float3 refracted = mix(envRefracted, wpRefracted * mix(0.36, 0.82, u.dayFactor), 0.60);

    // 3. 日间清透冰晶超白青玉 → 暮光暖琥珀烟茶 → 深夜黑曜石（三时段色彩性格鲜明，且日间清爽通透绝不过曝！）
    float3 lowIronCore = mix(float3(0.56, 0.64, 0.68), float3(0.42, 0.27, 0.17), u.goldenFactor * 0.88);
    float3 bodyTint = mix(float3(0.06, 0.09, 0.14), lowIronCore, smoothstep(0.12, 0.78, u.dayFactor));

    float3 lowIronCrevice = mix(float3(0.10, 0.17, 0.22), float3(0.13, 0.07, 0.04), u.goldenFactor * 0.88);
    float3 creviceTint = mix(float3(0.02, 0.03, 0.05), lowIronCrevice, smoothstep(0.12, 0.78, u.dayFactor));

    float3 col = mix(refracted, bodyTint, 0.30);

    // 每根柱体内部的晶透 S 形明暗雕塑感
    float lightSide = (u.lightPos.x >= 0.5) ? 1.0 : -1.0;
    float innerCylinderLuster = 0.90 + 0.22 * sin(uReed * 3.14159 * lightSide);
    float grooveDepth = mix(0.44, 1.02, pow(nz, 0.58)) * innerCylinderLuster;
    col *= grooveDepth;
    col = mix(col, creviceTint, seamCrevice * 0.76);

    // 4. 晶锐 1.2px 水晶玻璃高光脊 + 对侧微弱玻璃内壁二次反射丝
    float3 Lsun = normalize(float3((u.lightPos.x - 0.5) * 0.9 + 0.42 * lightSide, -0.20, 0.70));
    float3 Hsun = normalize(Lsun + V);
    float crispSpec = pow(max(0.0, dot(N, Hsun)), 92.0);
    float innerBounce = exp(-pow((uReed + 0.58 * lightSide) / 0.13, 2.0)) * 0.16;

    float cursorDist = abs(uv.x - u.cursorPos.x);
    float cursorCaustic = exp(-cursorDist * cursorDist * 34.0) * pow(abs(nx), 2.0) * 0.13;

    float3 specTint = mix(float3(0.76, 0.87, 0.99), mix(float3(0.97, 0.99, 1.0), u.sunColor.rgb, u.goldenFactor * 0.55), u.dayFactor);
    col += specTint * (crispSpec * 0.58 + innerBounce);
    col += u.sunColor.rgb * cursorCaustic;

    // 胶片高光软滚降（保证日间平均亮度 ~0.40，峰值 < 0.78，绝不过曝）
    col = softHighlightRolloff(col);

    // 5. 底部后台进度翡翠导光丝（透过每根柱面玻璃柔和竖向聚焦折射，无生硬锯齿切边！）
    float barY = 1.0 - uv.y;
    float progMask = smoothstep(u.taskProgress + 0.008, u.taskProgress - 0.008, uv.x);
    if (barY < 0.036 && progMask > 0.001) {
        float reedFocus = 0.42 + 0.58 * pow(nz, 1.8);
        float coreLine = exp(-barY * 260.0) * reedFocus;
        float reedCaustic = exp(-barY * 85.0) * (0.35 + 0.65 * reedFocus);
        col = mix(col, float3(0.18, 0.84, 0.62), clamp(coreLine * 0.88 * progMask, 0.0, 0.90));
        col += float3(0.08, 0.64, 0.46) * (reedCaustic * 0.26 * progMask);
    }

    col += float3(0.94, 0.96, 0.98) * loupeRim * 0.65;

    // 柱心高通透 (~0.24..0.34) 让底层实时模糊桌面色彩透出，棱槽与高光丝增浓立起玻璃质感
    float reedCenterAlpha = mix(0.42, 0.26, u.dayFactor);
    float reedEdgeAlpha = mix(0.84, 0.70, u.dayFactor);
    float physicalGlassAlpha = mix(reedCenterAlpha, reedEdgeAlpha, clamp(seamCrevice * 0.78 + (1.0 - nz) * 0.42 + crispSpec * 0.65, 0.0, 1.0));

    float alpha = mix(0.04, physicalGlassAlpha, loupeMask);
    alpha = max(alpha, loupeRim * 0.76);

    return float4(clamp(col, 0.0, 1.0), clamp(alpha, 0.0, 0.92));
}

// MARK: - Theme 3: Rime 级透明光学冰霜与晶莹水珠（真透视凝雾 + 真实羽状蕨叶霜晶 + 3x3 蜂窝晶簇光学水珠）

// 评估单支有机羽状冰晶蕨叶（严格复刻 Rime 玻璃霜花：天然不等长羽针 + 冰晶薄雾光晕，绝非死板矢量鱼骨！）
// 返回: x=冰晶主干与羽针, y=伴生霜雾薄冰底晕
static float2 frostFernBranch(float2 pos, float2 origin, float angle, float maxLen, float growth, float seed) {
    float2 rel = pos - origin;
    float c = cos(-angle);
    float s = sin(-angle);
    float2 lp = float2(rel.x * c - rel.y * s, rel.x * s + rel.y * c);

    float activeLen = maxLen * smoothstep(0.06, 0.86, growth);
    if (lp.x < -0.015 || lp.x > activeLen + 0.05) return float2(0.0);

    float t = clamp(lp.x / max(0.001, activeLen), 0.0, 1.0);
    float y = lp.y - sin(t * 2.3 + seed) * 0.008 * maxLen;
    float ay = abs(y);

    // 1. 挺拔主干
    float stemWidth = mix(0.0022, 0.0005, t);
    float stem = (1.0 - smoothstep(stemWidth * 0.30, stemWidth * 1.55, ay))
        * smoothstep(-0.004, 0.014, lp.x)
        * (1.0 - smoothstep(activeLen * 0.86, activeLen, lp.x));

    // 2. 参差错落的自然羽状冰针（每根针长度与明暗由高频噪声自然起伏，不再整齐像尺子画的！）
    float organicLenVar = 0.58 + 0.62 * noise2D(float2(lp.x * 26.0 + seed * 7.1, (y >= 0.0 ? 2.3 : 9.7)));
    float featherReach = maxLen * 0.38 * sin(pow(t, 0.68) * 3.1415926) * organicLenVar * smoothstep(0.24, 0.94, growth);
    float feathers = 0.0;
    float iceHaze = 0.0;

    if (featherReach > 0.002 && ay < featherReach + 0.024) {
        float diagAlong = lp.x - ay * 0.82;
        float spacing = 0.019;
        float needleID = floor(diagAlong / spacing);
        float rndNeedle = hash21(float2(needleID + seed * 13.7, y >= 0.0 ? 1.0 : 4.0));
        float needleReach = featherReach * mix(0.48, 1.18, rndNeedle);

        float needlePhase = abs(fract(diagAlong / spacing) - 0.5) * spacing;
        float tipT = clamp(ay / max(0.001, needleReach), 0.0, 1.0);
        float needleW = mix(0.0015, 0.0004, tipT);
        float needle = (1.0 - smoothstep(needleW * 0.28, needleW * 1.65, needlePhase))
            * smoothstep(0.0012, 0.0055, ay)
            * (1.0 - smoothstep(0.70, 1.0, tipT))
            * mix(0.45, 1.0, rndNeedle);

        // 细密次级冰绒微晶
        float subDiag = ay - fract(diagAlong / spacing) * spacing * 0.45;
        float subNeedle = (1.0 - smoothstep(0.00035, 0.0017, abs(fract(subDiag / 0.0085) - 0.5) * 0.0085))
            * (1.0 - smoothstep(0.45, 0.95, tipT))
            * 0.45;

        feathers = clamp(needle + subNeedle * 0.58, 0.0, 1.0);
        // 羽针根部与枝桠间自然铺开的冰晶薄霜微晕（让霜花融于玻璃而非悬空线条！）
        iceHaze = exp(-pow(ay / max(0.01, featherReach * 0.72), 2.0))
            * (1.0 - smoothstep(0.78, 1.0, t))
            * smoothstep(0.28, 0.92, growth)
            * (0.45 + 0.55 * noise2D(pos * 24.0 + seed));
    }

    return float2(clamp(stem * 0.92 + feathers * 0.72, 0.0, 1.0), iceHaze);
}

// 评估窗角及边缘交织盛开的 Rime 羽状冰霜（仅在冷雾/夜间/寒暮自然凝结，暖昼保持清透无僵硬白枝）
static float3 evaluateRimeFrost(float2 uv, float aspect, float growth) {
    float2 p = float2(uv.x * aspect, uv.y);

    // 17 支错落交叠的边缘与角落霜晶丛（形成 Rime 同款致密精致的冰花边框）
    const int N_FERNS = 17;
    float4 ferns[N_FERNS] = {
        float4(0.00, 0.00, 0.68, 0.44),
        float4(0.14, 0.00, 1.16, 0.38),
        float4(0.00, 0.14, 0.34, 0.35),
        float4(0.32, 0.00, 1.44, 0.30),
        float4(0.04, 0.04, 0.94, 0.28),
        float4(aspect, 0.00, 2.46, 0.48),
        float4(aspect - 0.18, 0.00, 1.96, 0.40),
        float4(aspect, 0.16, 2.76, 0.38),
        float4(aspect, 0.38, 2.94, 0.30),
        float4(aspect - 0.06, 0.04, 2.18, 0.32),
        float4(aspect - 0.36, 0.00, 1.72, 0.26),
        float4(0.00, 1.00, -0.56, 0.38),
        float4(0.18, 1.00, -1.06, 0.30),
        float4(0.00, 0.80, -0.26, 0.26),
        float4(aspect, 1.00, -2.54, 0.40),
        float4(aspect - 0.22, 1.00, -2.04, 0.30),
        float4(aspect, 0.78, -2.84, 0.28)
    };

    float crystalAcc = 0.0;
    float hazeAcc = 0.0;
    for (int i = 0; i < N_FERNS; i++) {
        float2 br = frostFernBranch(p, ferns[i].xy, ferns[i].z, ferns[i].w, growth, float(i) * 1.37);
        crystalAcc = max(crystalAcc, br.x);
        hazeAcc = max(hazeAcc, br.y);
    }

    // 上中偏左一朵淡雅六瓣辐射霜晶星（复刻 Rime 窗面悬浮冰星）
    float2 starOrigin = float2(aspect * 0.35, 0.24);
    if (length(p - starOrigin) < 0.14) {
        for (int k = 0; k < 6; k++) {
            float a = 0.28 + float(k) * 1.04719755;
            float2 sbr = frostFernBranch(p, starOrigin, a, 0.095, growth * 0.85, 21.0 + float(k) * 1.9);
            crystalAcc = max(crystalAcc, sbr.x * 0.55);
            hazeAcc = max(hazeAcc, sbr.y * 0.42);
        }
    }

    float crystalSpark = pow(noise2D(p * 125.0), 10.0) * smoothstep(0.35, 0.92, growth) * (crystalAcc + hazeAcc * 0.4);
    return float3(crystalAcc, hazeAcc, crystalSpark);
}

// Round 2 物理表面张力水珠 SDF（高表面张力光滑圆润水滴 + 柔和重力垂腹 + 邻珠 Metaball C∞ 融合，零锯齿多边形石块感！）
struct LiquidSDFHit {
    float sdf;          // 世界空间有符号距离 (<0 在水珠内部，>=0 在玻璃表面)
    float effRadius;    // 局部等效水珠半径（用于归一化半球曲率）
};

static float singleSmoothTeardropSDF(float2 relWorld, float radWorld, float stretchY, float seed) {
    float2 p = relWorld / max(0.0004, radWorld);
    p.y /= max(1.0, stretchY);
    // 高表面张力液体轮廓：仅保留极柔顺的物理重力垂腹（上微收、下圆润饱满）与微乎其微的椭圆张力偏心，绝不做多瓣凹凸多边形！
    float upperTaper = 1.0 - clamp(-p.y, 0.0, 1.1) * (0.09 + 0.14 * (stretchY - 1.0));
    float lowerBelly = 1.0 + clamp(p.y, 0.0, 1.1) * 0.10;
    p.x /= max(0.72, upperTaper * lowerBelly);
    // 仅一阶极轻微倾角偏摆（保持 C∞ 光滑凸曲线）
    p.x += sin(p.y * 1.6 + seed) * 0.028;
    return (length(p) - 1.0) * radWorld;
}

// C∞ 处处连续融合两个液滴 SDF 与等效曲率半径（无任何条件分支跳变，彻底根除半月裁切与包围盒梯度毛刺！）
static LiquidSDFHit combineLiquidHits(LiquidSDFHit a, LiquidSDFHit b, float k) {
    float kk = max(1e-5, k);
    float h = clamp(0.5 + 0.5 * (b.sdf - a.sdf) / kk, 0.0, 1.0);
    LiquidSDFHit out;
    out.sdf = mix(b.sdf, a.sdf, h) - kk * h * (1.0 - h);
    out.effRadius = mix(b.effRadius, a.effRadius, h);
    return out;
}

// 在晶格固定中心处求值水珠簇密度（严禁使用随逐像素 uv 变化的 density 做阈值比较，从数学根源上 100% 杜绝等值线把水珠切成半月！）
static float evaluateCellBeadPresence(
    float2 cellCenterUV,
    float2 cursorPos,
    float aspect,
    texture2d<float, access::sample> fogTex
) {
    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 cUV = clamp(cellCenterUV, 0.001, 0.999);
    float4 st = fogTex.sample(linSampler, cUV);
    float cluster = smoothstep(0.24, 0.72, fbm(cUV * float2(4.4, 3.2) + float2(2.3, 6.1)));
    float2 dCur = (cUV - cursorPos) * float2(aspect, 1.0);
    float hover = exp(-dot(dCur, dCur) * 44.0);
    float melt = clamp(st.g + hover * 0.65, 0.0, 1.0);
    float pres = clamp(cluster * 0.78 + melt * 0.92 + st.a * 0.55, 0.0, 1.0);
    pres *= (1.0 - smoothstep(0.62, 0.98, st.b) * 0.68);
    return pres;
}

static LiquidSDFHit sampleMetaballSDFLayer(
    float2 uv,
    float2 cursorPos,
    float aspect,
    float gridScale,
    float densityScale,
    float seedOffset,
    float minR,
    float maxR,
    float mergeK,
    texture2d<float, access::sample> fogTex
) {
    float2 st = uv * float2(aspect, 1.0) * gridScale;
    float2 baseCell = floor(st);
    float2 fracPos = fract(st);

    LiquidSDFHit res;
    res.sdf = 0.25;
    res.effRadius = ((minR + maxR) * 0.5) / gridScale;

    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            float2 offset = float2(float(dx), float(dy));
            float2 cell = baseCell + offset;
            float2 rnd = hash22(cell + seedOffset);
            float2 rnd2 = hash22(cell + seedOffset + float2(37.1, 91.7));
            float2 localCenter = 0.5 + (rnd2 - 0.5) * 0.58;

            // 关键：仅用该晶格固定水珠中心坐标求 density，整颗水珠内所有像素看到完全一致的存在性与半径！
            float2 dropCenterUV = (cell + localCenter) / (float2(aspect, 1.0) * gridScale);
            float cellPres = evaluateCellBeadPresence(dropCenterUV, cursorPos, aspect, fogTex);
            float cellDensity = clamp(cellPres * densityScale, 0.0, 0.95);
            if (rnd.x < (1.0 - cellDensity)) continue;

            float2 center = offset + localCenter;
            float2 dCell = fracPos - center;

            float sizeT = rnd.y * rnd.y * 0.58 + rnd.y * 0.42;
            float radCell = mix(minR, maxR, sizeT);
            float radWorld = radCell / gridScale;
            float2 relWorld = dCell / gridScale;

            LiquidSDFHit cand;
            cand.sdf = singleSmoothTeardropSDF(relWorld, radWorld, 1.0 + sizeT * 0.07, rnd.x * 20.0);
            cand.effRadius = radWorld;
            res = combineLiquidHits(res, cand, mergeK);
        }
    }
    return res;
}

static LiquidSDFHit evaluateLiquidSDF(
    float2 uv,
    float2 cursorPos,
    float aspect,
    texture2d<float, access::sample> fogTex,
    constant PhysicsDroplet* droplets,
    uint dropletCount
) {
    LiquidSDFHit hit;
    hit.sdf = 0.25;
    hit.effRadius = 0.004;

    // 尺度 A：饱满晶莹挂壁中大珠
    hit = sampleMetaballSDFLayer(uv, cursorPos, aspect, 17.0, 0.28, 53.9, 0.11, 0.25, 0.0012, fogTex);

    // 尺度 B：经典 Rime 晶莹小水珠群
    LiquidSDFHit sHit = sampleMetaballSDFLayer(uv, cursorPos, aspect, 35.0, 0.46, 19.4, 0.10, 0.24, 0.0006, fogTex);
    hit = combineLiquidHits(hit, sHit, 0.00065);

    // 尺度 C：细密露珠
    LiquidSDFHit tHit = sampleMetaballSDFLayer(uv, cursorPos, aspect, 76.0, 0.50, 3.7, 0.09, 0.22, 0.00025, fogTex);
    hit = combineLiquidHits(hit, tHit, 0.00035);

    // 物理重力滑落大水珠 & 瑞利-普拉托断裂子水珠链
    uint dCount = min(dropletCount, 96u);
    for (uint i = 0; i < dCount; i++) {
        PhysicsDroplet drop = droplets[i];
        float2 rel = (uv - drop.position) * float2(aspect, 1.0);
        float maxExt = drop.radius * drop.stretch * 3.2;
        if (abs(rel.x) <= maxExt && abs(rel.y) <= maxExt) {
            LiquidSDFHit dynHit;
            dynHit.sdf = singleSmoothTeardropSDF(rel, drop.radius, drop.stretch, drop.wobblePhase);
            dynHit.effRadius = drop.radius;
            hit = combineLiquidHits(hit, dynHit, 0.0014);
        }

        if (i < 10u && drop.stickTimer <= 0.0 && drop.velocity.y > 0.018) {
            float trailLen = min(0.15, drop.velocity.y * 1.7);
            float dyUp = drop.position.y - uv.y;
            if (dyUp > drop.radius * 1.1 && dyUp < trailLen + drop.radius && abs(rel.x) < drop.radius * 1.6) {
                float cellIdx = floor(dyUp / 0.015);
                float rndB = hash21(float2(cellIdx, float(i) * 7.3));
                if (rndB > 0.44) {
                    float centerUp = (cellIdx + 0.5) * 0.015;
                    float lateralJit = (rndB - 0.65) * drop.radius * 0.36;
                    float subR = drop.radius * mix(0.18, 0.32, rndB) * clamp(1.0 - dyUp / trailLen * 0.55, 0.25, 1.0);
                    float2 subRel = float2(rel.x - lateralJit, uv.y - (drop.position.y - centerUp));
                    LiquidSDFHit subHit;
                    subHit.sdf = singleSmoothTeardropSDF(subRel, subR, 1.05, cellIdx);
                    subHit.effRadius = subR;
                    hit = combineLiquidHits(hit, subHit, 0.00045);
                }
            }
        }
    }

    return hit;
}

fragment float4 rainFogFragment(
    VertexOut in [[stage_in]],
    constant ShieldUniforms& u [[buffer(0)]],
    constant PhysicsDroplet* droplets [[buffer(1)]],
    constant PhysicsSnowflake* snowflakes [[buffer(2)]],
    texture2d<float, access::sample> fogTex [[texture(0)]],
    texture2d<float, access::sample> backdropTex [[texture(1)]]
) {
    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    constexpr sampler mipSampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    float2 uv = in.uv;
    float aspect = u.resolution.x / max(1.0, u.resolution.y);

    // 1. 采样水雾/融霜态缓冲（有机软化边界）
    float organicEdgeNoise = fbm(uv * float2(9.5, 6.8) + float2(1.4, 3.2)) - 0.5;
    float2 softUV = clamp(uv + float2(organicEdgeNoise, fbm(uv * float2(8.2, 7.1) + 7.5) - 0.5) * 0.018, 0.001, 0.999);
    float4 state = fogTex.sample(linSampler, softUV);
    float fog = state.r;
    float userWipe = state.b;

    // 悬停温热微融
    float2 dCur = (uv - u.cursorPos) * float2(aspect, 1.0);
    float curDist = length(dCur);
    float hoverWarmth = exp(-curDist * curDist * 44.0);
    float effectiveFrostFog = clamp(fog - hoverWarmth * 0.48, 0.0, 1.0);

    // 2. 通透清冷哈气凝雾层（直接透出底层实时模糊桌面窗口色彩，绝不覆盖脏色贴图）
    float vaporCloud = fbm(uv * float2(5.2, 3.6) + float2(u.time * 0.004, -u.time * 0.002));
    float breathMicroDew = noise2D(uv * u.resolution * 0.40) * 0.5 + noise2D(uv * u.resolution * 0.16) * 0.5;

    float3 dayMist = mix(float3(0.76, 0.82, 0.89), float3(0.82, 0.70, 0.60), u.goldenFactor * 0.62);
    float3 nightMist = float3(0.12, 0.18, 0.30);
    float3 mistCol = mix(nightMist, dayMist, u.dayFactor);
    mistCol *= mix(0.96, 1.04, vaporCloud * 0.68 + breathMicroDew * 0.32);

    float mistPresence = smoothstep(0.06, 0.92, fog);
    float baseMistAlpha = mix(0.38, 0.28, u.dayFactor) + (vaporCloud - 0.5) * 0.06 + (breathMicroDew - 0.5) * 0.022;
    float alpha = clamp(baseMistAlpha * mistPresence, 0.0, 0.62);
    alpha *= (1.0 - smoothstep(0.08, 0.88, userWipe) * 0.96);
    float3 col = mistCol;

    // 3. Rime 级有机羽状冰霜（冷夜/晨暮在边角交织盛开；温暖午后自动隐退）
    float frostVisibility = smoothstep(0.24, 0.68, u.snowFactor);
    float frostGrowth = effectiveFrostFog * frostVisibility;
    if (frostGrowth > 0.12) {
        float3 frostData = evaluateRimeFrost(uv, aspect, frostGrowth);
        float3 frostTint = mix(float3(0.76, 0.86, 0.98), float3(0.95, 0.98, 1.0), u.dayFactor * 0.55);
        float frostA = clamp((frostData.x * 0.58 + frostData.y * 0.24 + frostData.z * 0.55) * frostVisibility, 0.0, 0.76);
        if (frostA > 0.002) {
            float nextA = frostA + alpha * (1.0 - frostA);
            if (nextA > 0.001) {
                col = (frostTint * frostA + col * alpha * (1.0 - frostA)) / nextA;
                alpha = nextA;
            }
        }
    }

    // 4. 高表面张力光滑液滴 SDF + 晶格中心一致性密度（零半月切割！零顶部死黑圈！100% 透明水体透出底层实时色彩！）
    float3 lightDir = normalize(float3(-0.50 + (u.lightPos.x - 0.5) * 0.25, -0.64, 0.58));
    float3 V = float3(0.0, 0.0, 1.0);
    float3 H = normalize(lightDir + V);
    float3 skyHighlight = mix(float3(0.80, 0.90, 1.0), mix(float3(0.97, 0.99, 1.0), u.sunColor.rgb, u.goldenFactor * 0.45), u.dayFactor);
    float3 darkMeniscus = mix(float3(0.02, 0.05, 0.11), mix(float3(0.09, 0.15, 0.24), float3(0.18, 0.13, 0.12), u.goldenFactor * 0.55), u.dayFactor);
    float2 sDir = normalize(float2(0.54, 0.78));

    LiquidSDFHit hitC = evaluateLiquidSDF(uv, u.cursorPos, aspect, fogTex, droplets, u.dropletCount);
    float rad = max(0.0008, hitC.effRadius);
    float pixelSize = 1.0 / max(400.0, u.resolution.y);

    // 2D SDF 单位梯度方向（指向水珠外法线水平投影，模长恒 ≈ 1，绝无边缘奇点爆炸！）
    if (hitC.sdf < rad * 0.42) {
        float eps = pixelSize * 0.85;
        float sdfX = evaluateLiquidSDF(uv + float2(eps / aspect, 0.0), u.cursorPos, aspect, fogTex, droplets, u.dropletCount).sdf;
        float sdfY = evaluateLiquidSDF(uv + float2(0.0, eps), u.cursorPos, aspect, fogTex, droplets, u.dropletCount).sdf;
        float2 grad2D = float2(sdfX - hitC.sdf, sdfY - hitC.sdf) / eps;
        float gradLen = length(grad2D);
        float2 outDir = (gradLen > 1e-4) ? (grad2D / gradLen) : float2(0.0, 1.0);

        // A. 水珠紧贴右下外缘的细微接触影 + 透射聚焦亮斑（严格按水珠自身尺寸比例收敛，绝无孤立黑指甲影！）
        if (hitC.sdf >= 0.0) {
            float sizeWeight = smoothstep(0.0012, 0.0055, rad);
            float dNorm = hitC.sdf / rad;
            float shadowSide = smoothstep(-0.10, 0.85, dot(outDir, sDir));
            float contactShadow = exp(-dNorm * 13.0) * shadowSide * 0.30 * sizeWeight;
            float outCaustic = exp(-pow((dNorm - 0.11) / 0.13, 2.0)) * smoothstep(0.28, 0.95, dot(outDir, sDir)) * 0.22 * sizeWeight;

            if (contactShadow > 0.002) {
                float nextA = contactShadow + alpha * (1.0 - contactShadow);
                if (nextA > 0.001) {
                    col = (darkMeniscus * contactShadow + col * alpha * (1.0 - contactShadow)) / nextA;
                    alpha = nextA;
                }
            }
            col = min(float3(1.0), col + skyHighlight * outCaustic);
            alpha = max(alpha, outCaustic * 0.36);
        } else {
            // B. 水珠内部 (sdf < 0)：解析凸半球曲率 + 非对称重力接触角（上缘浅薄消融、下腹饱满深邃！）
            float edgeAA = smoothstep(0.0, pixelSize * 1.15, -hitC.sdf);
            float rNorm = clamp(1.0 + hitC.sdf / rad, 0.0, 1.0); // 0 = 珠心，1 = 边缘
            float z = sqrt(max(0.001, 1.0 - rNorm * rNorm));
            // 重力使下腹法线更陡峭，上缘更平缓柔和
            float gravitySteep = mix(0.55, 1.05, smoothstep(-0.7, 0.7, outDir.y));
            float3 N = normalize(float3(outDir * rNorm * gravitySteep, z * 0.72));

            // 1. 水珠核心真正清澈透明（彻底消融自身下方的白雾，直接透出底层实时绿色/橙色/深色窗口原色！）
            float coreClear = (1.0 - smoothstep(0.18, 0.86, rNorm)) * edgeAA;
            alpha = mix(alpha, min(alpha, 0.08), coreClear * 0.88);

            // 2. 极轻柔的 16% 天际微缩透镜光泽（仅赋予水体通透环境感，绝不把深棕壁纸糊在亮白窗口上变脏！）
            float2 refrUV = clamp(uv - N.xy * 0.16, 0.002, 0.998);
            float3 subtleEnv = backdropTex.sample(mipSampler, refrUV, level(1.5)).rgb * mix(0.45, 0.95, u.dayFactor);
            float envTintA = 0.14 * coreClear;
            if (envTintA > 0.002) {
                float nextA = envTintA + alpha * (1.0 - envTintA);
                if (nextA > 0.001) {
                    col = (subtleEnv * envTintA + col * alpha * (1.0 - envTintA)) / nextA;
                    alpha = nextA;
                }
            }

            // 3. 非对称重力半月折射暗边：
            // 顶部上缘 (dot(outDir, sDir) < 0) 接触角极浅，暗边仅 ~0.14 柔和融进湿玻璃（彻底消灭 360° 肥皂泡黑圈！）；
            // 侧下腹 (dot(outDir, sDir) > 0) 陡峭全内反射，呈现刀锋般晶澈深邃的液态半月弯边！
            float lowerAlign = smoothstep(-0.55, 0.85, dot(outDir, sDir));
            float meniscusRim = smoothstep(0.72, 0.95, rNorm) * mix(0.16, 0.96, lowerAlign);
            float upperInnerShade = smoothstep(0.25, 0.85, rNorm) * smoothstep(0.20, -0.80, outDir.y) * 0.22;
            float darkA = clamp((meniscusRim * 0.82 + upperInnerShade) * edgeAA, 0.0, 0.88);

            // 4. 弧形窗光高光叶（左上圆润曲面天光反光）+ 下腹明亮内焦散新月 + 针尖纯白镜面闪点
            float2 pEst = outDir * rNorm;
            float2 lobePos = float2(-0.27, -0.28);
            // 沿球面弧线微微弯曲的窗光反射叶
            float2 dLobe = pEst - lobePos;
            float curvedWindowLobe = exp(-(dLobe.x * dLobe.x * 5.6 + dLobe.y * dLobe.y * 6.4 - dLobe.x * dLobe.y * 3.2)) * 0.72;

            float innerCaustic = smoothstep(0.38, 0.80, rNorm)
                * (1.0 - smoothstep(0.80, 0.94, rNorm))
                * smoothstep(-0.05, 0.88, dot(outDir, sDir))
                * 0.82;

            float pinpoint = pow(max(0.0, dot(N, H)), 175.0) * 1.22;
            float subGlint = pow(max(0.0, dot(N, normalize(float3(0.40, 0.54, 0.74) + V))), 82.0) * 0.34;
            float brightA = clamp((curvedWindowLobe * 0.58 + innerCaustic * 0.66 + pinpoint * 0.96 + subGlint * 0.45) * edgeAA, 0.0, 0.96);

            if (darkA > 0.002) {
                float nextA = darkA + alpha * (1.0 - darkA);
                if (nextA > 0.001) {
                    col = (darkMeniscus * darkA + col * alpha * (1.0 - darkA)) / nextA;
                    alpha = nextA;
                }
            }
            if (brightA > 0.002) {
                float3 brightCol = mix(skyHighlight, float3(1.0, 1.0, 1.0), clamp(pinpoint * 0.88 + curvedWindowLobe * 0.40, 0.0, 1.0));
                float nextA = brightA + alpha * (1.0 - brightA);
                if (nextA > 0.001) {
                    col = (brightCol * brightA + col * alpha * (1.0 - brightA)) / nextA;
                    alpha = nextA;
                }
            }
        }
    }

    // 5. 柔和景深散景飘雪（夜间/寒暮自然浮现）
    if (u.snowFactor > 0.03) {
        uint sCount = min(u.snowCount, 64u);
        float3 snowAccum = float3(0.0);
        float snowAlpha = 0.0;
        for (uint i = 0; i < sCount; i++) {
            PhysicsSnowflake s = snowflakes[i];
            float2 d = (uv - s.position) * float2(aspect, 1.0);
            float dist = length(d);
            float r = s.size * (1.2 + (1.0 - s.depth) * 1.4);
            if (dist < r * 2.4) {
                float softDisc = 1.0 - smoothstep(r * 0.15, r * 1.35, dist);
                float bokehHalo = exp(-pow(dist / max(0.001, r * 1.05), 2.0)) * 0.42;
                float twinkle = 0.82 + 0.18 * sin(u.time * 2.2 + s.phase * 2.0);
                float weight = (softDisc * 0.52 + bokehHalo) * u.snowFactor * (0.22 + 0.55 * s.depth) * twinkle;
                snowAccum += float3(0.90, 0.95, 1.0) * weight;
                snowAlpha = max(snowAlpha, weight * 0.48);
            }
        }
        if (snowAlpha > 0.002) {
            float nextA = snowAlpha + alpha * (1.0 - snowAlpha);
            if (nextA > 0.001) {
                col = (min(float3(1.0), snowAccum / max(0.05, snowAlpha)) * snowAlpha + col * alpha * (1.0 - snowAlpha)) / nextA;
                alpha = nextA;
            }
        }
    }

    return float4(clamp(col, 0.0, 1.0), clamp(alpha, 0.0, 0.96));
}
"""#
}

// MARK: - Metal 渲染协调器（60/120fps MTKViewDelegate + Compute/Fragment 管线）

public final class MetalPrivacyShieldRenderer: NSObject, MTKViewDelegate {
    public let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let sheerPipeline: MTLRenderPipelineState
    private let flutedPipeline: MTLRenderPipelineState
    private let rainPipeline: MTLRenderPipelineState
    private let fogComputePipeline: MTLComputePipelineState

    private let dropletBuffer: MTLBuffer
    private let snowBuffer: MTLBuffer
    private var fogTexA: MTLTexture
    private var fogTexB: MTLTexture
    private var backdropTex: MTLTexture

    public let physicsWorld = PrivacyShieldPhysicsWorld(dropletCount: 96, snowCount: 64)

    // 动态交互状态
    public var activeTheme: PrivacyShieldTheme = .sheerSilk
    public var solarSlot: SolarSlot = .auto
    public var peekFraction: Float = 0
    public var cursorPos: SIMD2<Float> = SIMD2<Float>(0.42, 0.45)
    public var loupePos: SIMD2<Float> = SIMD2<Float>(0.5, 0.5)
    public var loupeActive: Bool = false
    public var taskProgress: Float = 0.72
    public var reduceMotion: Bool = false

    // 擦雾刷交互状态
    private var pendingWipeActive = false
    private var prevWipePos = SIMD2<Float>(0.5, 0.5)
    private var currWipePos = SIMD2<Float>(0.5, 0.5)
    private var pendingClearAllFog = false

    private var lastFrameTimestamp: CFTimeInterval = CACurrentMediaTime()
    private var elapsedTime: Float = 0
    private var drawableSize: SIMD2<Float> = SIMD2<Float>(1440, 900)

    /// 供单测与运行期验证：编译全部 3 套渲染管线 + 1 套计算内核。
    public init?(device: MTLDevice, pixelFormat: MTLPixelFormat = .bgra8Unorm) {
        self.device = device
        guard let queue = device.makeCommandQueue() else { return nil }
        self.commandQueue = queue

        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: MetalPrivacyShieldShaders.source, options: nil)
        } catch {
            NSLog("Cicada MetalPrivacyShield shader compile failed: %@", String(describing: error))
            return nil
        }

        guard let vs = library.makeFunction(name: "fullscreenVertex"),
              let sheerFS = library.makeFunction(name: "sheerSilkFragment"),
              let flutedFS = library.makeFunction(name: "flutedGlassFragment"),
              let rainFS = library.makeFunction(name: "rainFogFragment"),
              let fogKernel = library.makeFunction(name: "fogStepKernel")
        else {
            return nil
        }

        func makeRenderPipeline(fragment: MTLFunction) -> MTLRenderPipelineState? {
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vs
            desc.fragmentFunction = fragment
            desc.colorAttachments[0].pixelFormat = pixelFormat
            desc.colorAttachments[0].isBlendingEnabled = true
            desc.colorAttachments[0].rgbBlendOperation = .add
            desc.colorAttachments[0].alphaBlendOperation = .add
            desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
            desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            desc.colorAttachments[0].sourceAlphaBlendFactor = .one
            desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try? device.makeRenderPipelineState(descriptor: desc)
        }

        guard let sheer = makeRenderPipeline(fragment: sheerFS),
              let fluted = makeRenderPipeline(fragment: flutedFS),
              let rain = makeRenderPipeline(fragment: rainFS),
              let compute = try? device.makeComputePipelineState(function: fogKernel)
        else {
            return nil
        }

        self.sheerPipeline = sheer
        self.flutedPipeline = fluted
        self.rainPipeline = rain
        self.fogComputePipeline = compute

        guard let dBuf = device.makeBuffer(
                length: MemoryLayout<PhysicsDroplet>.stride * max(1, physicsWorld.droplets.count),
                options: .storageModeShared
            ),
            let sBuf = device.makeBuffer(
                length: MemoryLayout<PhysicsSnowflake>.stride * max(1, physicsWorld.snowflakes.count),
                options: .storageModeShared
            )
        else {
            return nil
        }
        self.dropletBuffer = dBuf
        self.snowBuffer = sBuf

        // 双缓冲 GPU 水雾与湿痕贴图（1024×640 RGBA16F：R=fog, G=rainTrail, B=userWipe）
        let fogDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: 1024,
            height: 640,
            mipmapped: false
        )
        fogDesc.usage = [.shaderRead, .shaderWrite]
        fogDesc.storageMode = .private
        guard let tA = device.makeTexture(descriptor: fogDesc),
              let tB = device.makeTexture(descriptor: fogDesc)
        else {
            return nil
        }
        self.fogTexA = tA
        self.fogTexB = tB
        guard let fallbackBackdrop = Self.makeFallbackBackdropTexture(device: device, queue: queue) else {
            return nil
        }
        self.backdropTex = fallbackBackdrop
        self.pendingClearAllFog = true

        super.init()
    }

    /// 零权限异步加载当前 macOS 桌面壁纸缩略纹理（含 Mipmap），供水珠球面透镜与长虹柱面棱镜折射真实高对比细节。
    public func loadSystemDesktopBackdropAsync() {
        let dev = device
        let queue = commandQueue
        let screenURL = NSScreen.main.flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }
            ?? NSScreen.screens.first.flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }
        guard let url = screenURL else { return }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 1024,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ]
            guard let cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return }
            let w = max(16, cgImg.width)
            let h = max(16, cgImg.height)
            var pixels = [UInt8](repeating: 0, count: w * h * 4)
            let cs = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            guard let ctx = CGContext(
                data: &pixels,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: cs,
                bitmapInfo: bitmapInfo
            ) else { return }
            ctx.draw(cgImg, in: CGRect(x: 0, y: 0, width: w, height: h))

            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: w,
                height: h,
                mipmapped: true
            )
            desc.usage = [.shaderRead]
            guard let tex = dev.makeTexture(descriptor: desc) else { return }
            pixels.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: base, bytesPerRow: w * 4)
                }
            }
            if let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
                blit.generateMipmaps(for: tex)
                blit.endEncoding()
                cb.commit()
                cb.waitUntilCompleted()
            }
            DispatchQueue.main.async {
                self?.backdropTex = tex
            }
        }
    }

    private static func makeFallbackBackdropTexture(device: MTLDevice, queue: MTLCommandQueue) -> MTLTexture? {
        let w = 128
        let h = 72
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0 ..< h {
            let fy = Float(y) / Float(max(1, h - 1))
            for x in 0 ..< w {
                let fx = Float(x) / Float(max(1, w - 1))
                // 自然高对比天际线 + 山脊暗影 + 暖霞微光（确保无壁纸或单测环境下水珠折射依然拥有清晰天地反差）
                let ridge = 0.46 + 0.09 * sin(fx * 7.5 + 0.6) + 0.04 * cos(fx * 17.0)
                let isGround = fy > ridge
                var r: Float
                var g: Float
                var b: Float
                if !isGround {
                    let skyT = min(1, fy / max(0.1, ridge))
                    r = 0.24 + 0.56 * skyT + 0.18 * exp(-pow((fx - 0.72) * 3.0, 2))
                    g = 0.38 + 0.44 * skyT
                    b = 0.62 + 0.24 * skyT
                } else {
                    let gT = min(1, (fy - ridge) / max(0.1, 1.0 - ridge))
                    r = 0.10 * (1.0 - gT * 0.5)
                    g = 0.16 * (1.0 - gT * 0.5)
                    b = 0.22 * (1.0 - gT * 0.4)
                }
                let idx = (y * w + x) * 4
                pixels[idx + 0] = UInt8(max(0, min(255, Int(b * 255))))
                pixels[idx + 1] = UInt8(max(0, min(255, Int(g * 255))))
                pixels[idx + 2] = UInt8(max(0, min(255, Int(r * 255))))
                pixels[idx + 3] = 255
            }
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: w,
            height: h,
            mipmapped: true
        )
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        pixels.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: base, bytesPerRow: w * 4)
            }
        }
        if let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: tex)
            blit.endEncoding()
            cb.commit()
        }
        return tex
    }

    public func stampWipe(from prev: SIMD2<Float>, to curr: SIMD2<Float>) {
        prevWipePos = prev
        currWipePos = curr
        pendingWipeActive = true
    }

    public func triggerFullRecondense() {
        pendingClearAllFog = true
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        drawableSize = SIMD2<Float>(Float(max(2, size.width)), Float(max(2, size.height)))
    }

    public func draw(in view: MTKView) {
        let currentSize = view.drawableSize
        if currentSize.width >= 2 && currentSize.height >= 2 {
            drawableSize = SIMD2<Float>(Float(currentSize.width), Float(currentSize.height))
        }
        let now = CACurrentMediaTime()
        let dt = Float(min(max(now - lastFrameTimestamp, 0.001), 0.05))
        lastFrameTimestamp = now
        elapsedTime += dt

        guard let cmdBuf = commandQueue.makeCommandBuffer(),
              let rpd = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable
        else { return }

        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        encodeFrame(into: cmdBuf, renderPassDescriptor: rpd, dt: dt)

        cmdBuf.present(drawable)
        cmdBuf.commit()
    }

    /// 供离线曝光/对比度回归单测直接渲染一帧到离屏纹理。
    @discardableResult
    public func renderOffscreen(
        into texture: MTLTexture,
        clearColor: MTLClearColor = MTLClearColor(red: 0.84, green: 0.84, blue: 0.85, alpha: 1.0),
        dt: Float = 1.0 / 60.0
    ) -> Bool {
        drawableSize = SIMD2<Float>(Float(max(2, texture.width)), Float(max(2, texture.height)))
        elapsedTime += dt
        guard let cmdBuf = commandQueue.makeCommandBuffer() else { return false }
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = texture
        rpd.colorAttachments[0].clearColor = clearColor
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        encodeFrame(into: cmdBuf, renderPassDescriptor: rpd, dt: dt)
        cmdBuf.commit()
        cmdBuf.waitUntilCompleted()
        return cmdBuf.status == .completed
    }

    private func encodeFrame(into cmdBuf: MTLCommandBuffer, renderPassDescriptor rpd: MTLRenderPassDescriptor, dt: Float) {
        let atmosphere = CircadianAtmosphere.compute(date: Date(), slotOverride: solarSlot)

        if activeTheme == .rainFog {
            physicsWorld.step(dt: dt, time: elapsedTime, windStrength: reduceMotion ? 0.25 : 1.0)
            physicsWorld.droplets.withUnsafeBytes { bytes in
                if let base = bytes.baseAddress {
                    memcpy(dropletBuffer.contents(), base, bytes.count)
                }
            }
            physicsWorld.snowflakes.withUnsafeBytes { bytes in
                if let base = bytes.baseAddress {
                    memcpy(snowBuffer.contents(), base, bytes.count)
                }
            }

            if let computeEnc = cmdBuf.makeComputeCommandEncoder() {
                computeEnc.setComputePipelineState(fogComputePipeline)
                computeEnc.setTexture(fogTexA, index: 0)
                computeEnc.setTexture(fogTexB, index: 1)

                var fogU = FogStepUniforms(
                    prevWipe: prevWipePos,
                    currWipe: currWipePos,
                    wipeRadius: 0.095,
                    wipeActive: pendingWipeActive ? 1.0 : 0.0,
                    recondenseRate: dt * 0.14,
                    clearAll: pendingClearAllFog ? 1.0 : 0.0,
                    dropletCount: UInt32(physicsWorld.droplets.count),
                    pad0: 0
                )
                computeEnc.setBytes(&fogU, length: MemoryLayout<FogStepUniforms>.stride, index: 0)
                computeEnc.setBuffer(dropletBuffer, offset: 0, index: 1)

                let tgSize = MTLSize(width: 16, height: 16, depth: 1)
                let gridSize = MTLSize(
                    width: (fogTexB.width + tgSize.width - 1) / tgSize.width,
                    height: (fogTexB.height + tgSize.height - 1) / tgSize.height,
                    depth: 1
                )
                computeEnc.dispatchThreadgroups(gridSize, threadsPerThreadgroup: tgSize)
                computeEnc.endEncoding()
                swap(&fogTexA, &fogTexB)
            }
            pendingWipeActive = false
            pendingClearAllFog = false
        }

        if let enc = cmdBuf.makeRenderCommandEncoder(descriptor: rpd) {
            var uniforms = ShieldUniforms(
                resolution: drawableSize,
                time: elapsedTime,
                themeIndex: themeIndex(activeTheme),
                lightPos: atmosphere.lightPos,
                dayFactor: atmosphere.dayFactor,
                goldenFactor: atmosphere.goldenFactor,
                snowFactor: atmosphere.snowFactor,
                peekFraction: peekFraction,
                cursorPos: cursorPos,
                loupePos: loupePos,
                loupeActive: loupeActive ? 1.0 : 0.0,
                taskProgress: taskProgress,
                sunColor: SIMD4<Float>(atmosphere.sunColor, 1),
                ambientColor: SIMD4<Float>(atmosphere.ambientColor, 1),
                flutedTint: SIMD4<Float>(atmosphere.flutedBaseTint, 1),
                dropletCount: UInt32(physicsWorld.droplets.count),
                snowCount: UInt32(physicsWorld.snowflakes.count),
                reduceMotion: reduceMotion ? 1.0 : 0.0,
                pad0: 0
            )

            switch activeTheme {
            case .sheerSilk:
                enc.setRenderPipelineState(sheerPipeline)
                enc.setFragmentBytes(&uniforms, length: MemoryLayout<ShieldUniforms>.stride, index: 0)
            case .flutedGlass:
                enc.setRenderPipelineState(flutedPipeline)
                enc.setFragmentBytes(&uniforms, length: MemoryLayout<ShieldUniforms>.stride, index: 0)
                enc.setFragmentTexture(backdropTex, index: 0)
            case .rainFog:
                enc.setRenderPipelineState(rainPipeline)
                enc.setFragmentBytes(&uniforms, length: MemoryLayout<ShieldUniforms>.stride, index: 0)
                enc.setFragmentBuffer(dropletBuffer, offset: 0, index: 1)
                enc.setFragmentBuffer(snowBuffer, offset: 0, index: 2)
                enc.setFragmentTexture(fogTexA, index: 0)
                enc.setFragmentTexture(backdropTex, index: 1)
            }

            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
    }

    private func themeIndex(_ theme: PrivacyShieldTheme) -> UInt32 {
        switch theme {
        case .sheerSilk: return 0
        case .flutedGlass: return 1
        case .rainFog: return 2
        }
    }
}

// MARK: - SwiftUI 桥接：透明 60/120fps Metal 画布视图

struct MetalPrivacyShieldView: NSViewRepresentable {
    var activeTheme: PrivacyShieldTheme
    var solarSlot: SolarSlot
    var peekFraction: CGFloat
    var cursorPoint: CGPoint
    var loupePoint: CGPoint?
    var taskProgress: Double
    var reduceMotion: Bool
    var wipeSegment: (prev: CGPoint, curr: CGPoint, nonce: Int)?
    var recondenseNonce: Int

    final class Coordinator {
        var renderer: MetalPrivacyShieldRenderer?
        var lastWipeNonce: Int = -1
        var lastRecondenseNonce: Int = 0
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        guard let device = MTLCreateSystemDefaultDevice(),
              let renderer = MetalPrivacyShieldRenderer(device: device, pixelFormat: .bgra8Unorm)
        else {
            // 无 GPU 环境兜底（例如无头 CI 虚拟机）
            let fallback = NSView()
            fallback.wantsLayer = true
            fallback.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.35).cgColor
            return fallback
        }

        let mtkView = MTKView(frame: .zero, device: device)
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        mtkView.wantsLayer = true
        mtkView.layer?.isOpaque = false
        mtkView.preferredFramesPerSecond = 60
        mtkView.enableSetNeedsDisplay = false
        mtkView.isPaused = false
        mtkView.delegate = renderer
        renderer.loadSystemDesktopBackdropAsync()
        context.coordinator.renderer = renderer
        syncRenderer(renderer, coordinator: context.coordinator)
        return mtkView
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let renderer = context.coordinator.renderer else { return }
        syncRenderer(renderer, coordinator: context.coordinator)
    }

    private func syncRenderer(_ renderer: MetalPrivacyShieldRenderer, coordinator: Coordinator) {
        renderer.activeTheme = activeTheme
        renderer.solarSlot = solarSlot
        renderer.peekFraction = Float(peekFraction)
        renderer.cursorPos = SIMD2<Float>(Float(cursorPoint.x), Float(cursorPoint.y))
        if let loupe = loupePoint {
            renderer.loupePos = SIMD2<Float>(Float(loupe.x), Float(loupe.y))
            renderer.loupeActive = true
        } else {
            renderer.loupeActive = false
        }
        renderer.taskProgress = Float(max(0, min(1, taskProgress)))
        renderer.reduceMotion = reduceMotion

        if let seg = wipeSegment, seg.nonce != coordinator.lastWipeNonce {
            coordinator.lastWipeNonce = seg.nonce
            renderer.stampWipe(
                from: SIMD2<Float>(Float(seg.prev.x), Float(seg.prev.y)),
                to: SIMD2<Float>(Float(seg.curr.x), Float(seg.curr.y))
            )
        }
        if recondenseNonce != coordinator.lastRecondenseNonce {
            coordinator.lastRecondenseNonce = recondenseNonce
            renderer.triggerFullRecondense()
        }
    }
}
