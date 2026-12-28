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

// MARK: - 日照白纱

// 2D 流体微风场：顶部滑轨锚定垂直，中下段随窗外吹入的微风优雅向侧方大弧度飘扬、鼓荡浮动
static float2 curtainBreezeOffset(float2 uv, float t, float motionScale, float2 cursorPos, float layerPhase, float pull) {
    float tm = t;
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
    float contact = cursorWave * smoothstep(0.0, 0.12, pull);
    return float2(swayX * motionScale + contact, liftY * abs(motionScale));
}

// 3D 落地轻纱曲面：顶部挂钩自然捏褶 + 顺风斜飘扇形散开 + S 折回叠切边 + 斜向风帆涟漪
static float3 evaluateCurtainCloth(
    float2 clothUV,
    float t,
    float2 disp,
    float freqScale,
    float layerPhase
) {
    float tm = t;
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

// 双层纱分别计算折面、经纬纹理和背光。
static float4 shadeSheerLayer(
    float2 clothUV,
    constant ShieldUniforms& u,
    float motionScale,
    float freqScale,
    float layerPhase,
    float singlePlyAlpha,
    float foldedPlyAlpha
) {
    float2 disp = curtainBreezeOffset(clothUV, u.clothTime, motionScale, u.cursorPos, layerPhase, u.peekFraction);
    float3 cC = evaluateCurtainCloth(clothUV, u.clothTime, disp, freqScale, layerPhase);
    float dHdx = dfdx(cC.x) / max(0.00001, abs(dfdx(clothUV.x)));
    float dHdy = dfdy(cC.x) * u.resolution.y;
    float3 N = normalize(float3(-dHdx * 0.038, -dHdy * 0.030, 1.0));
    float3 V = float3(0.0, 0.0, 1.0);
    float3 L = normalize(float3((u.lightPos.x - 0.5) * 2.5, u.lightPos.y - 0.6, 0.61));
    float3 H = normalize(L + V);

    float ndl = dot(N, L);
    float smoothLight = clamp(ndl * 0.5 + 0.5, 0.0, 1.0);
    float grazing = clamp(1.0 - N.z, 0.0, 1.0);
    float grazingTurnback = smoothstep(0.08, 0.56, grazing);

    float2 fabricP = float2(clothUV.x - disp.x, clothUV.y - disp.y);
    float warpFiber = fbm(float2(fabricP.x * 115.0, fabricP.y * 5.2)) * 0.68
        + noise2D(float2(fabricP.x * 230.0, fabricP.y * 9.5)) * 0.32;
    float weftSlub = fbm(float2(fabricP.x * 7.5, fabricP.y * 82.0));
    float silkFiberTex = warpFiber * 0.68 + weftSlub * 0.32;

    float3 dayShadow = mix(float3(0.36, 0.39, 0.46), float3(0.50, 0.36, 0.30), u.goldenFactor * 0.82);
    float3 dayMid    = mix(float3(0.74, 0.74, 0.75), float3(0.80, 0.68, 0.59), u.goldenFactor * 0.78);
    float3 dayLight  = mix(float3(0.92, 0.90, 0.87), float3(0.94, 0.86, 0.76), u.goldenFactor * 0.76);

    float3 nightShadow = float3(0.09, 0.14, 0.23);
    float3 nightMid    = float3(0.28, 0.38, 0.53);
    float3 nightLight  = float3(0.68, 0.79, 0.94);

    float3 sCol = mix(nightShadow, dayShadow, u.dayFactor);
    float3 mCol = mix(nightMid, dayMid, u.dayFactor);
    float3 lCol = mix(nightLight, dayLight, u.dayFactor);

    // 折叠处有更多层纱，降低透射并加深折槽的自遮挡。
    float shadowTuck = clamp((1.0 - smoothLight) * (0.50 + 0.50 * grazingTurnback), 0.0, 1.0);
    float shade = saturate(smoothLight * 0.62 + cC.z * 0.14 + 0.04 - shadowTuck * 0.46 - 0.11 * cC.y);
    float3 col = mix(sCol, mCol, smoothstep(0.10, 0.56, shade));
    col = mix(col, lCol, smoothstep(0.50, 0.90, shade));

    // 高光跟随直射光。厚云和雾中只保留微弱的漫反射。
    float anisoSpec = pow(max(0.0, 1.0 - abs(dot(normalize(float3(N.x, N.y * 0.22, N.z)), L))), 4.0) * 0.12;
    float silkSpec = pow(max(0.0, dot(N, H)), 16.0) * 0.15 + anisoSpec;
    float3 rimTint = mix(float3(0.78, 0.88, 0.99), mix(float3(1.0, 0.997, 0.993), u.sunColor.rgb, u.goldenFactor * 0.50), u.dayFactor);
    float litRim = grazingTurnback * smoothstep(0.28, 0.88, smoothLight) * (0.28 + 0.26 * u.direct);
    col = mix(col, rimTint, litRim);
    col += u.sunColor.rgb * silkSpec * (0.16 + 0.40 * u.direct);

    col *= mix(0.955, 1.045, silkFiberTex);

    // 这里的 alpha 只用于两层纱与天光的混合，桌面仅从两片纱之间露出。
    float clothPly = clamp(cC.y * 0.54 + grazingTurnback * 0.72 + shadowTuck * 0.24 + (silkFiberTex - 0.5) * 0.05, 0.0, 1.0);
    float layerAlpha = mix(singlePlyAlpha, foldedPlyAlpha, clothPly);
    layerAlpha = mix(layerAlpha, min(0.82, layerAlpha + 0.12 * cC.y), 1.0 - smoothstep(0.0, 0.07, clothUV.y));

    return float4(col, clamp(layerAlpha, 0.0, 0.85));
}

fragment float4 sheerSilkFragment(
    VertexOut in [[stage_in]],
    constant ShieldUniforms& u [[buffer(0)]],
    texture2d<float> sky [[texture(1)]]
) {
    float2 uv = in.uv;
    float motionScale = 0.86 * u.crosswind + 0.11 * u.wind * sin(u.clothTime * 0.54);

    // 两侧顶端仍挂在滑轨上。内缘羽化向开口内收，任意高度的开口都不超过半屏。
    float sweep = 0.74 + 0.26 * smoothstep(0.0, 0.66, uv.y);
    float halfGap = min(0.25, u.peekFraction * 0.5) * sweep * u.reveal;
    float centerDist = abs(uv.x - 0.5);

    float wing = max(0.0, centerDist - halfGap) / (1.0 - 2.0 * halfGap);
    float2 clothUV = float2(0.5 + sign(uv.x - 0.5) * wing, uv.y);

    // 经纬纹理随纱帘收拢，纱后天光保持在原来的屏幕坐标。
    float4 backLayer = shadeSheerLayer(clothUV, u, motionScale, 0.72, 2.40, 0.22, 0.52);
    float4 frontLayer = shadeSheerLayer(clothUV, u, motionScale, 1.0, 0.0, 0.30, 0.72);

    float outAlpha = frontLayer.a + backLayer.a * (1.0 - frontLayer.a);
    float3 outRGB = (frontLayer.rgb * frontLayer.a + backLayer.rgb * backLayer.a * (1.0 - frontLayer.a)) / max(0.001, outAlpha);
    // 云量增厚时白纱漫射柔和微凉
    float3 overcastTint = mix(float3(0.14, 0.19, 0.28), float3(0.59, 0.65, 0.72), u.dayFactor);
    outRGB = mix(outRGB, overcastTint, smoothstep(0.45, 1.0, u.clouds) * 0.18);
    // 顶部暗装窗帘槽柔和微影
    outRGB *= mix(0.76, 1.0, smoothstep(0.0, 0.06, uv.y));
    float3 light = sky.sample(windowSampler, uv).rgb;
    float3 silk = mix(light, outRGB, 0.32 + outAlpha * 0.54);
    silk *= 0.91 + u.dayFactor * (0.055 - 0.055 * u.direct) - 0.10 * outAlpha * outAlpha;
    // 直射光固定在窗外，拉动白纱只改变经过的织物厚度。
    float2 toSun = (uv - u.lightPos) * float2(u.resolution.x / u.resolution.y, 1.0);
    float diffuseSun = exp(-dot(toSun, toSun) * 4.5) * u.direct * (1.0 - outAlpha);
    silk += float3(1.0, 0.77, 0.46) * u.sunColor.rgb * diffuseSun * 0.28;
    float opening = 1.0 - smoothstep(halfGap - 0.007, halfGap, centerDist);
    float hem = exp(-abs(centerDist - halfGap) * 235.0) * smoothstep(0.001, 0.02, halfGap);
    silk = silk * (1.0 - hem * 0.17) + u.sunColor.rgb * hem * 0.074;
    // 按亮度压缩高光，避免正午透射光把受光面的织纹抹平。
    float peak = max(silk.r, max(silk.g, silk.b));
    float shoulder = max(0.0, peak - 0.66);
    silk *= (peak - shoulder + 0.22 * (1.0 - exp(-shoulder / 0.22))) / max(0.001, peak);
    return float4(saturate(silk), 1.0 - 0.97 * opening);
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
    return float4(softHighlightRolloff(col), 1.0 - 0.97 * gap * u.reveal);
}
"""# + rainWindowOptics
}

// MARK: - Metal 着色器库缓存（按 GPU 设备复用编译结果，避免多屏或重复开启时在主线程同步重编译 MSL）

private final class MetalShaderLibraryCache: @unchecked Sendable {
    static let shared = MetalShaderLibraryCache()
    private let lock = NSLock()
    private var libraries: [UInt64: MTLLibrary] = [:]

    func library(for device: MTLDevice) throws -> MTLLibrary {
        let key = device.registryID
        if let cached = lock.withLock({ libraries[key] }) {
            return cached
        }
        let compiled = try device.makeLibrary(source: MetalPrivacyShieldShaders.source, options: nil)
        lock.withLock {
            libraries[key] = compiled
        }
        return compiled
    }
}

// MARK: - Metal 渲染协调器

public final class MetalPrivacyShieldRenderer: NSObject, MTKViewDelegate {
    public let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let skyPipeline: MTLRenderPipelineState
    private let snowPipeline: MTLRenderPipelineState
    private var skyTexture: MTLTexture?
    private let sheerPipeline: MTLRenderPipelineState
    private let flutedPipeline: MTLRenderPipelineState
    private let rainPipeline: MTLRenderPipelineState
    private let beadPipeline: MTLRenderPipelineState
    private let fogComputePipeline: MTLComputePipelineState
    private var fogTexA: MTLTexture
    private var fogTexB: MTLTexture

    public let physicsWorld = PrivacyShieldPhysicsWorld(dropletCount: 310, snowCount: 360)
    public var activeTheme: PrivacyShieldTheme = .sheerSilk {
        didSet { if activeTheme != oldValue { resetInteraction() } }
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

    fileprivate var slats = GlassSlats()
    private var opening: Float = 0
    private var openingVelocity: Float = 0
    private var atmosphere: CircadianAtmosphere?
    private var drift: Float = 0
    private var clothTime: Float = 0
    private var pendingWipes: [SIMD4<Float>] = []
    private let recondenseDuration: Float = 4.2
    private var wipeRemaining: Float = 0
    private var isRestoringMist = false
    private var pendingClearWipes = false
    private var pendingClearAllFog = true
    private var needsPrime = true
    private var lastFrameTimestamp: CFTimeInterval = CACurrentMediaTime()
    private var elapsedTime: Float = 0
    fileprivate var onRevealChanged: ((Bool) -> Void)?
    private var revealing = false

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

    fileprivate var needsAnimation: Bool {
        !reduceMotion || slats.moving || wipeRemaining > 0 || (opening > 0 && peekFraction == 0)
    }

    fileprivate var preferredFPS: Int {
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        if pendingMotion || slats.moving || peekFraction > 0 || opening > 0 || !pendingWipes.isEmpty || isRestoringMist {
            return lowPower ? 30 : 60
        }
        if activeTheme == .sheerSilk || (atmosphere?.rain ?? 0) > 0.01 || (atmosphere?.snowfall ?? 0) > 0.01 {
            return lowPower ? 15 : 30
        }
        if activeTheme == .rainFog { return lowPower ? 10 : 24 }
        return lowPower ? 5 : 10
    }

    public init?(device: MTLDevice, pixelFormat: MTLPixelFormat = .bgra8Unorm) {
        self.device = device
        guard let queue = device.makeCommandQueue() else { return nil }
        commandQueue = queue
        do {
            let library = try MetalShaderLibraryCache.shared.library(for: device)
            func pipeline(_ fragment: String, vertex: String = "fullscreenVertex") throws -> MTLRenderPipelineState {
                let desc = MTLRenderPipelineDescriptor()
                desc.vertexFunction = library.makeFunction(name: vertex)
                desc.fragmentFunction = library.makeFunction(name: fragment)
                let target = desc.colorAttachments[0]!
                target.pixelFormat = pixelFormat
                target.isBlendingEnabled = true
                target.rgbBlendOperation = .add
                target.alphaBlendOperation = .add
                target.sourceRGBBlendFactor = .sourceAlpha
                target.destinationRGBBlendFactor = .oneMinusSourceAlpha
                target.sourceAlphaBlendFactor = .one
                target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                return try device.makeRenderPipelineState(descriptor: desc)
            }
            skyPipeline = try pipeline("skyFragment")
            snowPipeline = try pipeline("snowFragment", vertex: "snowVertex")
            sheerPipeline = try pipeline("sheerSilkFragment")
            flutedPipeline = try pipeline("flutedGlassFragment")
            rainPipeline = try pipeline("rainFogFragment")
            beadPipeline = try pipeline("beadFragment", vertex: "beadVertex")
            guard let kernel = library.makeFunction(name: "fogStepKernel") else { return nil }
            fogComputePipeline = try device.makeComputePipelineState(function: kernel)
        } catch {
            NSLog("Cicada Metal: %@", String(describing: error))
            return nil
        }

        // 两个通道都是 0...1 的水膜厚度。等距量化让高帧率下很小的凝结步长也能保留下来。
        let fog = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Unorm, width: 1024, height: 640, mipmapped: false)
        fog.usage = [.shaderRead, .shaderWrite]
        fog.storageMode = .private
        guard let a = device.makeTexture(descriptor: fog), let b = device.makeTexture(descriptor: fog) else { return nil }
        fogTexA = a
        fogTexB = b
        super.init()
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
        isRestoringMist = false
    }

    public func triggerFullRecondense(animated: Bool = false) {
        // 主动恢复时加快凝结。身份验证、会话中断和材质切换必须在下一帧立即收起。
        if animated && wipeRemaining > 0 {
            isRestoringMist = true
            return
        }
        isRestoringMist = false
        pendingWipes.removeAll()
        wipeRemaining = 0
        pendingClearWipes = true
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    public func draw(in view: MTKView) {
        guard view.isPaused || view.window?.occlusionState.contains(.visible) == true,
              let command = commandQueue.makeCommandBuffer(),
              let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { return }
        let now = CACurrentMediaTime()
        let dt = Float(min(now - lastFrameTimestamp, 5))
        lastFrameTimestamp = now
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].loadAction = .clear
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
        pass.colorAttachments[0].loadAction = .clear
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
                guard encodeHistory(into: command, dt: dt, aspect: aspect, sky: sky) else { return false }
            }
        }

        guard encodeSky(into: command, uniforms: &u, target: target),
              let enc = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        enc.setFragmentBytes(&u, length: uniformSize, index: 0)
        enc.setFragmentTexture(skyTexture, index: 1)
        switch activeTheme {
        case .sheerSilk:
            enc.setRenderPipelineState(sheerPipeline)
        case .flutedGlass:
            enc.setRenderPipelineState(flutedPipeline)
            slats.angles.withUnsafeBytes { enc.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
        case .rainFog:
            enc.setRenderPipelineState(rainPipeline)
            enc.setFragmentTexture(fogTexA, index: 0)
        }
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        if activeTheme == .rainFog && sky.wetness > 0.01 {
            enc.setRenderPipelineState(beadPipeline)
            enc.setVertexBytes(&u, length: uniformSize, index: 0)
            drawParticles(physicsWorld.droplets, encoder: enc)
        }
        enc.endEncoding()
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

    // 天空只绘制一次，三种材质都能按各自的法线采样。雪花只覆盖自己的小矩形。
    private func encodeSky(into command: MTLCommandBuffer, uniforms u: inout ShieldUniforms, target: MTLTexture) -> Bool {
        let scale = min(1, 1440 / u.resolution.x, 900 / u.resolution.y)
        let width = max(1, Int(u.resolution.x * scale))
        let height = max(1, Int(u.resolution.y * scale))
        if skyTexture?.width != width || skyTexture?.height != height {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: target.pixelFormat, width: width, height: height, mipmapped: false)
            desc.storageMode = .private
            desc.usage = [.shaderRead, .renderTarget]
            skyTexture = device.makeTexture(descriptor: desc)
        }
        guard let skyTexture else { return false }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = skyTexture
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
        guard let enc = command.makeComputeCommandEncoder() else { return false }
        enc.setComputePipelineState(fogComputePipeline)
        enc.setTexture(fogTexA, index: 0)
        enc.setTexture(fogTexB, index: 1)
        // 减少动态效果时仅在擦拭后短暂刷新内侧水汽。手动复雾也保留外侧湿道。
        // 冷湿玻璃上水汽凝结更快，太阳直晒时更慢。各段按自己被擦过的时间恢复。
        let condensation = 1 + sky.mist * 0.12 * (1 - sky.direct) + sky.frost * 0.06
        let elapsed = dt * (isRestoringMist ? 5 : condensation)
        if pendingWipes.isEmpty { wipeRemaining = max(0, wipeRemaining - elapsed) }
        if wipeRemaining == 0 { isRestoringMist = false }
        var step = FogStepUniforms(
            aspect: aspect, wipeDecay: pendingClearWipes || wipeRemaining == 0 ? 1 : elapsed / recondenseDuration,
            trailDecay: reduceMotion ? 0 : dt * (1 + 0.60 * sky.direct + 0.32 * sky.wind) / 7.5,
            clearAll: pendingClearAllFog ? 1 : 0, wipeCount: UInt32(pendingWipes.count),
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
            MTLSize(width: fogTexB.width / 16, height: fogTexB.height / 16, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1)
        )
        enc.endEncoding()
        swap(&fogTexA, &fogTexB)
        pendingWipes.removeAll(keepingCapacity: true)
        pendingClearWipes = false
        pendingClearAllFog = false
        return true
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
        func handle(_ event: ShieldPointerEvent, in view: MTKView, model: PrivacyShieldModel) {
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
                    if inputMode == .localInteractive {
                        model.appendWipePoint(normalizedX: Double(position.x), normalizedY: Double(position.y))
                    }
                }
            case .released, .exited:
                dragOrigin = nil
                lastWipe = nil
                renderer.peekFraction = 0
                if case .exited = event { renderer.cursorPos = [-1, -1] }
            }
            if view.isPaused { view.needsDisplay = true }
            if view.preferredFramesPerSecond != renderer.preferredFPS {
                view.preferredFramesPerSecond = renderer.preferredFPS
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

        let mtkView = MTKView(frame: .zero, device: device)
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        mtkView.wantsLayer = true
        mtkView.layer?.isOpaque = false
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
        guard let renderer = context.coordinator.renderer, let view = nsView as? MTKView else { return }
        syncRenderer(renderer, coordinator: context.coordinator)
        let still = !renderer.needsAnimation
        view.preferredFramesPerSecond = renderer.preferredFPS
        view.enableSetNeedsDisplay = still
        view.isPaused = still
        if still { view.needsDisplay = true }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        guard let view = nsView as? MTKView else { return }
        view.isPaused = true
        view.delegate = nil
        coordinator.subscription = nil
        coordinator.renderer = nil
    }

    private func syncRenderer(_ renderer: MetalPrivacyShieldRenderer, coordinator: Coordinator) {
        // 本机切到远程时，两边都允许透视，但不能带走上一段会话的开口、擦痕或拖动。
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
