import AppKit
import Combine
import Metal
import MetalKit
import simd
import SwiftUI

// MARK: - GPU 物理结构体（与 MSL 内存布局严格对齐）

struct ShieldUniforms {
    var resolution: SIMD2<Float>
    var time: Float
    var wind: Float
    var lightPos: SIMD2<Float>
    var dayFactor: Float
    var goldenFactor: Float
    var snowfall: Float
    var peekFraction: Float
    var cursorPos: SIMD2<Float>
    var crosswind: Float
    var drift: Float
    var frost: Float
    var direct: Float
    var sunColor: SIMD4<Float>
    var wetness: Float
    var mist: Float
    var rain: Float
    var clouds: Float
    var ambient: SIMD4<Float>
    var fog: Float
    var slatCount: UInt32
    var reveal: Float
    var clothTime: Float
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
    var aspect: Float
    var wipeDecay: Float
    var trailDecay: Float
    var clearAll: UInt32
    var wipeCount: UInt32
    var trailCount: UInt32
}

struct WaterTrail {
    let from: SIMD2<Float>
    let to: SIMD2<Float>
    let radius: Float
}

/// 半径、垂直速度均以窗高为单位。只给越过表面张力阈值的水珠计算碰撞。
public final class PrivacyShieldPhysicsWorld {
    public private(set) var droplets: [PhysicsDroplet] = []
    public private(set) var snowflakes: [PhysicsSnowflake] = []
    private var rngState: UInt64 = 0xC1CADA_2026_0421
    private let runnerCount: Int
    private var nextDeposit: [Float] = []
    private var untilImpact: Float = 0.12
    private(set) var trails: [WaterTrail] = []

    public init(dropletCount: Int = 96, snowCount: Int = 64) {
        runnerCount = min(dropletCount, max(1, min(12, dropletCount / 28)))
        for i in 0..<dropletCount {
            let runner = i < runnerCount
            var center = SIMD2(nextUnit(), nextUnit())
            var radius = 0.0011 + pow(nextUnit(), 2.8) * 0.0078
            if runner {
                center.y *= 0.91
                radius = nextRange(0.0065, 0.013)
                nextDeposit.append(center.y + nextRange(0.015, 0.045))
            } else if i % 4 == 0 {
                center = droplets[i - 1].position + SIMD2(nextRange(-0.014, 0.014), nextRange(-0.024, 0.024))
                radius *= 0.5
            }
            droplets.append(PhysicsDroplet(
                position: center, velocity: .zero, radius: radius,
                stretch: runner ? 1 : nextRange(0.86, 1.16),
                stickTimer: runner && i % 3 != 0 ? nextRange(0.4, 14) : 0, wobblePhase: nextRange(0, 100)
            ))
        }
        for _ in 0..<snowCount {
            let depth = nextRange(0.12, 1.0)
            snowflakes.append(PhysicsSnowflake(
                position: [nextUnit(), nextUnit()],
                velocity: [nextRange(-0.014, 0.014) * depth, nextRange(0.04, 0.12) * depth + 0.012],
                size: 0.0009 + depth * depth * 0.005, depth: depth,
                phase: nextRange(0, .pi * 2), spin: nextRange(-2.4, 2.4)
            ))
        }
    }

    // 预演一秒，让初次落在玻璃上的水珠已有湿痕。最多 10 × 12 段，低于 Metal 的 4 KB 限制。
    func prime(aspect: Float, rain: Float, wetness: Float, crosswind: Float) {
        var history: [WaterTrail] = []
        for i in 0..<10 {
            step(dt: 0.1, time: Float(i) * 0.1, aspect: aspect, rain: rain, wetness: wetness,
                 snowfall: false, crosswind: crosswind)
            history.append(contentsOf: trails)
        }
        trails = history
    }

    public func step(dt rawDt: Float, time: Float, windStrength: Float = 1, aspect: Float = 1.6,
                     rain: Float = 0, wetness: Float = 1, snowfall: Bool = true, crosswind: Float = 0) {
        let dt = min(max(rawDt, 0), 0.2)
        trails.removeAll(keepingCapacity: true)
        guard dt > 0, aspect > 0 else { return }
        if wetness > 0.10 {
            advanceWater(dt: dt, aspect: aspect, rain: rain, wetness: wetness, crosswind: crosswind)
        }
        guard snowfall else { return }
        let gust = sin(time * 0.72) * 0.047 + cos(time * 1.45) * 0.017
        for i in snowflakes.indices {
            var s = snowflakes[i]
            let flutter = sin(time * 1.7 + s.phase) * 0.023 * s.depth
            let drift = (crosswind * 0.23 + gust * windStrength) * (0.35 + s.depth)
            s.position.x += (s.velocity.x + flutter + drift) * dt / aspect
            s.position.y += s.velocity.y * dt * (1 + 0.12 * cos(s.phase))
            s.phase += s.spin * dt
            if s.position.y > 1.02 {
                s.position.y = -0.02
                s.position.x = nextUnit()
            }
            if s.position.x < -0.02 { s.position.x += 1.04 }
            if s.position.x > 1.02 { s.position.x -= 1.04 }
            snowflakes[i] = s
        }
    }

    private func advanceWater(dt: Float, aspect: Float, rain: Float, wetness: Float, crosswind: Float) {
        // 新落在窗上的雨珠先摊开，再收圆。尾珠逐渐变小，空位由后续降雨复用。
        for i in runnerCount..<droplets.count where droplets[i].stickTimer > 0 {
            var bead = droplets[i]
            let remaining = max(0, bead.stickTimer - dt)
            if remaining < 2 { bead.radius *= remaining / bead.stickTimer }
            bead.stickTimer = remaining
            bead.stretch += (1 - bead.stretch) * (1 - exp(-9 * dt))
            droplets[i] = bead
        }
        untilImpact -= dt * rain
        if untilImpact <= 0 {
            untilImpact = nextRange(0.045, 0.27)
            deposit(at: [nextUnit(), nextUnit()], radius: 0.0016 + pow(nextUnit(), 2.2) * 0.0059)
        }

        // 小珠钉在玻璃上，大珠蓄水、滑落、粘住。雨越急越容易再次挣脱。
        let speed = dt * wetness
        for i in 0..<runnerCount {
            var d = droplets[i]
            if d.stickTimer > 0 {
                d.stickTimer -= speed * (0.45 + 1.8 * rain)
                d.radius = min(0.016, d.radius + speed * (0.000045 + rain * 0.00068))
                d.velocity *= exp(-14 * dt)
            } else {
                let from = d.position
                let phase = d.wobblePhase
                let meander = sin(from.y * 42 + phase) * 0.18 + sin(from.y * 135 + phase * 2.7) * 0.14
                let slope = meander + crosswind * (0.04 + rain * 0.065)
                let terminal = min(0.22, 0.036 * pow(d.radius / 0.010, 2) * (1 + rain * 1.4))
                d.velocity.y += (terminal - d.velocity.y) * (1 - exp(-5.6 * dt))
                d.velocity.x += (d.velocity.y * slope / aspect - d.velocity.x) * (1 - exp(-10 * dt))
                d.position += d.velocity * speed

                // 沿本帧经过的整段吸收挂珠，合并体积而非直接相加半径。
                let metric = SIMD2<Float>(aspect, 1)
                let path = (d.position - from) * metric
                let lengthSquared = max(1e-9, simd_length_squared(path))
                for j in runnerCount..<droplets.count where droplets[j].radius > 0 {
                    let other = droplets[j]
                    let offset = (other.position - from) * metric
                    let contact = (d.radius + other.radius) * 0.90
                    guard offset.y >= 0, offset.y < path.y + contact, abs(offset.x) < abs(path.x) + contact else { continue }
                    let t = min(1, max(0, simd_dot(offset, path) / lengthSquared))
                    guard simd_length_squared(offset - path * t) < contact * contact else { continue }
                    let volume = pow(other.radius, 3)
                    let total = pow(d.radius, 3) + volume
                    d.position.x += offset.x * (volume / total) / aspect
                    d.radius = min(0.018, cbrt(total))
                    d.stretch += other.radius * 31
                    droplets[j].radius = 0
                    droplets[j].stickTimer = 0
                }
                let width = d.radius * sqrt(wetness / d.stretch) * (0.46 + 0.09 * sin(from.y * 93 + phase))
                trails.append(WaterTrail(from: from, to: d.position, radius: width))

                if d.position.y > nextDeposit[i] {
                    let radius = nextRange(0.001, 0.0024)
                    deposit(at: [from.x + nextRange(-0.002, 0.002) / aspect, from.y - d.radius * sqrt(d.stretch)], radius: radius)
                    d.radius = max(0.005, cbrt(pow(d.radius, 3) - pow(radius, 3)))
                    nextDeposit[i] = d.position.y + nextRange(0.012, 0.066)
                }
                if nextUnit() < speed * (1.08 - 0.49 * rain) * (0.011 / d.radius) {
                    d.stickTimer = nextRange(0.32, 6.8)
                }
            }
            let stretch = 1 + min(1.2, d.velocity.y * wetness * 6.5)
            d.stretch += (stretch - d.stretch) * (1 - exp(-10 * dt))
            if d.position.y > 1.05 || d.position.x < -0.02 || d.position.x > 1.02 {
                d.position = [nextRange(0.02, 0.98), -0.025]
                d.radius = nextRange(0.008, 0.014)
                nextDeposit[i] = 0.018
                d.stickTimer = nextRange(0.3, 5)
                d.velocity = .zero
                d.wobblePhase = nextRange(0, 100)
            }
            droplets[i] = d
        }
    }

