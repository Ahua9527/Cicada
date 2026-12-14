import AppKit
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

    public init(dropletCount: Int = 88, snowCount: Int = 64) {
        droplets.reserveCapacity(dropletCount)
        for i in 0 ..< dropletCount {
            let isBigRunner = i < 24
            let r = isBigRunner ? nextRange(0.0085, 0.0155) : nextRange(0.0032, 0.0078)
            droplets.append(
                PhysicsDroplet(
                    position: SIMD2<Float>(nextRange(0.03, 0.97), nextRange(0.02, 0.98)),
                    velocity: SIMD2<Float>(0, isBigRunner ? nextRange(0.03, 0.09) : 0),
                    radius: r,
                    stretch: 1.0,
                    stickTimer: isBigRunner ? nextRange(0, 1.4) : nextRange(1.0, 7.0),
                    wobblePhase: nextRange(0, .pi * 2)
                )
            )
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

        // 1. 雨滴重力 + 表面张力粘滞-滑移（stick-slip）动力学
        for i in droplets.indices {
            var d = droplets[i]
            let massFactor = pow(d.radius / 0.010, 2.2) // 体积质量 ∝ r³，接触周长 ∝ r → 净重/张力比 ∝ r²
            if d.stickTimer > 0 {
                d.stickTimer -= dt * (0.65 + massFactor * 0.55)
                // 微水珠在粘滞期缓慢积聚冷凝增大，超过临界尺寸开始滑落
                d.radius = min(0.0165, d.radius + dt * 0.00018)
                d.velocity *= 0.85
                d.stretch += (1.0 - d.stretch) * min(1, dt * 8)
            } else {
                // 重力加速度减去玻璃微粗糙摩擦，叠加随机横向表面张力微摆
                let gravity: Float = 0.24 * massFactor
                let drag: Float = 1.65 * d.velocity.y
                d.velocity.y = max(0.025, min(0.46, d.velocity.y + (gravity - drag) * dt))
                let wobble = sin(time * 5.2 + d.wobblePhase + d.position.y * 28.0) * 0.018
                d.velocity.x = wobble * (0.4 + 0.6 * windStrength)

                d.position += d.velocity * dt
                let targetStretch = 1.0 + min(1.35, d.velocity.y * 3.8)
                d.stretch += (targetStretch - d.stretch) * min(1, dt * 10)

                // 偶发遇微尘/玻璃疏水点短暂卡顿（真实雨窗滑珠顿挫感）
                if nextUnit() < dt * 0.55 && d.radius < 0.0115 {
                    d.stickTimer = nextRange(0.25, 1.45)
                }
            }

            // 滑出底部边界后在顶部自然重新凝结
            if d.position.y > 1.06 {
                d.position = SIMD2<Float>(nextRange(0.03, 0.97), nextRange(-0.06, 0.04))
                let runner = i < 24
                d.radius = runner ? nextRange(0.0085, 0.0155) : nextRange(0.0036, 0.0082)
                d.velocity = SIMD2<Float>(0, runner ? nextRange(0.02, 0.06) : 0)
                d.stickTimer = runner ? nextRange(0.1, 1.2) : nextRange(1.2, 5.5)
                d.stretch = 1.0
            }
            if d.position.x < 0.01 { d.position.x = 0.01 }
            if d.position.x > 0.99 { d.position.x = 0.99 }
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
        p = p * 2.04 + float2(13.7, 7.3);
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

// 模拟玻璃后方的柔和自然环境光场（供长虹玻璃与雨滴球面透镜实时 Snell 折射）
static float3 sampleRefractedEnvironment(float2 uv, constant ShieldUniforms& u) {
    float2 p = uv;
    // 昼夜天光垂直渐变
    float3 skyTop = mix(float3(0.04, 0.07, 0.14), mix(float3(0.76, 0.86, 0.96), float3(0.95, 0.68, 0.44), u.goldenFactor * 0.78), u.dayFactor);
    float3 skyBot = mix(float3(0.08, 0.12, 0.19), mix(float3(0.92, 0.95, 0.98), float3(0.86, 0.72, 0.58), u.goldenFactor * 0.70), u.dayFactor);
    float3 col = mix(skyTop, skyBot, smoothstep(0.0, 1.0, p.y));

    // 主太阳/月光光盘与散射光晕
    float2 dSun = (p - u.lightPos) * float2(u.resolution.x / max(1.0, u.resolution.y), 1.0);
    float sunDist = length(dSun);
    float sunGlow = exp(-sunDist * sunDist * 4.2);
    float sunCore = exp(-sunDist * sunDist * 28.0);
    col += u.sunColor.rgb * (sunGlow * (0.42 + 0.30 * u.dayFactor) + sunCore * 0.55);

    // 柔和城市/建筑散景光斑（雨窗与长虹折射时产生极强立体层次）
    float2 bokeh1 = (p - float2(0.22, 0.34)) * float2(1.4, 1.0);
    float2 bokeh2 = (p - float2(0.78, 0.28)) * float2(1.4, 1.0);
    float2 bokeh3 = (p - float2(0.62, 0.72)) * float2(1.3, 1.0);
    float b1 = exp(-dot(bokeh1, bokeh1) * 16.0);
    float b2 = exp(-dot(bokeh2, bokeh2) * 14.0);
    float b3 = exp(-dot(bokeh3, bokeh3) * 18.0);
    float3 nightBokehA = float3(0.16, 0.74, 0.54); // 蝉翼翡翠微光
    float3 nightBokehB = float3(0.96, 0.64, 0.30); // 暖室灯火
    float3 dayBokeh = float3(1.0, 0.98, 0.94);
    col += mix(nightBokehA, dayBokeh, u.dayFactor) * b1 * 0.24;
    col += mix(nightBokehB, u.sunColor.rgb, u.dayFactor * 0.5) * b2 * (0.34 - 0.12 * u.dayFactor);
    col += mix(float3(0.32, 0.58, 0.92), dayBokeh, u.dayFactor) * b3 * 0.20;

    return col;
}

// MARK: - Compute Kernel: 物理水雾凝结与手指/雨滴尾迹擦除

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

    // 一键复雾
    if (u.clearAll > 0.5) {
        fogOut.write(float4(1.0, 0.0, 0.0, 1.0), gid);
        return;
    }

    float fog = fogIn.read(gid).r;

    // 真实水汽缓慢重新凝结（向 1.0 指数回归）
    fog = min(1.0, fog + (1.0 - fog) * u.recondenseRate);

    // 1. 用户拖拽擦雾刷（柔和胶囊羽化）
    if (u.wipeActive > 0.5) {
        float2 pA = float2(uv.x * aspect, uv.y);
        float2 a = float2(u.prevWipe.x * aspect, u.prevWipe.y);
        float2 b = float2(u.currWipe.x * aspect, u.currWipe.y);
        float d = distToSegment(pA, a, b);
        float brush = 1.0 - smoothstep(u.wipeRadius * 0.35, u.wipeRadius, d);
        fog = min(fog, 1.0 - brush * 0.96);
    }

    // 2. 滑动雨滴物理划开清晰尾迹（仅活跃滑落的大水滴擦开水雾）
    uint count = min(u.dropletCount, 40u);
    for (uint i = 0; i < count; i++) {
        PhysicsDroplet drop = droplets[i];
        if (drop.stickTimer > 0.0 || drop.velocity.y < 0.025) continue;
        float2 dVec = (uv - drop.position) * float2(aspect, 1.0);
        float dist = length(dVec);
        float wakeR = drop.radius * 1.15;
        if (dist < wakeR) {
            float clear = 1.0 - smoothstep(wakeR * 0.25, wakeR, dist);
            fog = min(fog, 1.0 - clear * 0.88);
        }
    }

    fogOut.write(float4(clamp(fog, 0.0, 1.0), 0.0, 0.0, 1.0), gid);
}

// MARK: - Theme 1: 日照透光白纱（真实强风布料动力学 + 次表面阳光散射）

static float clothHeight(float2 uv, float t, float motionScale) {
    // 顶部 y=0 锚定于窗帘轨道，越往下受大风吹拂振幅越大
    float anchor = smoothstep(0.0, 0.32, uv.y) * (0.45 + 0.55 * uv.y);
    float tm = t * motionScale;

    // 强风阵风包络（可见的剧烈起伏，非微不可察的微风）
    float gust = 0.72 + 0.42 * sin(tm * 0.95 - uv.x * 2.4) + 0.24 * cos(tm * 1.65 + uv.y * 1.8);

    // 基础垂褶（优雅建筑褶皱）
    float basePleats = sin(uv.x * 24.0 + sin(uv.y * 2.2 - tm * 1.1) * 1.45) * 0.48
                     + sin(uv.x * 46.0 - tm * 1.7 + uv.y * 3.1) * 0.20;

    // 大幅横向行波鼓荡（风灌入纱帘背后的物理波浪）
    float billow1 = sin(uv.x * 9.5 - tm * 2.55 + uv.y * 3.8) * 0.95 * anchor * gust;
    float billow2 = cos(uv.x * 15.0 + uv.y * 5.2 - tm * 3.25) * 0.45 * anchor;
    // 下摆高频翻涌
    float hemFlutter = sin(uv.x * 31.0 - tm * 4.4 + uv.y * 7.0) * 0.22 * pow(uv.y, 1.7);

    return basePleats + billow1 + billow2 + hemFlutter;
}

fragment float4 sheerSilkFragment(
    VertexOut in [[stage_in]],
    constant ShieldUniforms& u [[buffer(0)]]
) {
    float2 uv = in.uv;
    float motionScale = (u.reduceMotion > 0.5) ? 0.18 : 1.0;

    // 左右双幅白纱支持中央 1:1 轻拉偷看（拉开后中间清晰透出桌面，两侧褶皱自然收拢）
    float halfGap = u.peekFraction * 0.46;
    float centerDist = abs(uv.x - 0.5);
    if (halfGap > 0.002 && centerDist < halfGap) {
        // 中央缝隙柔边过渡
        float edgeFeather = smoothstep(halfGap - 0.018, halfGap, centerDist);
        if (edgeFeather <= 0.001) {
            return float4(0.0, 0.0, 0.0, 0.0);
        }
    }

    // 映射布料局部坐标（拉开时布料向两侧压缩聚拢）
    float side = (uv.x < 0.5) ? -1.0 : 1.0;
    float wingSpan = max(0.08, 0.5 - halfGap);
    float localWingX = (side < 0.0)
        ? (uv.x / wingSpan)
        : ((uv.x - (0.5 + halfGap)) / wingSpan);
    float2 clothUV = float2(clamp(localWingX, 0.0, 1.0) * 0.5 + (side > 0.0 ? 0.5 : 0.0), uv.y);

    // 有限差分求真实 3D 布料表面法线
    float eps = 0.004;
    float hC = clothHeight(clothUV, u.time, motionScale);
    float hX = clothHeight(clothUV + float2(eps, 0.0), u.time, motionScale);
    float hY = clothHeight(clothUV + float2(0.0, eps), u.time, motionScale);
    float dHdx = (hX - hC) / eps;
    float dHdy = (hY - hC) / eps;
    float3 N = normalize(float3(-dHdx * 0.055, -dHdy * 0.042, 1.0));

    // 光源方向（实时太阳方位角）
    float2 toLight = u.lightPos - uv;
    float3 L = normalize(float3(toLight.x, -toLight.y, 0.65));
    float3 V = float3(0.0, 0.0, 1.0);
    float3 H = normalize(L + V);

    // 真丝微织纹（经纬线随布料位移真实起伏）
    float2 weaveCoord = (clothUV * u.resolution * 0.45) + float2(hC * 4.2, hC * 2.1);
    float warp = sin(weaveCoord.x * 1.45) * 0.5 + 0.5;
    float weft = sin(weaveCoord.y * 1.45) * 0.5 + 0.5;
    float silkGrain = mix(0.95, 1.05, warp * 0.6 + weft * 0.4);

    // 漫反射 + 丝绸各向异性高光 + Schlick Fresnel 边缘亮泽
    float NdotL = clamp(dot(N, L) * 0.5 + 0.5, 0.0, 1.0);
    float spec = pow(max(0.0, dot(N, H)), 18.0) * (0.28 + 0.25 * u.dayFactor);
    float fresnel = pow(1.0 - max(0.0, dot(N, V)), 3.2);

    // 次表面透光散射（阳光从纱帘背后穿透，波峰鼓起处通透明亮，波谷深沉柔和）
    float sunDist = length((uv - u.lightPos) * float2(u.resolution.x / max(1.0, u.resolution.y), 1.0));
    float sunCone = exp(-sunDist * sunDist * 2.1);
    float sss = (0.35 + 0.65 * clamp(hC * 0.38 + 0.5, 0.0, 1.0)) * sunCone;

    // 窗外树影斑驳日照投射（随大风轻微摇曳）
    float2 shadowUV = uv * float2(4.2, 2.8) + float2(sin(u.time * 0.55 * motionScale) * 0.16, cos(u.time * 0.42 * motionScale) * 0.09);
    float dappled = smoothstep(0.32, 0.72, fbm(shadowUV));
    float sunMask = mix(0.68, 1.18, dappled) * (0.25 + 0.75 * u.dayFactor);

    // 昼夜基底白纱材质
    float3 nightSilk = float3(0.11, 0.15, 0.24);
    float3 daySilk = mix(float3(0.95, 0.96, 0.98), float3(0.99, 0.93, 0.85), u.goldenFactor * 0.78);
    float3 baseSilk = mix(nightSilk, daySilk, u.dayFactor) * silkGrain;

    // 波峰暖透光与波谷柔和冷影
    float3 troughTint = mix(float3(0.05, 0.07, 0.13), mix(float3(0.82, 0.85, 0.90), float3(0.84, 0.75, 0.66), u.goldenFactor), u.dayFactor);
    float3 lit = mix(troughTint, baseSilk, smoothstep(0.18, 0.92, NdotL));
    lit += u.sunColor.rgb * (sss * (0.48 + 0.22 * u.goldenFactor) * sunMask);
    lit += u.sunColor.rgb * spec * (0.55 + 0.45 * sunMask);
    lit += mix(float3(0.60, 0.72, 0.90), float3(1.0, 0.98, 0.94), u.dayFactor) * fresnel * 0.26;

    // 顶槽柔和建筑暗影（增加空间纵深）
    float railShadow = smoothstep(0.0, 0.065, uv.y);
    lit *= mix(0.72, 1.0, railShadow);

    // 纱帘物理透明度：波谷略厚实防窥、受光鼓荡波峰透光轻盈
    float alpha = mix(0.84, 0.66, clamp(sss * 0.8 + fresnel * 0.3, 0.0, 1.0));
    if (halfGap > 0.002) {
        float edgeFeather = smoothstep(halfGap - 0.018, halfGap + 0.015, centerDist);
        alpha *= edgeFeather;
    }

    return float4(clamp(lit, 0.0, 1.0), alpha);
}

// MARK: - Theme 2: 电致变色长虹玻璃（真实 Snell 柱面棱镜折射 + RGB 色散 + 自动昼夜演进）

fragment float4 flutedGlassFragment(
    VertexOut in [[stage_in]],
    constant ShieldUniforms& u [[buffer(0)]]
) {
    float2 uv = in.uv;
    float2 px = uv * u.resolution;
    float aspect = u.resolution.x / max(1.0, u.resolution.y);

    // 1. 0V 局部光学透视玻璃镜（按住拖动处圆镜内瞬间通透，边缘保留厚玻璃折射光环）
    float loupeMask = 1.0;
    float loupeRim = 0.0;
    if (u.loupeActive > 0.5) {
        float2 dLoupe = (uv - u.loupePos) * float2(aspect, 1.0);
        float dist = length(dLoupe);
        float r = 0.115;
        loupeMask = smoothstep(r * 0.86, r * 1.03, dist);
        loupeRim = exp(-pow((dist - r) / 0.008, 2.0));
    }

    // 2. 28pt 真实柱面长虹棱镜几何法线（圆柱面截面 x ∈ [-1, 1]）
    float pitchPx = max(18.0, u.resolution.x / 52.0);
    float reedPhase = fract(px.x / pitchPx) * 2.0 - 1.0; // -1 .. +1
    float nx = clamp(reedPhase * 0.92, -0.95, 0.95);
    float nz = sqrt(max(0.05, 1.0 - nx * nx));

    // 磨砂玻璃微粗糙法线扰动（真实酸蚀长虹质感）
    float microFrost = (noise2D(px * 0.28) - 0.5) * 0.065 + (noise2D(px * 0.65) - 0.5) * 0.035;
    float3 N = normalize(float3(nx + microFrost, microFrost * 0.6, nz));
    float3 V = float3(0.0, 0.0, 1.0);

    // 3. 真实三通道 Snell 折射与 Cauchy 光学色散 (IOR: R=1.508 / G=1.520 / B=1.536)
    float3 rR = refract(-V, N, 1.0 / 1.508);
    float3 rG = refract(-V, N, 1.0 / 1.520);
    float3 rB = refract(-V, N, 1.0 / 1.536);

    float dispScale = 0.048;
    float2 uvR = clamp(uv + rR.xy * dispScale, 0.001, 0.999);
    float2 uvG = clamp(uv + rG.xy * dispScale, 0.001, 0.999);
    float2 uvB = clamp(uv + rB.xy * dispScale, 0.001, 0.999);

    // 沿纵向柱面轻微拉伸散焦模拟真实长虹玻璃防窥畸变
    float3 refracted;
    refracted.r = sampleRefractedEnvironment(float2(uvR.x, uvR.y + sin(uvR.y * 8.0) * 0.006), u).r;
    refracted.g = sampleRefractedEnvironment(float2(uvG.x, uvG.y), u).g;
    refracted.b = sampleRefractedEnvironment(float2(uvB.x, uvB.y - sin(uvB.y * 8.0) * 0.006), u).b;

    // 4. 柱面边缘内部全反射高光 + 光标跟随动态焦散光带
    float3 Lsun = normalize(float3(u.lightPos.x - uv.x, -(u.lightPos.y - uv.y), 0.72));
    float3 Hsun = normalize(Lsun + V);
    float reedSpec = pow(max(0.0, dot(N, Hsun)), 26.0);

    float cursorDist = abs(uv.x - u.cursorPos.x);
    float cursorCaustic = exp(-cursorDist * cursorDist * 28.0) * (0.35 + 0.65 * pow(abs(nx), 1.6));

    // 自动昼夜演进材质底色：正午冰晶白 / 晨昏暖烟茶 / 深夜极夜灰
    float3 glassTint = u.flutedTint.rgb;
    float3 col = mix(refracted, glassTint, mix(0.62, 0.44, u.dayFactor));

    // 柱面沟槽物理阴影 + 脊线折射亮丝
    float grooveShade = mix(0.76, 1.12, nz);
    col *= grooveShade;
    float rimFresnel = pow(1.0 - max(0.0, dot(N, V)), 3.0);
    col += mix(float3(0.76, 0.86, 0.98), float3(1.0, 0.97, 0.92), u.dayFactor) * (rimFresnel * 0.30 + reedSpec * 0.38);
    col += u.sunColor.rgb * cursorCaustic * 0.28;

    // 底部 4pt 蝉翼翡翠青任务进度光学焦散丝
    float barY = 1.0 - uv.y;
    if (barY < 0.006 && uv.x <= u.taskProgress) {
        float glow = smoothstep(0.006, 0.0, barY);
        col = mix(col, float3(0.18, 0.82, 0.60), glow * 0.95);
    } else if (barY < 0.032 && uv.x <= u.taskProgress) {
        float halo = exp(-barY * 110.0) * (0.45 + 0.55 * abs(nx));
        col += float3(0.10, 0.68, 0.48) * halo * 0.36;
    }

    // 0V 透视镜高光边框
    col += float3(1.0, 0.99, 0.98) * loupeRim * 0.85;

    float baseAlpha = mix(0.84, 0.72, u.dayFactor);
    float alpha = mix(0.06, baseAlpha, loupeMask);
    alpha = max(alpha, loupeRim * 0.85);

    return float4(clamp(col, 0.0, 1.0), alpha);
}

// MARK: - Theme 3: 擦雾雨窗（GPU 凝结水雾 + 物理雨滴折射 + 夜间飘雪冰晶）

fragment float4 rainFogFragment(
    VertexOut in [[stage_in]],
    constant ShieldUniforms& u [[buffer(0)]],
    constant PhysicsDroplet* droplets [[buffer(1)]],
    constant PhysicsSnowflake* snowflakes [[buffer(2)]],
    texture2d<float, access::sample> fogTex [[texture(0)]]
) {
    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = in.uv;
    float aspect = u.resolution.x / max(1.0, u.resolution.y);

    // 1. 采样实时 GPU 水雾凝结缓冲（0=完全擦净，1=浓密起雾）
    float fog = fogTex.sample(linSampler, uv).r;

    // 水雾细微水汽纹理与玻璃边缘自然凝霜
    float vaporGrain = fbm(uv * float2(10.0, 6.5) + float2(u.time * 0.012, -u.time * 0.008));
    float edgeDist = min(min(uv.x, 1.0 - uv.x), min(uv.y, 1.0 - uv.y));
    float edgeFrost = (1.0 - smoothstep(0.0, 0.14, edgeDist)) * u.snowFactor * (0.45 + 0.55 * vaporGrain);

    // 2. 昼夜环境光场（雾面散射 vs 擦净后的通透湿玻璃）
    float3 envClear = sampleRefractedEnvironment(uv, u);
    float3 fogTint = mix(
        float3(0.09, 0.14, 0.22), // 雨夜冷石板蓝
        mix(float3(0.84, 0.89, 0.95), float3(0.46, 0.34, 0.26), u.goldenFactor * 0.72), // 日间微雾 / 黄昏暖窗
        u.dayFactor
    );
    float3 frostedCol = mix(envClear * 0.62 + fogTint * 0.56, fogTint, 0.38 + vaporGrain * 0.16);
    // 边缘微霜冰晶反光
    frostedCol = mix(frostedCol, float3(0.88, 0.94, 1.0), edgeFrost * 0.34);

    float3 col = mix(envClear * 0.85, frostedCol, fog);
    float alpha = mix(0.12, mix(0.84, 0.74, u.dayFactor), fog);
    alpha = min(0.92, alpha + edgeFrost * 0.18);

    // 3. 物理飘雪 / 寒夜冰晶（在夜间与清冷晨昏自动出现，三层景深 + 晶面微闪）
    if (u.snowFactor > 0.03) {
        uint sCount = min(u.snowCount, 64u);
        float3 snowAccum = float3(0.0);
        float snowAlpha = 0.0;
        for (uint i = 0; i < sCount; i++) {
            PhysicsSnowflake s = snowflakes[i];
            float2 d = (uv - s.position) * float2(aspect, 1.0);
            float dist = length(d);
            float r = s.size * 1.45;
            if (dist < r * 2.2) {
                // 六角冰晶核 + 柔焦散景光晕
                float angle = atan2(d.y, d.x) + s.phase;
                float hexStar = 0.72 + 0.28 * cos(angle * 6.0);
                float core = 1.0 - smoothstep(r * 0.25, r * hexStar, dist);
                float bokeh = exp(-pow(dist / max(0.001, r * 1.1), 2.0)) * 0.55;
                float twinkle = 0.75 + 0.25 * sin(u.time * 3.0 + s.phase * 2.0);
                float weight = (core * 0.85 + bokeh) * u.snowFactor * (0.35 + 0.65 * s.depth) * twinkle;
                snowAccum += float3(0.92, 0.96, 1.0) * weight;
                snowAlpha = max(snowAlpha, weight * 0.65);
            }
        }
        col += snowAccum * 0.72;
        alpha = max(alpha, snowAlpha);
    }

    // 4. 真实物理雨滴 & 滑动水珠（球面圆顶 IOR=1.333 倒像折射 + Fresnel 高光 + 内部焦散）
    float3 lightDir = normalize(float3(u.lightPos.x - uv.x, -(u.lightPos.y - uv.y), 0.75));
    float3 V = float3(0.0, 0.0, 1.0);
    uint dCount = min(u.dropletCount, 96u);

    for (uint i = 0; i < dCount; i++) {
        PhysicsDroplet drop = droplets[i];
        float2 rel = (uv - drop.position) * float2(aspect, 1.0);
        // 快速包围盒剔除，确保 120Hz 流畅
        float maxExtent = drop.radius * drop.stretch * 1.6;
        if (abs(rel.x) > maxExtent || abs(rel.y) > maxExtent) continue;

        // 泪滴形物理形变：上方拉长收尖，下方圆润饱满（重力沉坠）
        float2 p = rel / max(0.001, drop.radius);
        p.y /= drop.stretch;
        float teardropTaper = 1.0 - clamp(-p.y, 0.0, 1.0) * 0.28 * (drop.stretch - 1.0);
        p.x /= max(0.55, teardropTaper);

        float r2 = dot(p, p);
        // 柔和底影（雨滴贴附玻璃的接触阴影）
        float2 shadowP = p - float2(0.14, 0.22);
        float shadowDist = length(shadowP);
        if (shadowDist < 1.25 && r2 >= 1.0) {
            float sh = (1.0 - smoothstep(0.85, 1.25, shadowDist)) * 0.24;
            col *= (1.0 - sh);
            alpha = max(alpha, sh * 0.8);
        }

        if (r2 < 1.0) {
            float z = sqrt(max(0.001, 1.0 - r2));
            float3 N = normalize(float3(p.x, p.y, z * 0.82));

            // 水滴真实 Snell 折射（IOR_water = 1.333，高曲率球面呈倒置环境光场）
            float3 refrRay = refract(-V, N, 1.0 / 1.333);
            float2 refrUV = clamp(uv + refrRay.xy * 0.095, 0.001, 0.999);
            float3 dropEnv = sampleRefractedEnvironment(refrUV, u);

            // Fresnel 镜面反射与顶部主高光点
            float fres = pow(1.0 - max(0.0, dot(N, V)), 3.0);
            float3 H = normalize(lightDir + V);
            float specSharp = pow(max(0.0, dot(N, H)), 58.0);
            // 底部内部全反射新月焦散（真实水珠最具辨识度的光学特征）
            float bottomCaustic = pow(max(0.0, dot(N, normalize(float3(-lightDir.x, -lightDir.y, 0.35)))), 4.0) * (1.0 - z) * 1.15;

            float3 dropColor = dropEnv * 1.12;
            dropColor += u.sunColor.rgb * bottomCaustic * (0.55 + 0.35 * u.dayFactor);
            dropColor += float3(1.0, 0.99, 0.98) * specSharp * 1.15;
            dropColor = mix(dropColor, float3(0.95, 0.98, 1.0), fres * 0.42);

            // 抗锯齿柔边融合
            float edgeAA = 1.0 - smoothstep(0.86, 1.0, sqrt(r2));
            col = mix(col, dropColor, edgeAA * 0.94);
            // 水滴本身晶莹透亮，比周围雾气略清晰
            alpha = mix(alpha, max(0.58, alpha * 0.85), edgeAA);
        }
    }

    return float4(clamp(col, 0.0, 1.0), clamp(alpha, 0.0, 1.0));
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

    public let physicsWorld = PrivacyShieldPhysicsWorld(dropletCount: 88, snowCount: 64)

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

        // 双缓冲 GPU 水雾凝结贴图（512×320，足够细腻且显存占用极低）
        let fogDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Float,
            width: 512,
            height: 320,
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
        self.pendingClearAllFog = true

        super.init()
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

        let atmosphere = CircadianAtmosphere.compute(date: Date(), slotOverride: solarSlot)

        // 推进物理粒子仿真并同步到 GPU Shared Buffer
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
        }

        guard let cmdBuf = commandQueue.makeCommandBuffer(),
              let rpd = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable
        else { return }

        // Step A: 若为擦雾雨窗，先调度 GPU Compute Pass 演进水雾凝结 + 手指擦除 + 雨滴尾迹
        if activeTheme == .rainFog {
            if let computeEnc = cmdBuf.makeComputeCommandEncoder() {
                computeEnc.setComputePipelineState(fogComputePipeline)
                computeEnc.setTexture(fogTexA, index: 0)
                computeEnc.setTexture(fogTexB, index: 1)

                var fogU = FogStepUniforms(
                    prevWipe: prevWipePos,
                    currWipe: currWipePos,
                    wipeRadius: 0.095,
                    wipeActive: pendingWipeActive ? 1.0 : 0.0,
                    recondenseRate: dt * 0.16,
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

        // Step B: 全屏物理光学渲染 Pass
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store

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
            case .rainFog:
                enc.setRenderPipelineState(rainPipeline)
                enc.setFragmentBytes(&uniforms, length: MemoryLayout<ShieldUniforms>.stride, index: 0)
                enc.setFragmentBuffer(dropletBuffer, offset: 0, index: 1)
                enc.setFragmentBuffer(snowBuffer, offset: 0, index: 2)
                enc.setFragmentTexture(fogTexA, index: 0)
            }

            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }

        cmdBuf.present(drawable)
        cmdBuf.commit()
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
