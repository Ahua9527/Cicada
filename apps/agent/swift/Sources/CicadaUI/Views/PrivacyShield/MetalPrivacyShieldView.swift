import AppKit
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
    var snowFactor: Float
    var peekFraction: Float
    var cursorPos: SIMD2<Float>
    var loupePos: SIMD2<Float>
    var loupeActive: Float
    var direct: Float
    var sunColor: SIMD4<Float>
    var wetness: Float
    var mist: Float
    var rain: Float
    var clouds: Float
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
    var wetness: Float
}

/// 前几颗为流动的水珠，其余由玻璃上的接触线钉住。半径用窗高表示。
public final class PrivacyShieldPhysicsWorld {
    public private(set) var droplets: [PhysicsDroplet] = []
    public private(set) var snowflakes: [PhysicsSnowflake] = []
    private var rngState: UInt64 = 0xC1CADA_2026_0421
    private let runnerCount: Int
    private var nextDeposit: [Float] = []
    private(set) var trails: [SIMD4<Float>] = []

    public init(dropletCount: Int = 96, snowCount: Int = 64) {
        let origins: [SIMD2<Float>] = [[0.275, 0.26], [0.695, 0.49], [0.864, 0.13], [0.432, 0.68]]
        runnerCount = min(origins.count, dropletCount)
        for i in 0 ..< dropletCount {
            let runner = i < runnerCount
            var center = SIMD2<Float>(nextRange(0, 1), nextRange(0, 1))
            var radius = 0.00120 + pow(nextUnit(), 3.65) * 0.0086
            if runner {
                center = origins[i]
                radius = nextRange(0.010, 0.015)
                nextDeposit.append(center.y + 0.021)
            } else if i < 2 * runnerCount {
                // 同一片积水下方的挂珠，接触时会被吸收。
                center = origins[i - runnerCount] + SIMD2<Float>(nextRange(-0.003, 0.003), nextRange(0.12, 0.19))
                radius = nextRange(0.006, 0.009)
            } else if i % 4 == 0 {
                center = droplets[i - 1].position + SIMD2<Float>(nextRange(-0.014, 0.014), nextRange(-0.024, 0.024))
                radius *= 0.5
            }
            droplets.append(PhysicsDroplet(
                position: center, velocity: .zero, radius: radius,
                stretch: runner ? 1.14 : nextRange(0.8, 1.28),
                stickTimer: runner && i > 1 ? nextRange(3, 14) : 0, wobblePhase: nextRange(0, 100)
            ))
        }
        for _ in 0 ..< snowCount {
            let depth = nextRange(0.25, 1.0)
            snowflakes.append(PhysicsSnowflake(
                position: SIMD2<Float>(nextUnit(), nextUnit()),
                velocity: SIMD2<Float>(nextRange(-0.028, 0.014) * depth, nextRange(0.022, 0.058) * depth),
                size: (0.0022 + depth * 0.0046), depth: depth, phase: nextRange(0, .pi * 2), spin: nextRange(-2.4, 2.4)
            ))
        }
    }

    // 用相同的动力学预演，首帧已经有沿真实路径留下的湿痕。
    func prime(aspect: Float) {
        var history: [SIMD4<Float>] = []
        for i in 0..<32 {
            step(dt: 0.125, time: Float(i) * 0.125, aspect: aspect, snowfall: false)
            history.append(contentsOf: trails)
        }
        trails = history
    }