    private func deposit(at position: SIMD2<Float>, radius: Float) {
        let bead = PhysicsDroplet(
            position: position, velocity: .zero, radius: radius, stretch: nextRange(0.64, 0.94),
            stickTimer: nextRange(6, 19), wobblePhase: nextRange(0, 100)
        )
        if let slot = droplets[runnerCount...].firstIndex(where: { $0.radius == 0 }) {
            droplets[slot] = bead
        } else if droplets.count < 512 {
            droplets.append(bead)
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
    float wind;
    float2 lightPos;
    float dayFactor;
    float goldenFactor;
    float snowfall;
    float peekFraction;
    float2 cursorPos;
    float crosswind;
    float drift;
    float frost;
    float direct;
    float4 sunColor;
    float wetness;
    float mist;
    float rain;
    float clouds;
    float4 ambient;
    float fog;
    uint slatCount;
    float reveal;
    float clothTime;
};

constexpr sampler windowSampler(coord::normalized, address::clamp_to_edge, filter::linear);
constexpr sampler windowSamplerH(coord::normalized, address::clamp_to_edge, filter::linear);
constexpr sampler silkLutSampler(coord::normalized, s_address::repeat, t_address::mirrored_repeat, filter::linear);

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
    float aspect;
    float wipeDecay;
    float trailDecay;
    uint clearAll;
    uint wipeCount;
    uint trailCount;
};

struct WaterTrail {
    float2 from;
    float2 to;
    float radius;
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

// R 是指尖擦过的雾，G 是水珠的湿道。两者复原的时间不同。
kernel void fogStepKernel(
    texture2d<float, access::read> fogIn [[texture(0)]],
    texture2d<float, access::write> fogOut [[texture(1)]],
    constant FogStepUniforms& u [[buffer(0)]],
    constant float4* wipes [[buffer(1)]],
    constant WaterTrail* trails [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint2 size = uint2(fogOut.get_width(), fogOut.get_height());
    if (any(gid >= size)) return;
    float2 metric = float2(u.aspect, 1.0);
    float2 p = (float2(gid) + 0.5) / float2(size) * metric;
    float2 history = u.clearAll ? float2(0.0) : fogIn.read(gid).rg;
    // 玻璃各处的凝结速度略有差异，湿痕和指腹擦过的区域分别恢复。
    if (history.x > 0.0) {
        float nucleation = 1.0 + 0.12 * noise2D(p * 23.0) + 0.05 * noise2D(p * 96.0);
        history.x = max(0.0, history.x - u.wipeDecay * nucleation);
    }
    history.y = max(0.0, history.y - u.trailDecay);
    if (u.wipeCount > 0) {
        // 指腹略倾斜。沿整笔取最短距离，边缘变化固定在玻璃上，避免逐点盖圆章。
        float2x2 pad = float2x2(float2(1.08, 0.0), float2(0.16, 0.91));
        float d = 1.0;
        for (uint i = 0; i < u.wipeCount; ++i) {
            d = min(d, distToSegment(pad * p, pad * (wipes[i].xy * metric), pad * (wipes[i].zw * metric)));
        }
        if (d < 0.09) {
            d += (noise2D(p * 22.0) - 0.5) * 0.016 + (noise2D(p * 107.0) - 0.5) * 0.004;
            history.x = max(history.x, 1.0 - smoothstep(0.039, 0.075, d));
        }
    }
    for (uint i = 0; i < u.trailCount; ++i) {
        WaterTrail track = trails[i];
        float r = track.radius;
        if (p.y < track.from.y - r - 0.002 || p.y > track.to.y + r + 0.002) continue;
        float d = distToSegment(p, track.from * metric, track.to * metric);
        history.y = max(history.y, 1.0 - smoothstep(r * 0.28, r + 0.0015, d));
    }
    fogOut.write(float4(history, 0, 1), gid);
}

// MARK: - 日照白纱（预烘焙可平铺织纹 LUT + FP16 高效片元）

static float periodicNoise2D(float2 p, float2 period) {
    float2 i = floor(p);
    float2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float2 i0 = fmod(fmod(i, period) + period, period);
    float2 i1 = fmod(i0 + 1.0, period);
    float a = hash21(i0);
    float b = hash21(float2(i1.x, i0.y));
    float c = hash21(float2(i0.x, i1.y));
    float d = hash21(i1);
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

static float periodicFbmX(float2 uv, float basePeriodX, float scaleY) {
    float sum = 0.0;
    float amp = 0.5;
    float px = basePeriodX;
    float sy = scaleY;
    float oy = 0.0;
    for (int i = 0; i < 4; i++) {
        float2 p = float2(uv.x * px, uv.y * sy + oy);
        float2 iCell = floor(p);
        float2 f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        float ix0 = fmod(fmod(iCell.x, px) + px, px);
        float ix1 = fmod(ix0 + 1.0, px);
        float iy0 = iCell.y;
        float iy1 = iy0 + 1.0;
        float a = hash21(float2(ix0, iy0));
        float b = hash21(float2(ix1, iy0));
        float c = hash21(float2(ix0, iy1));
        float d = hash21(float2(ix1, iy1));
        sum += amp * mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
        px *= 2.0;
        sy *= 2.03;
        oy += 7.3;
        amp *= 0.5;
    }
    return sum;
}

// 每个 MTLDevice 启动时一次性烘焙 512×512 可横向无缝平铺的白纱织纹与挂钩褶皱 LUT，替代每像素 28× noise2D。
kernel void bakeSilkFabricLUT(
    texture2d<half, access::write> outTex [[texture(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint2 size = uint2(outTex.get_width(), outTex.get_height());
    if (any(gid >= size)) return;
    float2 uv = (float2(gid) + 0.5) / float2(size);
    float warpHi = periodicNoise2D(float2(uv.x * 230.0, uv.y * 9.5), float2(230.0, 4096.0));
    float warp = periodicFbmX(uv, 115.0, 5.2) * 0.68 + warpHi * 0.32;
    float weft = periodicFbmX(uv, 8.0, 82.0);
    float silkFiber = warp * 0.68 + weft * 0.32;
    float hook = periodicFbmX(uv, 2.0, 0.32);
    float cluster = periodicNoise2D(float2(uv.x * 3.0, uv.y * 0.34), float2(3.0, 4096.0));
    outTex.write(half4(half(silkFiber), half(hook), half(cluster), 1.0h), gid);
}

static inline half wrapPhase(float t, float freq) {
    return half(fract(t * (freq * 0.159154943f)) * 6.2831853f);
}

// 2D 流体微风场：顶部滑轨锚定垂直，中下段随窗外吹入的微风优雅向侧方大弧度飘扬、鼓荡浮动
static half2 curtainBreezeOffset(half2 uv, float tm, half motionScale, half2 cursorPos, half layerPhase, half pull) {
    half y = clamp(uv.y, 0.0h, 1.0h);
    // 顶部 (y=0) 严格锚定，y > 0.12 后如柔软轻纱般顺风弯出优美大弧线
    half hang = pow(y, 1.35h);

    half p48 = wrapPhase(tm, 0.48f);
    half p82 = wrapPhase(tm, 0.82f);
    half p112 = wrapPhase(tm, 1.12f);
    half p42 = wrapPhase(tm, 0.42f);
    half p88 = wrapPhase(tm, 0.88f);
    half p146 = wrapPhase(tm, 1.46f);
    half p90 = wrapPhase(tm, 0.90f);

    // 阵风呼吸节奏（微风一阵阵吹入室内，既有整体向一侧飘扬的主风向，又有柔和回落与涟漪）
    half breezeBreath = 0.62h + 0.38h * sin(p48 - uv.x * 1.15h + layerPhase * 0.5h);
    half gustFront = 0.64h
        + 0.36h * sin(uv.x * 2.20h + y * 1.35h - p82 + layerPhase)
        + 0.22h * cos(uv.x * 3.70h - y * 1.70h + p112 + layerPhase * 0.7h);

    // 核心“随风飘扬”弧线：主风力将纱帘中下部吹出柔和舒展的斜向大弯弧 (~0.18..0.26 屏幕宽度)，叠加灵动 S 形风波
    half mainWindArc = (0.145h + 0.065h * sin(p42 - uv.x * 1.1h + layerPhase)) * breezeBreath;
    half flowingSCurve = sin(y * 2.15h - p88 - uv.x * 1.75h + layerPhase) * 0.105h
        + sin(y * 4.10h - p146 + uv.x * 2.90h - layerPhase * 0.8h) * 0.036h;
    half swayX = (mainWindArc + flowingSCurve * gustFront) * hang;

    // 微风从背后充盈托起白纱的轻盈上浮感
    half liftY = (0.5h + 0.5h * sin(uv.x * 2.60h - p90 + y * 2.20h + layerPhase))
        * 0.054h * pow(y, 1.42h) * gustFront;

    // 鼠标轻拂白纱的连续丝柔推波
    half2 dc = uv - cursorPos;
    half cursorWave = dc.x * 13.0h * exp(-dot(dc, dc) * 14.5h) * 0.032h * hang;
    half contact = cursorWave * smoothstep(0.0h, 0.12h, pull);
    return half2(swayX * motionScale + contact, liftY * abs(motionScale));
}

// 3D 落地轻纱曲面：顶部挂钩自然捏褶 + 顺风斜飘扇形散开 + S 折回叠切边 + 斜向风帆涟漪
static half3 evaluateCurtainCloth(
    half2 clothUV,
    float tm,
    half2 disp,
    half freqScale,
    half layerPhase,
    texture2d<half> lut
) {
    half2 p = half2(clothUV.x - disp.x, clamp(clothUV.y - disp.y, 0.0h, 1.0h));
    half y = p.y;
    half hang = smoothstep(0.0h, 0.14h, y) * (0.18h + 0.82h * pow(y, 1.04h));

    // 随风扬起时纱裙向下方自然扇形舒展散开
    half fanSpread = 1.0h / (1.0h + 0.22h * pow(y, 1.30h));
    half fannedX = (p.x - 0.46h) * fanSpread + 0.46h;

    half4 sv = lut.sample(silkLutSampler, float2(float(fannedX) + float(layerPhase) * 0.13f, float(y)));
    half hookWarp = (sv.g - 0.5h) * 0.16h;
    half clusterEnv = 0.62h + 0.52h * sv.b;
    half xCoord = fannedX + hookWarp;

    // 1. 顶部挂钩精致收褶（仅在 y < 0.48 有贡献，下方跳过高频三角计算）
    half topPinchEnv = exp(-y * 12.5h);
    half pinch1 = 0.0h;
    half headerPinchZ = 0.0h;
    if (topPinchEnv > 0.002h) {
        float xF = float(xCoord);
        float fS = float(freqScale);
        pinch1 = half(sin(xF * (102.0f * fS) + sin(xF * 24.0f) * 0.65f));
        half pinch2 = half(sin(xF * (158.0f * fS) + 1.2f)) * 0.48h;
        headerPinchZ = (pinch1 + pinch2) * 0.20h * topPinchEnv;
    }

    // 2. 随风弯曲的主垂褶 S 形回折
    half swayPhase = sin(y * 2.40h - wrapPhase(tm, 0.96f) + p.x * 2.25h + layerPhase) * 1.55h * hang;
    half th1 = xCoord * (35.0h * freqScale) + swayPhase;
    half th2 = xCoord * (59.0h * freqScale) + swayPhase * 1.18h + 1.40h;

    half sFold1 = sin(th1 - 0.58h * sin(th1));
    half sFold2 = sin(th2 - 0.40h * sin(th2)) * 0.46h;
    half mainDrapeZ = (sFold1 + sFold2) * (0.34h + 0.46h * smoothstep(0.02h, 0.24h, y)) * clusterEnv;

    half foldTurn1 = smoothstep(0.36h, 0.93h, sFold1);
    half foldTurn2 = smoothstep(0.32h, 0.88h, sFold2 * 2.0h) * 0.52h;
    half overlapLayers = clamp((foldTurn1 * 0.80h + foldTurn2 + topPinchEnv * smoothstep(0.25h, 0.9h, pinch1) * 0.40h) * clusterEnv, 0.0h, 1.0h);

    // 3. 饱满风帆鼓荡 + 斜向悬链风纹
    half windSail = sin(p.x * 4.6h + y * 2.1h - wrapPhase(tm, 1.08f) + layerPhase) * 0.96h * hang
        + cos(p.x * 8.2h - y * 3.4h - wrapPhase(tm, 1.52f) - layerPhase) * 0.42h * hang;
    half catenaryRipple = sin(xCoord * (22.0h * freqScale) - y * 7.6h + wrapPhase(tm, 2.05f) + layerPhase) * 0.28h * hang
        + sin(xCoord * (50.0h * freqScale) + y * 4.6h - wrapPhase(tm, 1.58f)) * 0.12h * hang;
    half skirtBillow = sin(xCoord * (13.5h * freqScale) - wrapPhase(tm, 1.80f) + y * 4.6h + layerPhase) * 0.38h * pow(y, 1.55h);

    half totalZ = headerPinchZ + mainDrapeZ + windSail + catenaryRipple + skirtBillow;
    half billow = clamp((windSail + skirtBillow) * 0.42h + 0.50h, 0.0h, 1.0h);
    return half3(totalZ, overlapLayers, billow);
}

// 双层纱分别计算折面、经纬纹理和背光。
static half4 shadeSheerLayer(
    half2 clothUV,
    constant ShieldUniforms& u,
    half motionScale,
    half freqScale,
    half layerPhase,
    half singlePlyAlpha,
    half foldedPlyAlpha,
    half3 L,
    half3 H,
    half3 sCol,
    half3 mCol,
    half3 lCol,
    half3 rimTint,
    texture2d<half> lut
) {
    half2 disp = curtainBreezeOffset(clothUV, u.clothTime, motionScale, half2(u.cursorPos), layerPhase, half(u.peekFraction));
    half3 cC = evaluateCurtainCloth(clothUV, u.clothTime, disp, freqScale, layerPhase, lut);
    float dHdx = dfdx(float(cC.x)) / max(0.00001f, abs(dfdx(float(clothUV.x))));
    float dHdy = dfdy(float(cC.x)) * u.resolution.y;
    half3 N = normalize(half3(half(-dHdx * 0.038f), half(-dHdy * 0.030f), 1.0h));

    half ndl = dot(N, L);
    half smoothLight = clamp(ndl * 0.5h + 0.5h, 0.0h, 1.0h);
    half grazing = clamp(1.0h - N.z, 0.0h, 1.0h);
    half grazingTurnback = smoothstep(0.08h, 0.56h, grazing);

    half silkFiberTex = lut.sample(silkLutSampler, float2(float(clothUV.x - disp.x), float(clothUV.y - disp.y))).r;

    // 折叠处有更多层纱，降低透射并加深折槽的自遮挡。
    half shadowTuck = clamp((1.0h - smoothLight) * (0.50h + 0.50h * grazingTurnback), 0.0h, 1.0h);
    half shade = saturate(smoothLight * 0.62h + cC.z * 0.14h + 0.04h - shadowTuck * 0.46h - 0.11h * cC.y);
    half3 col = mix(sCol, mCol, smoothstep(0.10h, 0.56h, shade));
    col = mix(col, lCol, smoothstep(0.50h, 0.90h, shade));

    // 高光跟随直射光。厚云和雾中只保留微弱的漫反射。
    half anisoSpec = pow(max(0.0h, 1.0h - abs(dot(normalize(half3(N.x, N.y * 0.22h, N.z)), L))), 4.0h) * 0.12h;
    half silkSpec = pow(max(0.0h, dot(N, H)), 16.0h) * 0.15h + anisoSpec;
    half directH = half(u.direct);
    half litRim = grazingTurnback * smoothstep(0.28h, 0.88h, smoothLight) * (0.28h + 0.26h * directH);
    col = mix(col, rimTint, litRim);
    col += half3(u.sunColor.rgb) * silkSpec * (0.16h + 0.40h * directH);

    col *= mix(0.955h, 1.045h, silkFiberTex);

    // 这里的 alpha 只用于两层纱与天光的混合，桌面仅从两片纱之间露出。
    half clothPly = clamp(cC.y * 0.54h + grazingTurnback * 0.72h + shadowTuck * 0.24h + (silkFiberTex - 0.5h) * 0.05h, 0.0h, 1.0h);
    half layerAlpha = mix(singlePlyAlpha, foldedPlyAlpha, clothPly);
    layerAlpha = mix(layerAlpha, min(0.82h, layerAlpha + 0.12h * cC.y), 1.0h - smoothstep(0.0h, 0.07h, clothUV.y));

    return half4(col, clamp(layerAlpha, 0.0h, 0.85h));
}

fragment half4 sheerSilkFragment(
    VertexOut in [[stage_in]],
    constant ShieldUniforms& u [[buffer(0)]],
    texture2d<half> sky [[texture(1)]],
    texture2d<half> lut [[texture(2)]]
) {
    float2 uv = in.uv;

    // 两侧顶端仍挂在滑轨上。内缘羽化向开口内收，任意高度的开口都不超过半屏。
    float sweep = 0.74f + 0.26f * smoothstep(0.0f, 0.66f, uv.y);
    float halfGap = min(0.25f, u.peekFraction * 0.5f) * sweep * u.reveal;
    float centerDist = abs(uv.x - 0.5f);
    // 幕帘中央已完全拉开的透视缝直接早退，避免双层布料计算。
    if (halfGap > 0.016f && centerDist < halfGap - 0.015f) {
        half3 light = sky.sample(windowSamplerH, uv).rgb;
        return half4(light * 0.03h, 0.03h);
    }

    half motionScale = half(0.86f * u.crosswind + 0.11f * u.wind * sin(float(wrapPhase(u.clothTime, 0.54f))));
    float wing = max(0.0f, centerDist - halfGap) / (1.0f - 2.0f * halfGap);
    half2 clothUV = half2(0.5h + half(sign(uv.x - 0.5f) * wing), half(uv.y));

    half3 L = normalize(half3(half((u.lightPos.x - 0.5f) * 2.5f), half(u.lightPos.y - 0.6f), 0.61h));
    half3 H = normalize(L + half3(0.0h, 0.0h, 1.0h));
    half gold = half(u.goldenFactor);
    half day = half(u.dayFactor);
    half3 sCol = mix(half3(0.09h, 0.14h, 0.23h), mix(half3(0.36h, 0.39h, 0.46h), half3(0.50h, 0.36h, 0.30h), gold * 0.82h), day);
    half3 mCol = mix(half3(0.28h, 0.38h, 0.53h), mix(half3(0.74h, 0.74h, 0.75h), half3(0.80h, 0.68h, 0.59h), gold * 0.78h), day);
    half3 lCol = mix(half3(0.68h, 0.79h, 0.94h), mix(half3(0.92h, 0.90h, 0.87h), half3(0.94h, 0.86h, 0.76h), gold * 0.76h), day);
    half3 rimTint = mix(half3(0.78h, 0.88h, 0.99h), mix(half3(1.0h, 0.997h, 0.993h), half3(u.sunColor.rgb), gold * 0.50h), day);

    // 经纬纹理随纱帘收拢，纱后天光保持在原来的屏幕坐标。
    half4 backLayer = shadeSheerLayer(clothUV, u, motionScale, 0.72h, 2.40h, 0.22h, 0.52h, L, H, sCol, mCol, lCol, rimTint, lut);
    half4 frontLayer = shadeSheerLayer(clothUV, u, motionScale, 1.0h, 0.0h, 0.30h, 0.72h, L, H, sCol, mCol, lCol, rimTint, lut);

    half outAlpha = frontLayer.a + backLayer.a * (1.0h - frontLayer.a);
    half3 outRGB = (frontLayer.rgb * frontLayer.a + backLayer.rgb * backLayer.a * (1.0h - frontLayer.a)) / max(0.001h, outAlpha);
    // 云量增厚时白纱漫射柔和微凉
    half3 overcastTint = mix(half3(0.14h, 0.19h, 0.28h), half3(0.59h, 0.65h, 0.72h), day);
    outRGB = mix(outRGB, overcastTint, smoothstep(0.45h, 1.0h, half(u.clouds)) * 0.18h);
    // 顶部暗装窗帘槽柔和微影
    outRGB *= mix(0.76h, 1.0h, smoothstep(0.0h, 0.06h, half(uv.y)));
    half3 light = sky.sample(windowSamplerH, uv).rgb;
    half3 silk = mix(light, outRGB, 0.32h + outAlpha * 0.54h);
    silk *= 0.91h + day * (0.055h - 0.055h * half(u.direct)) - 0.10h * outAlpha * outAlpha;
    // 直射光固定在窗外，拉动白纱只改变经过的织物厚度。
    float2 toSun = (uv - u.lightPos) * float2(u.resolution.x / u.resolution.y, 1.0f);
    half diffuseSun = half(exp(-dot(toSun, toSun) * 4.5f)) * half(u.direct) * (1.0h - outAlpha);
    silk += half3(1.0h, 0.77h, 0.46h) * half3(u.sunColor.rgb) * diffuseSun * 0.28h;
    half opening = half(1.0f - smoothstep(halfGap - 0.007f, halfGap, centerDist));
    half hem = half(exp(-abs(centerDist - halfGap) * 235.0f) * smoothstep(0.001f, 0.02f, halfGap));
    silk = silk * (1.0h - hem * 0.17h) + half3(u.sunColor.rgb) * hem * 0.074h;
    // 按亮度压缩高光，避免正午透射光把受光面的织纹抹平。
    half peak = max(silk.r, max(silk.g, silk.b));
    half shoulder = max(0.0h, peak - 0.66h);
    silk *= (peak - shoulder + 0.22h * (1.0h - exp(-shoulder / 0.22h))) / max(0.001h, peak);
    half a = 1.0h - 0.97h * opening;
    return half4(saturate(silk) * a, a);
}

// 每片长虹玻璃绕竖直中轴旋转。正面投影为 cos θ，侧壁投影随 sin θ 显露。
fragment float4 flutedGlassFragment(
    VertexOut in [[stage_in]],
    constant ShieldUniforms& u [[buffer(0)]],
    constant float* angles [[buffer(1)]],
    texture2d<float> sky [[texture(1)]]
) {
    float2 uv = in.uv;
    float column = uv.x * float(u.slatCount);
    float angle = angles[min(uint(column), u.slatCount - 1)];
    float sn = sin(angle), cs = cos(angle);
    float x = 2.0 * fract(column) - 1.0;
    float aa = 2.0 * float(u.slatCount) / u.resolution.x;
    float thickness = 0.085;
    float edge = cs + thickness * abs(sn);
    float gap = smoothstep(edge - 0.5 * aa, edge + 0.5 * aa, abs(x)) * smoothstep(0.0, aa, 1.0 - edge);
    float face = clamp((x + thickness * sn) / cs, -1.0, 1.0);
    float side = smoothstep(cs - aa, cs + aa, abs(x + thickness * sn)) * smoothstep(0.0, 0.3, abs(sn));

    // 随片面旋转的弧面法线同时决定折射、菲涅耳反射和细窄的边缘高光。
    float normalAngle = asin(face * 0.87) - angle;
    float nx = sin(normalAngle);
    float nz = max(0.01, cos(normalAngle));
    float fresnel = 0.04 + 0.96 * pow(1.0 - nz, 4.0);
    float aspect = u.resolution.x / u.resolution.y;
    float2 bend = float2((0.055 * nx + 0.014 * sn) / aspect, 0.009 * nx);
    float3 transmitted = sky.sample(windowSampler, uv - bend).rgb;
    float3 reflected = sky.sample(windowSampler, float2(uv.x + 1.8 * bend.x, 0.82 - uv.y * 0.71)).rgb;
    float3 tint = mix(float3(0.037, 0.068, 0.132), float3(0.56, 0.68, 0.78), u.dayFactor);
    tint = mix(tint, float3(0.66, 0.41, 0.24), u.goldenFactor * 0.76);
    float3 col = mix(transmitted, tint, 0.30 + 0.12 * u.frost);
    col = mix(col, reflected, fresnel * 0.65);
    float lightX = (u.lightPos.x - uv.x) * 1.25;
    float groove = smoothstep(0.68, 1.0, abs(face));
    float shadow = 0.91 - 0.27 * groove + 0.14 * nx * lightX - 0.12 * abs(sn);
    col *= shadow;

    float3 L = normalize(float3(lightX, (u.lightPos.y - uv.y) * 0.58, 0.82));
    float3 H = normalize(L + float3(0, 0, 1));
    float glint = pow(saturate(nx * H.x + nz * H.z), 96.0);
    float bounce = exp(-abs(face + 0.44 + lightX * 0.22 - sn * 0.56) * 11.0);
    float rim = exp(-abs(abs(face) - 0.87) * 35.0);
    float3 reflection = mix(u.ambient.rgb, u.sunColor.rgb, 0.27 + 0.67 * u.direct);
    col += reflection * (glint * (0.14 + 0.48 * u.direct) + bounce * 0.14 + rim * 0.26);
    col = mix(col, tint * 0.39 + reflected * 0.13, side);
    col += reflection * abs(sn) * exp(-abs(abs(x) - edge) * 26.0) * 0.64;
    col += (hash21(floor(in.position.xy)) - 0.5) * 0.008;
    float a = 1.0 - 0.97 * gap * u.reveal;
    return float4(softHighlightRolloff(col) * a, a);
}
"""# + rainWindowOptics
}

// MARK: - Metal 设备资源缓存（按 GPU 设备复用 MTLLibrary、CommandQueue、管线、白纱 LUT 与共享天空贴图）

private struct SkyRenderSnapshot {
    let dayFactor: Float
    let goldenFactor: Float
    let clouds: Float
    let fog: Float
    let direct: Float
    let rain: Float
    let snowfall: Float
    let lightPos: SIMD2<Float>
    let sunColor: SIMD3<Float>
    let ambient: SIMD3<Float>
    let drift: Float

    init(from u: ShieldUniforms) {
        dayFactor = u.dayFactor
        goldenFactor = u.goldenFactor
        clouds = u.clouds
        fog = u.fog
        direct = u.direct
        rain = u.rain
        snowfall = u.snowfall
        lightPos = u.lightPos
        sunColor = SIMD3(u.sunColor.x, u.sunColor.y, u.sunColor.z)
        ambient = SIMD3(u.ambient.x, u.ambient.y, u.ambient.z)
        drift = u.drift
    }

    func matches(_ other: SkyRenderSnapshot) -> Bool {
        abs(dayFactor - other.dayFactor) < 0.003 &&
            abs(goldenFactor - other.goldenFactor) < 0.003 &&
            abs(clouds - other.clouds) < 0.004 &&
            abs(fog - other.fog) < 0.004 &&
            abs(direct - other.direct) < 0.004 &&
            abs(rain - other.rain) < 0.001 &&
            abs(snowfall - other.snowfall) < 0.001 &&
            simd_length_squared(lightPos - other.lightPos) < 0.00001 &&
            simd_length_squared(sunColor - other.sunColor) < 0.000025 &&
            simd_length_squared(ambient - other.ambient) < 0.000025 &&
            abs(drift - other.drift) < 0.08
    }
}

private final class SharedSkyState: @unchecked Sendable {
    static let width = 720
    static let height = 450

    let texture: MTLTexture
    private let lock = NSLock()
    private var lastSnapshot: SkyRenderSnapshot?
    private var lastShaderTime: Float = -.greatestFiniteMagnitude
    private var lastWallTime: CFTimeInterval = 0

    init?(device: MTLDevice, pixelFormat: MTLPixelFormat) {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: Self.width,
            height: Self.height,
            mipmapped: false
        )
        desc.storageMode = .private
        desc.usage = [.shaderRead, .renderTarget]
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        texture = tex
    }

    /// 晴朗/无降水时限频至 5 FPS 并在多屏间共享同一张 720×450 天空贴图；雨雪天保持实时更新。
    func shouldRenderAndClaim(uniforms u: ShieldUniforms, now: CFTimeInterval) -> Bool {
        let snapshot = SkyRenderSnapshot(from: u)
        let isDrySky = u.rain <= 0.001 && u.snowfall <= 0.001
        return lock.withLock {
            if let last = lastSnapshot, snapshot.matches(last) {
                let shaderDelta = abs(u.time - lastShaderTime)
                let wallDelta = now - lastWallTime
                if isDrySky {
                    if shaderDelta < 0.20 && wallDelta < 0.20 {
                        return false
                    }
                } else {
                    // 多屏同帧共享雨雪天空，单屏连续渲染（包括离屏测试）不跳过
                    if shaderDelta < 0.008 && wallDelta < 0.012 {
                        return false
                    }
                }
            }
            lastSnapshot = snapshot
            lastShaderTime = u.time
            lastWallTime = now
            return true
        }
    }
}

private final class MetalDeviceBaseResources: @unchecked Sendable {
    let library: MTLLibrary
    let commandQueue: MTLCommandQueue
    let fogComputePipeline: MTLComputePipelineState
    let bakeSilkLUTPipeline: MTLComputePipelineState
    let bakeRainStaticPipeline: MTLComputePipelineState
    let silkLUT: MTLTexture

    init(device: MTLDevice) throws {
        guard let queue = device.makeCommandQueue() else {
            throw NSError(domain: "CicadaMetal", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create MTLCommandQueue"])
        }
        let lib = try device.makeLibrary(source: MetalPrivacyShieldShaders.source, options: nil)
        guard let fogFn = lib.makeFunction(name: "fogStepKernel"),
              let bakeSilkFn = lib.makeFunction(name: "bakeSilkFabricLUT"),
              let bakeRainFn = lib.makeFunction(name: "bakeRainStaticMap")
        else {
            throw NSError(domain: "CicadaMetal", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing required Metal compute kernel"])
        }
        let fogPipe = try device.makeComputePipelineState(function: fogFn)
        let bakeSilkPipe = try device.makeComputePipelineState(function: bakeSilkFn)
        let bakeRainPipe = try device.makeComputePipelineState(function: bakeRainFn)

        let lutDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: 512,
            height: 512,
            mipmapped: false
        )
        lutDesc.storageMode = .private
        lutDesc.usage = [.shaderRead, .shaderWrite]
        guard let lut = device.makeTexture(descriptor: lutDesc),
              let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeComputeCommandEncoder()
        else {
            throw NSError(domain: "CicadaMetal", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate or bake silk LUT"])
        }
        enc.setComputePipelineState(bakeSilkPipe)
        enc.setTexture(lut, index: 0)
        enc.dispatchThreadgroups(
            MTLSize(width: 512 / 16, height: 512 / 16, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1)
        )
        enc.endEncoding()
        cmd.commit()

        library = lib
        commandQueue = queue
        fogComputePipeline = fogPipe
        bakeSilkLUTPipeline = bakeSilkPipe
        bakeRainStaticPipeline = bakeRainPipe
        silkLUT = lut
    }
}

private final class MetalFormatPipelines: @unchecked Sendable {
    let skyPipeline: MTLRenderPipelineState
    let snowPipeline: MTLRenderPipelineState
    let sheerPipeline: MTLRenderPipelineState
    let flutedPipeline: MTLRenderPipelineState
    let rainPipeline: MTLRenderPipelineState
    let beadPipeline: MTLRenderPipelineState
    let sharedSky: SharedSkyState

    init(device: MTLDevice, library: MTLLibrary, pixelFormat: MTLPixelFormat) throws {
        func pipeline(_ fragment: String, vertex: String = "fullscreenVertex", blending: Bool) throws -> MTLRenderPipelineState {
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = library.makeFunction(name: vertex)
            desc.fragmentFunction = library.makeFunction(name: fragment)
            let target = desc.colorAttachments[0]!
            target.pixelFormat = pixelFormat
            target.isBlendingEnabled = blending
            if blending {
                target.rgbBlendOperation = .add
                target.alphaBlendOperation = .add
                target.sourceRGBBlendFactor = .sourceAlpha
                target.destinationRGBBlendFactor = .oneMinusSourceAlpha
                target.sourceAlphaBlendFactor = .one
                target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try device.makeRenderPipelineState(descriptor: desc)
        }

        skyPipeline = try pipeline("skyFragment", blending: false)
        snowPipeline = try pipeline("snowFragment", vertex: "snowVertex", blending: true)
        sheerPipeline = try pipeline("sheerSilkFragment", blending: false)
        flutedPipeline = try pipeline("flutedGlassFragment", blending: false)
        rainPipeline = try pipeline("rainFogFragment", blending: false)
        beadPipeline = try pipeline("beadFragment", vertex: "beadVertex", blending: true)
        guard let sky = SharedSkyState(device: device, pixelFormat: pixelFormat) else {
            throw NSError(domain: "CicadaMetal", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate shared sky texture"])
        }
        sharedSky = sky
    }
}

private struct MetalPipelineBundle: @unchecked Sendable {
    let base: MetalDeviceBaseResources
    let format: MetalFormatPipelines
}

private final class MetalShaderLibraryCache: @unchecked Sendable {
    private struct FormatKey: Hashable {
        let registryID: UInt64
        let pixelFormatRawValue: UInt
    }

    static let shared = MetalShaderLibraryCache()
    private let lock = NSLock()
    private var baseByDevice: [UInt64: MetalDeviceBaseResources] = [:]
    private var formatPipelines: [FormatKey: MetalFormatPipelines] = [:]

    func isWarmedUp(for device: MTLDevice, pixelFormat: MTLPixelFormat) -> Bool {
        let fKey = FormatKey(registryID: device.registryID, pixelFormatRawValue: pixelFormat.rawValue)
        return lock.withLock {
            baseByDevice[device.registryID] != nil && formatPipelines[fKey] != nil
        }
    }

    func resources(for device: MTLDevice, pixelFormat: MTLPixelFormat) throws -> MetalPipelineBundle {
        let devKey = device.registryID
        let fKey = FormatKey(registryID: devKey, pixelFormatRawValue: pixelFormat.rawValue)
        // 串行化单设备首次编译与管线构建，确保后台预热与主线程首次开帘不会重复编译同一份 MSL。
        return try lock.withLock {
            let base: MetalDeviceBaseResources
            if let cachedBase = baseByDevice[devKey] {
                base = cachedBase
            } else {
                let created = try MetalDeviceBaseResources(device: device)
                baseByDevice[devKey] = created
                base = created
            }

            let format: MetalFormatPipelines
            if let cachedFormat = formatPipelines[fKey] {
                format = cachedFormat
            } else {
                let created = try MetalFormatPipelines(device: device, library: base.library, pixelFormat: pixelFormat)
                formatPipelines[fKey] = created
                format = created
            }
            return MetalPipelineBundle(base: base, format: format)
        }
    }
}

// MARK: - Metal 渲染协调器

public final class MetalPrivacyShieldRenderer: NSObject, MTKViewDelegate {
    public let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let skyPipeline: MTLRenderPipelineState
    private let snowPipeline: MTLRenderPipelineState
    private let sharedSky: SharedSkyState
    private let sheerPipeline: MTLRenderPipelineState
    private let flutedPipeline: MTLRenderPipelineState
    private let rainPipeline: MTLRenderPipelineState
    private let beadPipeline: MTLRenderPipelineState
    private let fogComputePipeline: MTLComputePipelineState
    private let bakeRainStaticPipeline: MTLComputePipelineState
    private let silkLUT: MTLTexture
    private var fogTexA: MTLTexture?
    private var fogTexB: MTLTexture?
    private var rainStaticMap: MTLTexture?
    private var rainStaticAspect: Float = 0
    private var liveDroplets: [PhysicsDroplet] = []

    public let physicsWorld = PrivacyShieldPhysicsWorld(dropletCount: 310, snowCount: 360)
    public var activeTheme: PrivacyShieldTheme = .sheerSilk {
        didSet {
            if activeTheme != oldValue {
                resetInteraction()
                if activeTheme != .rainFog {
                    releaseRainFogResources()
                }
            }
        }
    }
    public var solarSlot: SolarSlot = .auto
    public var environment = ShieldEnvironment(.clock)
    public var allowsDesktopReveal = false {
        didSet { if !allowsDesktopReveal && oldValue { resetInteraction() } }
    }
    public var peekFraction: Float = 0
    public var cursorPos: SIMD2<Float> = [-1, -1] {
        didSet {
            if cursorPos.x != oldValue.x && activeTheme == .flutedGlass {
                if oldValue.x < 0 { slats.begin(at: cursorPos.x) }
                pendingMotion = true
            }
        }
    }
    private var pendingMotion = false
    public var reduceMotion = false
    public var isDisplayPaused = false

    fileprivate var slats = GlassSlats()
    private var opening: Float = 0
    private var openingVelocity: Float = 0
    private var atmosphere: CircadianAtmosphere?
    private var atmosphereTransitioning = false
    private var drift: Float = 0
    private var clothTime: Float = 0
    private var pendingWipes: [SIMD4<Float>] = []
    private let recondenseDuration: Float = 4.2
    private var wipeRemaining: Float = 0
    private var trailFadeRemaining: Float = 0
    private var fogSettled = false
    private var isRestoringMist = false
    private var pendingClearWipes = false
    private var pendingClearAllFog = true
    private var needsPrime = true
    private var lastFrameTimestamp: CFTimeInterval = CACurrentMediaTime()
    private var elapsedTime: Float = 0
    fileprivate var onRevealChanged: ((Bool) -> Void)?
    private var revealing = false
    private var isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    private var powerStateObserver: NSObjectProtocol?

    // 测试可观测状态
    var hasAllocatedFogTextures: Bool { fogTexA != nil && fogTexB != nil }
    var hasAllocatedRainStaticMap: Bool { rainStaticMap != nil }
    private(set) var lastFrameSkippedFogCompute = false

    /// 在应用启动后于低优先级后台队列预编译 MSL 着色器、创建管线并烘焙白纱 LUT，避免首次开帘阻塞主线程。
    public static func warmUpAsync(pixelFormat: MTLPixelFormat = .bgra8Unorm) {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        if MetalShaderLibraryCache.shared.isWarmedUp(for: device, pixelFormat: pixelFormat) { return }
        DispatchQueue.global(qos: .utility).async {
            _ = try? MetalShaderLibraryCache.shared.resources(for: device, pixelFormat: pixelFormat)
        }
    }

    static func isWarmedUp(for device: MTLDevice, pixelFormat: MTLPixelFormat = .bgra8Unorm) -> Bool {
        MetalShaderLibraryCache.shared.isWarmedUp(for: device, pixelFormat: pixelFormat)
    }

    /// 按材质光学特性选择自适应渲染分辨率：长虹玻璃保持原生 Retina 锐利竖纹；柔光白纱与雾面雨窗使用逻辑 1x（上限 2560×1440）。
    public static func targetDrawableSize(
        forBoundsSize boundsSize: CGSize,
        backingScaleFactor: CGFloat,
        theme: PrivacyShieldTheme
    ) -> CGSize {
        let safeW = max(1, boundsSize.width)
        let safeH = max(1, boundsSize.height)
        let scale = max(1, backingScaleFactor)
        switch theme {
        case .flutedGlass:
            return CGSize(
                width: max(1, (safeW * scale).rounded()),
                height: max(1, (safeH * scale).rounded())
            )
        case .sheerSilk, .rainFog:
            let maxWidth: CGFloat = 2560
            let maxHeight: CGFloat = 1440
            let fit = min(1, min(maxWidth / safeW, maxHeight / safeH))
            return CGSize(
                width: max(1, (safeW * fit).rounded()),
                height: max(1, (safeH * fit).rounded())
            )
        }
    }

    private func resetInteraction() {
        revealing = false
        peekFraction = 0
        opening = 0
        openingVelocity = 0
        cursorPos = [-1, -1]
        slats = GlassSlats()
        pendingMotion = false
        triggerFullRecondense()
    }

    private func releaseRainFogResources() {
        fogTexA = nil
        fogTexB = nil
        rainStaticMap = nil
        rainStaticAspect = 0
        trailFadeRemaining = 0
        fogSettled = false
        pendingClearAllFog = true
        needsPrime = true
    }

    func resetFrameClock() {
        lastFrameTimestamp = CACurrentMediaTime()
    }

    fileprivate var needsAnimation: Bool {
        !reduceMotion || slats.moving || wipeRemaining > 0 || (opening > 0 && peekFraction == 0)
    }

    var preferredFPS: Int {
        let lowPower = isLowPowerMode
        if pendingMotion || slats.moving || peekFraction > 0 || opening > 0 || !pendingWipes.isEmpty || isRestoringMist {
            return lowPower ? 30 : 60
        }
        if activeTheme == .sheerSilk || (atmosphere?.rain ?? 0) > 0.01 || (atmosphere?.snowfall ?? 0) > 0.01 {
            return lowPower ? 15 : 30
        }
        if activeTheme == .rainFog { return lowPower ? 10 : 24 }
        if atmosphereTransitioning { return lowPower ? 10 : 24 }
        return 1
    }

    public init?(device: MTLDevice, pixelFormat: MTLPixelFormat = .bgra8Unorm) {
        self.device = device
        do {
            let bundle = try MetalShaderLibraryCache.shared.resources(for: device, pixelFormat: pixelFormat)
            commandQueue = bundle.base.commandQueue
            fogComputePipeline = bundle.base.fogComputePipeline
            bakeRainStaticPipeline = bundle.base.bakeRainStaticPipeline
            silkLUT = bundle.base.silkLUT
            skyPipeline = bundle.format.skyPipeline
            snowPipeline = bundle.format.snowPipeline
            sharedSky = bundle.format.sharedSky
            sheerPipeline = bundle.format.sheerPipeline
            flutedPipeline = bundle.format.flutedPipeline
            rainPipeline = bundle.format.rainPipeline
            beadPipeline = bundle.format.beadPipeline
        } catch {
            NSLog("Cicada Metal: %@", String(describing: error))
            return nil
        }

        super.init()
        liveDroplets.reserveCapacity(320)
        powerStateObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            let enabled = ProcessInfo.processInfo.isLowPowerModeEnabled
            DispatchQueue.main.async { [weak self] in
                self?.isLowPowerMode = enabled
            }
        }
    }

    deinit {
        if let powerStateObserver {
            NotificationCenter.default.removeObserver(powerStateObserver)
        }
    }

    public func stampWipe(from prev: SIMD2<Float>, to curr: SIMD2<Float>) {
        guard allowsDesktopReveal, activeTheme == .rainFog else { return }
        pendingWipes.append(SIMD4(prev.x, prev.y, curr.x, curr.y))
        // 一帧内收到过多采样时，优先合并最平直的相邻线段，保留起笔、转角和笔尾。
        if pendingWipes.count > 32 {
            var remove = 0
            var leastBend = Float.infinity
            for i in 1..<pendingWipes.count {
                let a = pendingWipes[i - 1], b = pendingWipes[i]
                guard a.highHalf == b.lowHalf else { continue }
                let bend = simd_length_squared((a.highHalf - a.lowHalf) - (b.highHalf - b.lowHalf))
                if bend < leastBend {
                    leastBend = bend
                    remove = i
                }
            }
            if remove > 0 { pendingWipes[remove - 1].highHalf = pendingWipes[remove].highHalf }
            pendingWipes.remove(at: remove)
        }
        wipeRemaining = recondenseDuration
        fogSettled = false
        isRestoringMist = false
    }

    public func triggerFullRecondense(animated: Bool = false) {
        // 主动恢复时加快凝结。身份验证、会话中断和材质切换必须在下一帧立即收起。
        if animated && wipeRemaining > 0 {
            isRestoringMist = true
            fogSettled = false
            return
        }
        isRestoringMist = false
        pendingWipes.removeAll()
        wipeRemaining = 0
        pendingClearWipes = true
        fogSettled = false
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    public func draw(in view: MTKView) {
        let isOccluded = view.window.map { !$0.occlusionState.contains(.visible) } ?? false
        if isDisplayPaused || isOccluded {
            if !view.isPaused {
                view.isPaused = true
            }
            return
        }
        guard let command = commandQueue.makeCommandBuffer(),
              let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable else { return }
        let now = CACurrentMediaTime()
        let dt = Float(min(now - lastFrameTimestamp, 5))
        lastFrameTimestamp = now
        // 全部三套主题直接输出预乘结果，无需先清空整张离屏缓冲再执行源混合。
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard encodeFrame(into: command, pass: pass, dt: dt, width: Float(view.bounds.width)) else { return }
        let glassOpen = slats.hasGap || (revealing && slats.moving)
        let reveal = allowsDesktopReveal && (opening > 0 || glassOpen || wipeRemaining > 0)
        if reveal != revealing {
            revealing = reveal
            drawable.addPresentedHandler { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self, self.revealing == reveal else { return }
                    self.onRevealChanged?(reveal)
                }
            }
        }
        command.present(drawable)
        command.commit()
        let targetFPS = preferredFPS
        if view.preferredFramesPerSecond != targetFPS {
            view.preferredFramesPerSecond = targetFPS
        }
        if view.isPaused == needsAnimation {
            view.enableSetNeedsDisplay = !needsAnimation
            view.isPaused = !needsAnimation
        }
    }

    @discardableResult
    public func renderOffscreen(
        into texture: MTLTexture,
        clearColor: MTLClearColor = MTLClearColor(red: 0.84, green: 0.84, blue: 0.85, alpha: 1),
        dt: Float = 1.0 / 60
    ) -> Bool {
        guard let command = commandQueue.makeCommandBuffer() else { return false }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].clearColor = clearColor
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard encodeFrame(into: command, pass: pass, dt: dt, width: Float(texture.width)) else { return false }
        command.commit()
        command.waitUntilCompleted()
        return command.status == .completed
    }

    private func encodeFrame(into command: MTLCommandBuffer, pass: MTLRenderPassDescriptor, dt: Float, width: Float) -> Bool {
        guard let target = pass.colorAttachments[0].texture else { return false }
        let size = SIMD2<Float>(Float(target.width), Float(target.height))
        let aspect = size.x / size.y
        let delta = reduceMotion ? 0 : min(max(dt, 0), 0.20)
        elapsedTime += delta
        let date = Date()
        let sample = CircadianAtmosphere.compute(date: date, slotOverride: solarSlot, environment: environment, elapsed: elapsedTime)
        let sky = reduceMotion ? sample : (atmosphere?.interpolated(toward: sample, dt: delta) ?? sample)
        atmosphereTransitioning = !reduceMotion && (
            abs(sky.dayFactor - sample.dayFactor) > 0.002 ||
            abs(sky.goldenFactor - sample.goldenFactor) > 0.002 ||
            abs(sky.clouds - sample.clouds) > 0.003 ||
            abs(sky.fog - sample.fog) > 0.003 ||
            abs(sky.frost - sample.frost) > 0.003 ||
            abs(sky.direct - sample.direct) > 0.003
        )
        atmosphere = sky
        // 积分风速，观测更新不改变之前累积的云层位置和布料相位。
        drift += delta * sky.crosswind
        clothTime += delta * (0.36 + sky.wind * 0.85)

        if activeTheme == .flutedGlass {
            let x = allowsDesktopReveal && (0...1).contains(cursorPos.x) ? cursorPos.x : nil
            slats.step(width: width, pointerX: x, dt: dt, reduceMotion: reduceMotion)
            pendingMotion = false
        }
        if activeTheme == .sheerSilk && allowsDesktopReveal {
            advanceSilk(dt: min(dt, 0.05))
        }

        var u = ShieldUniforms(
            resolution: size, time: elapsedTime, wind: sky.wind, lightPos: sky.lightPos, dayFactor: sky.dayFactor,
            goldenFactor: sky.goldenFactor, snowfall: sky.snowfall, peekFraction: opening, cursorPos: cursorPos,
            crosswind: sky.crosswind, drift: drift, frost: sky.frost, direct: sky.direct, sunColor: SIMD4(sky.sunColor, 1),
            wetness: sky.wetness, mist: sky.mist, rain: sky.rain, clouds: sky.clouds, ambient: SIMD4(sky.ambientColor, 1),
            fog: sky.fog, slatCount: UInt32(slats.angles.count), reveal: allowsDesktopReveal ? 1 : 0, clothTime: clothTime
        )
        let uniformSize = MemoryLayout<ShieldUniforms>.stride
        lastFrameSkippedFogCompute = false
        if activeTheme == .rainFog || sky.snowfall > 0.001 {
            if activeTheme == .rainFog && needsPrime && sky.wetness > 0.12 {
                physicsWorld.prime(aspect: aspect, rain: sky.rain, wetness: sky.wetness, crosswind: sky.crosswind)
                needsPrime = false
            } else {
                physicsWorld.step(dt: delta, time: elapsedTime, windStrength: sky.wind, aspect: aspect,
                                  rain: sky.rain, wetness: activeTheme == .rainFog ? sky.wetness : 0,
                                  snowfall: sky.snowfall > 0.001, crosswind: sky.crosswind)
            }
            if activeTheme == .rainFog {
                guard ensureRainFogTextures(into: command, targetWidth: target.width, targetHeight: target.height, aspect: aspect),
                      encodeHistory(into: command, dt: dt, aspect: aspect, sky: sky) else { return false }
            }
        }

        guard encodeSky(into: command, uniforms: &u),
              let enc = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        enc.setFragmentBytes(&u, length: uniformSize, index: 0)
        enc.setFragmentTexture(sharedSky.texture, index: 1)
        switch activeTheme {
        case .sheerSilk:
            enc.setRenderPipelineState(sheerPipeline)
            enc.setFragmentTexture(silkLUT, index: 2)
        case .flutedGlass:
            enc.setRenderPipelineState(flutedPipeline)
            slats.angles.withUnsafeBytes { enc.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
        case .rainFog:
            guard let fogTexA, let rainStaticMap else {
                enc.endEncoding()
                return false
            }
            enc.setRenderPipelineState(rainPipeline)
            enc.setFragmentTexture(fogTexA, index: 0)
            enc.setFragmentTexture(rainStaticMap, index: 2)
        }
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        if activeTheme == .rainFog && sky.wetness > 0.01 {
            liveDroplets.removeAll(keepingCapacity: true)
            for droplet in physicsWorld.droplets where droplet.radius > 0 {
                liveDroplets.append(droplet)
            }
            if !liveDroplets.isEmpty {
                enc.setRenderPipelineState(beadPipeline)
                enc.setVertexBytes(&u, length: uniformSize, index: 0)
                drawParticles(liveDroplets, encoder: enc)
            }
        }
        enc.endEncoding()
        return true
    }

    private func ensureRainFogTextures(
        into command: MTLCommandBuffer,
        targetWidth: Int,
        targetHeight: Int,
        aspect: Float
    ) -> Bool {
        if fogTexA == nil || fogTexB == nil {
            // 两个通道都是 0...1 的水膜厚度。仅在进入雨窗主题时按需分配，切出即释放。
            let fog = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Unorm, width: 1024, height: 640, mipmapped: false)
            fog.usage = [.shaderRead, .shaderWrite]
            fog.storageMode = .private
            guard let a = device.makeTexture(descriptor: fog), let b = device.makeTexture(descriptor: fog) else { return false }
            fogTexA = a
            fogTexB = b
            pendingClearAllFog = true
            fogSettled = false
        }

        let staticW = min(960, max(256, targetWidth / 2))
        let staticH = min(600, max(160, targetHeight / 2))
        let needsBake = rainStaticMap == nil
            || rainStaticMap?.width != staticW
            || rainStaticMap?.height != staticH
            || abs(rainStaticAspect - aspect) > 0.01
        if needsBake {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm,
                width: staticW,
                height: staticH,
                mipmapped: false
            )
            desc.storageMode = .private
            desc.usage = [.shaderRead, .shaderWrite]
            guard let tex = device.makeTexture(descriptor: desc),
                  let enc = command.makeComputeCommandEncoder() else { return false }
            var aspectUniform = aspect
            enc.setComputePipelineState(bakeRainStaticPipeline)
            enc.setTexture(tex, index: 0)
            enc.setBytes(&aspectUniform, length: MemoryLayout<Float>.stride, index: 0)
            enc.dispatchThreadgroups(
                MTLSize(width: (staticW + 15) / 16, height: (staticH + 15) / 16, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1)
            )
            enc.endEncoding()
            rainStaticMap = tex
            rainStaticAspect = aspect
        }
        return true
    }

    // 临界阻尼的滑轨。手在拉时迅速跟随，松手后保留速度，平缓回到中线且不越过限位。
    private func advanceSilk(dt: Float) {
        let target = min(0.5, max(0, peekFraction))
        let rate: Float = target > 0 ? 46 : (reduceMotion ? 22 : 11)
        let offset = opening - target
        let impulse = openingVelocity + rate * offset
        let decay = exp(-rate * dt)
        opening = target + (offset + impulse * dt) * decay
        openingVelocity = (openingVelocity - rate * impulse * dt) * decay
        if (reduceMotion && target > 0) || (abs(target - opening) < 0.0005 && abs(openingVelocity) < 0.01) {
            opening = target
            openingVelocity = 0
        } else if opening <= 0 || opening >= 0.5 {
            opening = min(0.5, max(0, opening))
            openingVelocity = 0
        }
    }

    // 天空只绘制一次并按设备共享（720×450），晴朗无降水时限频至 5 FPS。雪花只覆盖自己的小矩形。
    private func encodeSky(into command: MTLCommandBuffer, uniforms u: inout ShieldUniforms) -> Bool {
        let now = CACurrentMediaTime()
        guard sharedSky.shouldRenderAndClaim(uniforms: u, now: now) else {
            return true
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = sharedSky.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let enc = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        enc.setRenderPipelineState(skyPipeline)
        enc.setFragmentBytes(&u, length: MemoryLayout<ShieldUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        if u.snowfall > 0.001 {
            enc.setRenderPipelineState(snowPipeline)
            enc.setVertexBytes(&u, length: MemoryLayout<ShieldUniforms>.stride, index: 0)
            drawParticles(physicsWorld.snowflakes, encoder: enc)
        }
        enc.endEncoding()
        return true
    }

    // Metal 每批复制少于 4 KB，避免 CPU 覆写仍在绘制的帧。
    private func drawParticles<T>(_ particles: [T], encoder: MTLRenderCommandEncoder) {
        particles.withUnsafeBufferPointer { buffer in
            for i in stride(from: 0, to: buffer.count, by: 96) {
                let count = min(96, buffer.count - i)
                encoder.setVertexBytes(buffer.baseAddress! + i, length: count * MemoryLayout<T>.stride, index: 1)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
            }
        }
    }

    private func encodeHistory(into command: MTLCommandBuffer, dt: Float, aspect: Float, sky: CircadianAtmosphere) -> Bool {
        guard let texA = fogTexA, let texB = fogTexB else { return false }
        let hasTrails = !physicsWorld.trails.isEmpty
        if hasTrails {
            trailFadeRemaining = 8.0
            fogSettled = false
        }
        // 无待处理擦拭、无水珠尾迹、无需清零且水雾已稳定时，直接跳过 1024×640 Compute Kernel。
        if fogSettled && !pendingClearAllFog && !pendingClearWipes && pendingWipes.isEmpty && !hasTrails && wipeRemaining <= 0 && trailFadeRemaining <= 0 {
            lastFrameSkippedFogCompute = true
            return true
        }

        guard let enc = command.makeComputeCommandEncoder() else { return false }
        enc.setComputePipelineState(fogComputePipeline)
        enc.setTexture(texA, index: 0)
        enc.setTexture(texB, index: 1)
        // 减少动态效果时仅在擦拭后短暂刷新内侧水汽。手动复雾也保留外侧湿道。
        // 冷湿玻璃上水汽凝结更快，太阳直晒时更慢。各段按自己被擦过的时间恢复。
        let condensation = 1 + sky.mist * 0.12 * (1 - sky.direct) + sky.frost * 0.06
        let elapsed = dt * (isRestoringMist ? 5 : condensation)
        if pendingWipes.isEmpty { wipeRemaining = max(0, wipeRemaining - elapsed) }
        if wipeRemaining == 0 { isRestoringMist = false }
        let trailDecay = reduceMotion ? 0 : dt * (1 + 0.60 * sky.direct + 0.32 * sky.wind) / 7.5
        if !hasTrails && trailDecay > 0 {
            trailFadeRemaining = max(0, trailFadeRemaining - dt * (1 + 0.60 * sky.direct + 0.32 * sky.wind))
        }
        let clearingAll = pendingClearAllFog
        var step = FogStepUniforms(
            aspect: aspect, wipeDecay: pendingClearWipes || wipeRemaining == 0 ? 1 : elapsed / recondenseDuration,
            trailDecay: trailDecay,
            clearAll: clearingAll ? 1 : 0, wipeCount: UInt32(pendingWipes.count),
            trailCount: UInt32(physicsWorld.trails.count)
        )
        enc.setBytes(&step, length: MemoryLayout<FogStepUniforms>.stride, index: 0)
        func bind<T>(_ strokes: [T], at index: Int) {
            if strokes.isEmpty {
                var empty = SIMD8<Float>.zero
                enc.setBytes(&empty, length: MemoryLayout.size(ofValue: empty), index: index)
                return
            }
            strokes.withUnsafeBytes {
                enc.setBytes($0.baseAddress!, length: $0.count, index: index)
            }
        }
        bind(pendingWipes, at: 1)
        bind(physicsWorld.trails, at: 2)
        enc.dispatchThreadgroups(
            MTLSize(width: texB.width / 16, height: texB.height / 16, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1)
        )
        enc.endEncoding()
        swap(&fogTexA, &fogTexB)
        let hadPendingWipes = !pendingWipes.isEmpty
        pendingWipes.removeAll(keepingCapacity: true)
        pendingClearWipes = false
        pendingClearAllFog = false
        if clearingAll && !hadPendingWipes && !hasTrails {
            trailFadeRemaining = 0
            fogSettled = true
        } else if !hadPendingWipes && !hasTrails && wipeRemaining <= 0 && (trailFadeRemaining <= 0 || reduceMotion) {
            fogSettled = true
        }
        return true
    }
}

fileprivate final class AdaptivePrivacyShieldMTKView: MTKView {
    weak var shieldRenderer: MetalPrivacyShieldRenderer?
    var activeTheme: PrivacyShieldTheme = .sheerSilk {
        didSet {
            if activeTheme != oldValue {
                updateAdaptiveDrawableSize()
            }
        }
    }
    var isSuspended = false {
        didSet {
            if isSuspended != oldValue {
                syncPlaybackState()
            }
        }
    }

    private var isScreensAsleep = false
    private var windowObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []

    override init(frame frameRect: CGRect, device: MTLDevice?) {
        super.init(frame: frameRect, device: device)
        autoResizeDrawable = false
        installWorkspaceObservers()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let windowObserver {
            NotificationCenter.default.removeObserver(windowObserver)
        }
        let ws = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            ws.removeObserver(observer)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateAdaptiveDrawableSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateAdaptiveDrawableSize()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let windowObserver {
            NotificationCenter.default.removeObserver(windowObserver)
            self.windowObserver = nil
        }
        if let window {
            windowObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.syncPlaybackState()
                }
            }
        }
        updateAdaptiveDrawableSize()
        syncPlaybackState()
    }

    func updateAdaptiveDrawableSize() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let target = MetalPrivacyShieldRenderer.targetDrawableSize(
            forBoundsSize: bounds.size,
            backingScaleFactor: scale,
            theme: activeTheme
        )
        if drawableSize != target {
            drawableSize = target
            if isPaused && !shouldPauseForVisibility {
                needsDisplay = true
            }
        }
    }

    private var shouldPauseForVisibility: Bool {
        let occluded = window.map { !$0.occlusionState.contains(.visible) } ?? false
        return isScreensAsleep || isSuspended || occluded
    }

    func syncPlaybackState() {
        guard let renderer = shieldRenderer else { return }
        let forcePause = shouldPauseForVisibility
        let wasDisplayPaused = renderer.isDisplayPaused
        renderer.isDisplayPaused = forcePause
        if forcePause {
            enableSetNeedsDisplay = false
            isPaused = true
            return
        }
        if wasDisplayPaused {
            renderer.resetFrameClock()
        }
        let still = !renderer.needsAnimation
        preferredFramesPerSecond = renderer.preferredFPS
        enableSetNeedsDisplay = still
        isPaused = still
        if still || wasDisplayPaused {
            needsDisplay = true
        }
    }

    func stopObservers() {
        if let windowObserver {
            NotificationCenter.default.removeObserver(windowObserver)
            self.windowObserver = nil
        }
        let ws = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            ws.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }

    private func installWorkspaceObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(ws.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isScreensAsleep = true
                self?.syncPlaybackState()
            }
        })
        workspaceObservers.append(ws.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isScreensAsleep = false
                self?.syncPlaybackState()
            }
        })
    }
}

struct MetalPrivacyShieldView: NSViewRepresentable {
    @ObservedObject var model: PrivacyShieldModel
    let pointer: PassthroughSubject<ShieldPointerEvent, Never>
    @Binding var isRevealing: Bool
    var reduceMotion: Bool
    var recondenseNonce: Int

    @MainActor
    final class Coordinator {
        var renderer: MetalPrivacyShieldRenderer?
        var subscription: AnyCancellable?
        var inputMode: PrivacyShieldInputMode = .inactive
        var lastRecondenseNonce = 0
        var dragOrigin: CGPoint?
        var lastWipe: SIMD2<Float>?

        // 逐笔交给渲染器，避免 SwiftUI 合并同一帧内的多次移动，导致快速擦拭时断线。
        fileprivate func handle(_ event: ShieldPointerEvent, in view: AdaptivePrivacyShieldMTKView, model: PrivacyShieldModel) {
            guard let renderer, renderer.allowsDesktopReveal, model.allowsDesktopReveal,
                  model.inputMode == inputMode, renderer.activeTheme == model.activeTheme else { return }
            let size = view.bounds.size
            guard size.width > 0, size.height > 0 else { return }
            func normalized(_ point: CGPoint) -> SIMD2<Float> {
                SIMD2(Float(min(1, max(0, point.x / size.width))), Float(min(1, max(0, point.y / size.height))))
            }
            switch event {
            case let .moved(point):
                guard model.activeTheme == .flutedGlass else { return }
                renderer.cursorPos = normalized(point)
            case let .pressed(point), let .dragged(point):
                if case .pressed = event {
                    dragOrigin = point
                    lastWipe = nil
                }
                guard let dragOrigin else { return }
                let position = normalized(point)
                switch model.activeTheme {
                case .sheerSilk:
                    renderer.peekFraction = min(0.5, Float(abs(point.x - dragOrigin.x) * 2 / size.width))
                    renderer.cursorPos = position
                case .flutedGlass:
                    if case .pressed = event { renderer.slats.begin(at: position.x) }
                    renderer.cursorPos = position
                case .rainFog:
                    renderer.stampWipe(from: lastWipe ?? position, to: position)
                    lastWipe = position
                    model.appendWipePoint(normalizedX: Double(position.x), normalizedY: Double(position.y))
                }
            case .released, .exited:
                dragOrigin = nil
                lastWipe = nil
                renderer.peekFraction = 0
                if case .exited = event { renderer.cursorPos = [-1, -1] }
            }
            if !renderer.isDisplayPaused {
                if view.isPaused { view.needsDisplay = true }
                if view.preferredFramesPerSecond != renderer.preferredFPS {
                    view.preferredFramesPerSecond = renderer.preferredFPS
                }
            }
        }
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
            fallback.layer?.backgroundColor = NSColor(calibratedWhite: 0.09, alpha: 1).cgColor
            return fallback
        }

        let mtkView = AdaptivePrivacyShieldMTKView(frame: .zero, device: device)
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        mtkView.wantsLayer = true
        mtkView.layer?.isOpaque = false
        mtkView.shieldRenderer = renderer
        mtkView.delegate = renderer
        renderer.onRevealChanged = { [binding = $isRevealing] in binding.wrappedValue = $0 }
        let coordinator = context.coordinator
        coordinator.renderer = renderer
        coordinator.subscription = pointer.sink { [weak coordinator, weak mtkView, weak model] event in
            guard let mtkView, let model else { return }
            coordinator?.handle(event, in: mtkView, model: model)
        }
        updateNSView(mtkView, context: context)
        return mtkView
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let renderer = context.coordinator.renderer, let view = nsView as? AdaptivePrivacyShieldMTKView else { return }
        syncRenderer(renderer, coordinator: context.coordinator)
        view.activeTheme = model.activeTheme
        view.isSuspended = model.inputMode == .suspended
        view.syncPlaybackState()
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        guard let view = nsView as? AdaptivePrivacyShieldMTKView else { return }
        view.stopObservers()
        view.isPaused = true
        view.delegate = nil
        view.shieldRenderer = nil
        coordinator.subscription = nil
        coordinator.renderer = nil
    }

    private func syncRenderer(_ renderer: MetalPrivacyShieldRenderer, coordinator: Coordinator) {
        // 输入途径变化时，结束上一段手势。
        if coordinator.inputMode != model.inputMode {
            coordinator.inputMode = model.inputMode
            renderer.allowsDesktopReveal = false
        }
        if !renderer.allowsDesktopReveal || !model.allowsDesktopReveal || renderer.activeTheme != model.activeTheme {
            coordinator.dragOrigin = nil
            coordinator.lastWipe = nil
        }
        renderer.activeTheme = model.activeTheme
        renderer.solarSlot = model.solarSlot
        renderer.allowsDesktopReveal = model.allowsDesktopReveal
        renderer.environment = model.environment
        renderer.reduceMotion = reduceMotion
        if recondenseNonce != coordinator.lastRecondenseNonce {
            coordinator.lastRecondenseNonce = recondenseNonce
            renderer.triggerFullRecondense(animated: true)
        }
    }
}