    public func step(dt rawDt: Float, time: Float, windStrength: Float = 1, aspect: Float = 1.6,
                     rain: Float = 0, wetness: Float = 1, snowfall: Bool = true) {
        let dt = min(max(rawDt, 0), 0.125)
        trails.removeAll(keepingCapacity: true)
        guard dt > 0 else { return }
        for i in 0..<runnerCount where wetness > 0.12 {
            var d = droplets[i]
            let speed = dt * wetness
            if d.stickTimer > 0 {
                d.stickTimer -= speed
                d.radius = min(0.016, d.radius + speed * (0.000045 + rain * 0.0002))
                d.velocity *= max(0, 1 - 10 * dt)
                d.stretch += (1 - d.stretch) * min(1, dt * 5)
            } else {
                let from = d.position
                let y = from.y
                let phase = d.wobblePhase
                let slope = sin(y * 91 + phase) * 0.18 + sin(y * 263 + phase * 2.7) * 0.13
                    + cos(y * 37 + phase * 3.5) * 0.13
                let terminal = min(0.055, 0.012 * pow(d.radius / 0.010, 2)) * (1 + rain * 0.6)
                d.velocity.y += (terminal - d.velocity.y) * min(1, dt * 3.6)
                d.velocity.x += (d.velocity.y * slope / aspect - d.velocity.x) * min(1, dt * 8)
                d.position += d.velocity * speed
                d.stretch += (1 + min(0.72, d.velocity.y * 12) - d.stretch) * min(1, dt * 8)
                trails.append(SIMD4(from.x, from.y, d.position.x, d.position.y))

                // 接触时按体积合并，吸收小珠后暂时拉长。未接触的挂珠不会集体滑落。
                for j in runnerCount..<droplets.count where droplets[j].radius > 0 {
                    let delta = (droplets[j].position - d.position) * SIMD2<Float>(aspect, 1)
                    let radius = droplets[j].radius
                    guard delta.y >= 0, simd_length_squared(delta) < pow((d.radius + radius) * 0.95, 2) else { continue }
                    d.position.x += delta.x / aspect * min(0.28, pow(radius / d.radius, 3))
                    d.radius = min(0.016, cbrt(d.radius * d.radius * d.radius + radius * radius * radius))
                    d.stretch += radius * 28
                    droplets[j].radius = 0
                }
                // 毛细断裂，尾端不规则地留下一点水。
                if y > nextDeposit[i] {
                    let r = nextRange(0.0010, 0.0021)
                    let bead = PhysicsDroplet(
                        position: [from.x + nextRange(-0.0024, 0.0024), y - d.radius * 1.45],
                        velocity: .zero, radius: r, stretch: nextRange(0.78, 1.25),
                        stickTimer: 0, wobblePhase: nextRange(0, 100)
                    )
                    if let slot = droplets[runnerCount...].firstIndex(where: { $0.radius == 0 }) {
                        droplets[slot] = bead
                    } else if droplets.count < 512 {
                        droplets.append(bead)
                    }
                    d.radius = max(0.005, d.radius - r * 0.07)
                    nextDeposit[i] = y + nextRange(0.010, 0.032)
                }
                if nextUnit() < speed * 0.25 { d.stickTimer = nextRange(1, 7) }
            }
            if d.position.y > 1.04 {
                d.position = [nextRange(0.08, 0.96), -0.018]
                d.radius = nextRange(0.007, 0.011)
                nextDeposit[i] = 0.018
                d.stickTimer = nextRange(2, 15)
                d.velocity = .zero
            }
            droplets[i] = d
        }
        guard snowfall else { return }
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
    float wind;
    float2 lightPos;
    float dayFactor;
    float goldenFactor;
    float snowFactor;
    float peekFraction;
    float2 cursorPos;
    float2 loupePos;
    float loupeActive;
    float direct;
    float4 sunColor;
    float wetness;
    float mist;
    float rain;
    float clouds;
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
    float aspect;
    float wipeDecay;
    float trailDecay;
    uint clearAll;
    uint wipeCount;
    uint trailCount;
    float wetness;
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
    constant float4* trails [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint2 size = uint2(fogOut.get_width(), fogOut.get_height());
    if (any(gid >= size)) return;
    float2 metric = float2(u.aspect, 1.0);
    float2 p = (float2(gid) + 0.5) / float2(size) * metric;
    float2 history = u.clearAll ? float2(0.0) : max(float2(0), fogIn.read(gid).rg - float2(u.wipeDecay, u.trailDecay));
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
        float4 track = trails[i];
        if (abs(p.y - track.w) > 0.019 || abs(p.x - track.z * u.aspect) > 0.012) continue;
        float d = distToSegment(p, track.xy * metric, track.zw * metric);
        float radius = 0.0054 * u.wetness;
        history.y = max(history.y, 1.0 - smoothstep(radius * 0.35, radius + 0.0015, d));
    }
    fogOut.write(float4(history, 0, 1), gid);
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
    float3 L = normalize(float3((u.lightPos.x - 0.5) * 2.5, u.lightPos.y - 0.6, 0.61));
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
    col += u.sunColor.rgb * sunBrush * (0.04 + 0.09 * u.direct);
    col *= mix(0.978, 1.022, silkFiberTex);

    // 平展单层纱湾保持极低 alpha (丝袜般透景)，而受光折脊与背光自遮挡折槽均具备真实多层叠纱密度
    float clothPly = clamp(cC.y * 0.54 + grazingTurnback * 0.72 + shadowTuck * 0.24 + (silkFiberTex - 0.5) * 0.05, 0.0, 1.0);
    float layerAlpha = mix(singlePlyAlpha, foldedPlyAlpha, clothPly);
    layerAlpha = mix(layerAlpha, min(0.82, layerAlpha + 0.12 * cC.y), 1.0 - smoothstep(0.0, 0.07, clothUV.y));

    return float4(clamp(col, 0.0, 1.0), clamp(layerAlpha, 0.0, 0.85));
}

fragment float4 sheerSilkFragment(
    VertexOut in [[stage_in]],
    constant ShieldUniforms& u [[buffer(0)]],
    texture2d<float> exterior [[texture(0)]]
) {
    float2 uv = in.uv;
    constexpr sampler linearMip(address::clamp_to_edge, filter::linear, mip_filter::linear);
    float3 outside = exterior.sample(linearMip, uv, level(2.0)).rgb;
    float motionScale = 0.36 + u.wind * 0.85;

    float halfGap = u.peekFraction * 0.46;
    float centerDist = abs(uv.x - 0.5);
    if (halfGap > 0.002 && centerDist < halfGap - 0.020) {
        return float4(outside, 1);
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

    // 双层真丝按覆盖率与内置风景合成，最终画面始终不透明。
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

    float coverage = saturate(outAlpha * 1.12 + 0.23);
    if (halfGap > 0.002) coverage *= smoothstep(halfGap - 0.020, halfGap + 0.007, centerDist);
    return float4(mix(outside, outRGB, coverage), 1);
}

// MARK: - Theme 2: 超白建筑长虹玻璃（单柱内焦点倒像折射）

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

    float3 refracted = wpRefracted;

    // 3. 日间清透冰晶超白青玉 → 暮光暖琥珀烟茶 → 深夜黑曜石（三时段色彩性格鲜明，且日间清爽通透绝不过曝！）
    float3 lowIronCore = mix(float3(0.56, 0.64, 0.68), float3(0.42, 0.27, 0.17), u.goldenFactor * 0.88);
    float3 bodyTint = mix(float3(0.06, 0.09, 0.14), lowIronCore, smoothstep(0.12, 0.78, u.dayFactor));

    float3 lowIronCrevice = mix(float3(0.10, 0.17, 0.22), float3(0.13, 0.07, 0.04), u.goldenFactor * 0.88);
    float3 creviceTint = mix(float3(0.02, 0.03, 0.05), lowIronCrevice, smoothstep(0.12, 0.78, u.dayFactor));

    float3 col = mix(refracted, bodyTint, 0.30);

    // 每根柱体内部的晶透 S 形明暗雕塑感
    float lightSide = (u.lightPos.x - 0.5) * 3.3;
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

    float3 clearGlass = backdropTex.sample(mipSampler, uv, level(0.5)).rgb;
    col = mix(clearGlass, col, loupeMask) + float3(0.94, 0.96, 0.98) * loupeRim * 0.25;
    return float4(saturate(col), 1);
}

"""# + rainWindowOptics
}

// MARK: - Metal 渲染协调器

public final class MetalPrivacyShieldRenderer: NSObject, MTKViewDelegate {
    public let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let exteriorPipeline: MTLRenderPipelineState
    private let sheerPipeline: MTLRenderPipelineState
    private let flutedPipeline: MTLRenderPipelineState
    private let rainPipeline: MTLRenderPipelineState
    private let beadPipeline: MTLRenderPipelineState
    private let fogComputePipeline: MTLComputePipelineState
    private let plate: MTLTexture
    private let daylightPlate: MTLTexture
    private let exterior: MTLTexture
    private var fogTexA: MTLTexture
    private var fogTexB: MTLTexture

    public private(set) var physicsWorld = PrivacyShieldPhysicsWorld(dropletCount: 310, snowCount: 32)
    public var activeTheme: PrivacyShieldTheme = .sheerSilk
    public var solarSlot: SolarSlot = .auto
    public var environment = ShieldEnvironment(.clock) {
        didSet {
            if environment.scene != oldValue.scene {
                elapsedTime = 0
                physicsWorld = PrivacyShieldPhysicsWorld(dropletCount: 310, snowCount: 32)
                needsPrime = true
                pendingClearAllFog = true
                triggerFullRecondense()
            }
        }
    }
    public var peekFraction: Float = 0
    public var cursorPos: SIMD2<Float> = [0.42, 0.45]
    public var loupePos: SIMD2<Float> = [0.5, 0.5]
    public var loupeActive = false
    public var reduceMotion = false

    private var pendingWipes: [SIMD4<Float>] = []
    private let recondenseDuration: Float = 4.2
    private var wipeRemaining: Float = 0
    fileprivate var needsAnimation: Bool {
        if reduceMotion {
            return activeTheme == .rainFog && wipeRemaining > 0
        }
        if activeTheme != .flutedGlass {
            return true
        }
        // 长虹玻璃在窗外有降水或实况天光变化时同样保持窗景动态，静止晴/夜则自动停帧省电。
        let sky = CircadianAtmosphere.compute(slotOverride: solarSlot, environment: environment, elapsed: elapsedTime)
        return sky.rain > 0.01 || sky.snowfall > 0 || sky.clouds > 0.25
    }
    private var pendingClearAllFog = true
    private var needsPrime = true
    private var lastFrameTimestamp: CFTimeInterval = CACurrentMediaTime()
    private var elapsedTime: Float = 0

    public init?(device: MTLDevice, pixelFormat: MTLPixelFormat = .bgra8Unorm) {
        self.device = device
        guard let queue = device.makeCommandQueue(),
              let url = Bundle.module.url(forResource: "AfterRain", withExtension: "jpg"),
              let daylight = Bundle.module.url(forResource: "WindowDaylight", withExtension: "jpg") else { return nil }
        commandQueue = queue
        do {
            let loader = MTKTextureLoader(device: device)
            plate = try loader.newTexture(URL: url, options: [.SRGB: false])
            daylightPlate = try loader.newTexture(URL: daylight, options: [.SRGB: false])
            let library = try device.makeLibrary(source: MetalPrivacyShieldShaders.source, options: nil)
            func pipeline(_ fragment: String, vertex: String = "fullscreenVertex", overlay: Bool = false) throws -> MTLRenderPipelineState {
                let desc = MTLRenderPipelineDescriptor()
                desc.vertexFunction = library.makeFunction(name: vertex)
                desc.fragmentFunction = library.makeFunction(name: fragment)
                let target = desc.colorAttachments[0]!
                target.pixelFormat = pixelFormat
                // 底图始终全覆盖。只有小水珠与已经不透明的玻璃混合。
                if overlay {
                    target.isBlendingEnabled = true
                    target.sourceRGBBlendFactor = .sourceAlpha
                    target.destinationRGBBlendFactor = .oneMinusSourceAlpha
                    target.sourceAlphaBlendFactor = .one
                    target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                }
                return try device.makeRenderPipelineState(descriptor: desc)
            }
            exteriorPipeline = try pipeline("windowExterior")
            sheerPipeline = try pipeline("sheerSilkFragment")
            flutedPipeline = try pipeline("flutedGlassFragment")
            rainPipeline = try pipeline("rainFogFragment")
            beadPipeline = try pipeline("beadFragment", vertex: "beadVertex", overlay: true)
            guard let kernel = library.makeFunction(name: "fogStepKernel") else { return nil }
            fogComputePipeline = try device.makeComputePipelineState(function: kernel)
        } catch {
            NSLog("Cicada Metal: %@", String(describing: error))
            return nil
        }

        // 远景本身是失焦的。小分辨率的多级纹理可同时用于毛玻璃、清晰湿道和折射。
        let scene = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: pixelFormat, width: 1280, height: 800, mipmapped: true)
        scene.usage = [.shaderRead, .renderTarget]
        scene.storageMode = .private
        let fog = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: 1024, height: 640, mipmapped: false)
        fog.usage = [.shaderRead, .shaderWrite]
        fog.storageMode = .private
        guard let environmentTexture = device.makeTexture(descriptor: scene),
              let a = device.makeTexture(descriptor: fog), let b = device.makeTexture(descriptor: fog) else { return nil }
        exterior = environmentTexture
        fogTexA = a
        fogTexB = b
        super.init()
    }

    public func stampWipe(from prev: SIMD2<Float>, to curr: SIMD2<Float>) {
        if pendingWipes.count == 32 { pendingWipes.removeFirst() }
        pendingWipes.append(SIMD4(prev.x, prev.y, curr.x, curr.y))
        wipeRemaining = recondenseDuration
    }

    public func triggerFullRecondense() {
        pendingWipes.removeAll()
        wipeRemaining = 0
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    public func draw(in view: MTKView) {
        guard view.isPaused || view.window?.occlusionState.contains(.visible) == true,
              let command = commandQueue.makeCommandBuffer(),
              let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { return }
        let now = CACurrentMediaTime()
        let dt = Float(min(now - lastFrameTimestamp, 5))
        lastFrameTimestamp = now
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.04, green: 0.06, blue: 0.09, alpha: 1)
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        guard encodeFrame(into: command, pass: pass, dt: dt) else { return }
        command.present(drawable)
        command.commit()
        if !needsAnimation && !view.isPaused {
            view.isPaused = true
            view.enableSetNeedsDisplay = true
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
        guard encodeFrame(into: command, pass: pass, dt: dt) else { return false }
        command.commit()
        command.waitUntilCompleted()
        return command.status == .completed
    }

    private func encodeFrame(into command: MTLCommandBuffer, pass: MTLRenderPassDescriptor, dt: Float) -> Bool {
        guard let target = pass.colorAttachments[0].texture else { return false }
        let size = SIMD2<Float>(Float(target.width), Float(target.height))
        let aspect = size.x / size.y
        let delta = reduceMotion ? 0 : min(max(dt, 0), 0.125)
        elapsedTime += delta
        let sky = CircadianAtmosphere.compute(slotOverride: solarSlot, environment: environment, elapsed: elapsedTime)
        var u = ShieldUniforms(
            resolution: size, time: elapsedTime, wind: sky.wind, lightPos: sky.lightPos, dayFactor: sky.dayFactor,
            goldenFactor: sky.goldenFactor, snowFactor: sky.snowfall, peekFraction: peekFraction, cursorPos: cursorPos,
            loupePos: loupePos, loupeActive: loupeActive ? 1 : 0, direct: sky.direct, sunColor: SIMD4(sky.sunColor, 1),
            wetness: sky.wetness, mist: sky.mist, rain: sky.rain, clouds: sky.clouds
        )
        let uniformSize = MemoryLayout<ShieldUniforms>.stride
        if activeTheme == .rainFog {
            if needsPrime && sky.wetness > 0.12 {
                physicsWorld.prime(aspect: aspect)
                needsPrime = false
            } else {
                physicsWorld.step(dt: delta, time: elapsedTime, windStrength: sky.wind, aspect: aspect,
                                  rain: sky.rain, wetness: sky.wetness, snowfall: sky.snowfall > 0)
            }
            guard encodeHistory(into: command, dt: dt, aspect: aspect, wetness: sky.wetness) else { return false }
        }

        let background = MTLRenderPassDescriptor()
        background.colorAttachments[0].texture = exterior
        background.colorAttachments[0].loadAction = .dontCare
        background.colorAttachments[0].storeAction = .store
        guard let scene = command.makeRenderCommandEncoder(descriptor: background) else { return false }
        scene.setRenderPipelineState(exteriorPipeline)
        scene.setFragmentBytes(&u, length: uniformSize, index: 0)
        physicsWorld.snowflakes.withUnsafeBytes { scene.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
        scene.setFragmentTexture(plate, index: 0)
        scene.setFragmentTexture(daylightPlate, index: 1)
        scene.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        scene.endEncoding()
        guard let blit = command.makeBlitCommandEncoder() else { return false }
        blit.generateMipmaps(for: exterior)
        blit.endEncoding()

        guard let enc = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        switch activeTheme {
        case .sheerSilk: enc.setRenderPipelineState(sheerPipeline)
        case .flutedGlass: enc.setRenderPipelineState(flutedPipeline)
        case .rainFog:
            enc.setRenderPipelineState(rainPipeline)
            enc.setFragmentTexture(fogTexA, index: 1)
        }
        enc.setFragmentTexture(exterior, index: 0)
        enc.setFragmentBytes(&u, length: uniformSize, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        if activeTheme == .rainFog && sky.wetness > 0.01 {
            enc.setRenderPipelineState(beadPipeline)
            enc.setVertexBytes(&u, length: uniformSize, index: 0)
            // Metal 直接拷贝每批 < 4 KB 的数据，CPU 不会改写上一帧仍在使用的缓冲。
            physicsWorld.droplets.withUnsafeBufferPointer { drops in
                for i in stride(from: 0, to: drops.count, by: 96) {
                    let count = min(96, drops.count - i)
                    enc.setVertexBytes(drops.baseAddress! + i, length: count * MemoryLayout<PhysicsDroplet>.stride, index: 1)
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
                }
            }
        }
        enc.endEncoding()
        return true
    }

    private func encodeHistory(into command: MTLCommandBuffer, dt: Float, aspect: Float, wetness: Float) -> Bool {
        guard let enc = command.makeComputeCommandEncoder() else { return false }
        enc.setComputePipelineState(fogComputePipeline)
        enc.setTexture(fogTexA, index: 0)
        enc.setTexture(fogTexB, index: 1)
        // 减少动态效果时仅在擦拭后短暂刷新内侧水汽。手动复雾也保留外侧湿道。
        if pendingWipes.isEmpty { wipeRemaining = max(0, wipeRemaining - dt) }
        var step = FogStepUniforms(
            aspect: aspect, wipeDecay: wipeRemaining > 0 ? dt / recondenseDuration : 1,
            trailDecay: reduceMotion ? 0 : dt / 26,
            clearAll: pendingClearAllFog ? 1 : 0, wipeCount: UInt32(pendingWipes.count),
            trailCount: UInt32(physicsWorld.trails.count), wetness: wetness
        )
        enc.setBytes(&step, length: MemoryLayout<FogStepUniforms>.stride, index: 0)
        func bind(_ strokes: [SIMD4<Float>], at index: Int) {
            (strokes.isEmpty ? [.zero] : strokes).withUnsafeBytes {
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
        pendingClearAllFog = false
        return true
    }
}

struct MetalPrivacyShieldView: NSViewRepresentable {
    var activeTheme: PrivacyShieldTheme
    var solarSlot: SolarSlot
    var peekFraction: CGFloat
    var cursorPoint: CGPoint
    var loupePoint: CGPoint?
    var environment: ShieldEnvironment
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
            fallback.layer?.backgroundColor = NSColor(calibratedWhite: 0.09, alpha: 1).cgColor
            return fallback
        }

        let mtkView = MTKView(frame: .zero, device: device)
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        mtkView.wantsLayer = true
        mtkView.layer?.isOpaque = true
        mtkView.delegate = renderer
        context.coordinator.renderer = renderer
        updateNSView(mtkView, context: context)
        return mtkView
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let renderer = context.coordinator.renderer, let view = nsView as? MTKView else { return }
        syncRenderer(renderer, coordinator: context.coordinator)
        let still = !renderer.needsAnimation
        view.preferredFramesPerSecond = ProcessInfo.processInfo.isLowPowerModeEnabled ? 10 : 20
        view.enableSetNeedsDisplay = still
        view.isPaused = still
        if still { view.needsDisplay = true }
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
        renderer.environment = environment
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
