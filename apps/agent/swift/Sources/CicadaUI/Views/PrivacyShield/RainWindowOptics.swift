// 与三种材质共用一个 MSL 库。先照亮窗外，再让玻璃、湿道和每颗水珠采样同一张纹理。
let rainWindowOptics = #"""

constexpr sampler windowSampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);

// 两层云的透光量缓慢错开。沿入射光方向投影，同一片光同时落在远景、纱和水面上。
static float cloudLight(float2 uv, constant ShieldUniforms& u) {
    float2 d = (uv - u.lightPos) * float2(u.resolution.x / u.resolution.y, 1.0);
    float across = d.x + d.y * (u.lightPos.x - 0.5) * 1.7;
    float t = u.time * (0.105 + 0.20 * u.wind);
    float light = 0.25 * sin(7.0 * across + t) + 0.12 * sin(13.0 * across - d.y * 2.1 + t * 1.67 - 1.2);
    return light * u.direct * smoothstep(0.0, 0.46, u.clouds);
}

// 两层不同距离的枝影。风推动叶片的投影，建筑和摄影机保持静止。
static float canopy(float2 p, constant ShieldUniforms& u) {
    float t = u.time * (0.32 + u.wind);
    float sway = sin(t + p.y * 8.1) + 0.41 * sin(2.3 * t + p.x * 13.0);
    float2 breeze = float2(sway, 0.4 * cos(t * 1.6 + p.x * 6.0)) * (0.002 + 0.011 * u.wind);
    float near = noise2D((p + breeze) * float2(32, 46));
    float far = noise2D((p + breeze * 0.29) * float2(16, 12));
    return smoothstep(0.36, 0.72, 0.42 * near + 0.58 * far);
}

static float pointLamp(float2 p, float2 center, float radius) {
    float r = length((p - center) * float2(1.6, 1.0)) / radius;
    return (1.0 - smoothstep(0.74, 1.07, r)) * (0.84 + 0.12 * saturate(r)) + 0.23 * exp(-r * r * 0.43);
}

// 独立远景通道。保持建筑剪影和空气透视，分离出暖色发光窗户和云隙。
fragment float4 windowExterior(
    VertexOut in [[stage_in]],
    constant ShieldUniforms& u [[buffer(0)]],
    constant PhysicsSnowflake* snow [[buffer(1)]],
    texture2d<float> plate [[texture(0)]],
    texture2d<float> daylightPlate [[texture(1)]]
) {
    float2 uv = in.uv;
    float aspect = u.resolution.x / u.resolution.y;
    float2 crop = min(float2(1), float2(aspect / 1.6, 1.6 / aspect));
    float2 p = (uv - 0.5) * crop + 0.5;
    float3 base = plate.sample(windowSampler, p, level(0.0)).rgb;
    float y = dot(base, float3(0.23, 0.69, 0.08));
    float sky = smoothstep(0.22, 0.52, y) * (1.0 - smoothstep(0.42, 0.60, p.y));
    float lamps = smoothstep(0.12, 0.37, base.r - base.b) * smoothstep(0.29, 0.68, base.r)
                * max(smoothstep(0.51, 0.59, p.y), 1.0 - smoothstep(0.18, 0.25, p.x));
    float2 offset = (uv - u.lightPos) * float2(aspect, 1.0);
    float beam = exp(-dot(offset, offset) * 4.8);
    float gold = u.goldenFactor;
    float day = u.dayFactor;
    float light = cloudLight(uv, u);
    float direct = u.direct + light;
    float lampPower = saturate(1.0 - day + 0.98 * gold + u.clouds * u.clouds * 0.53);
    float warmOpening = max(0.0, base.r - base.b) * sky;

    // 两张同机位的光照参考：日光图提供表面反照率，雨后图提供云隙、窗灯与积水反射。
    float3 albedo = daylightPlate.sample(windowSampler, p, level(0.0)).rgb;
    float leafShade = canopy(p, u);
    float leaves = smoothstep(0.03, 0.17, albedo.g - albedo.b);
    float sunSide = saturate(0.54 + (p.x - 0.5) * (u.lightPos.x - 0.5) * 3.5);
    float3 diffuse = albedo * float3(0.73, 0.82, 0.91);
    float shelter = 1.0 - 0.54 * leaves * leafShade;
    diffuse += albedo * direct * shelter * (0.21 + 0.23 * sunSide) * float3(1.07, 0.81, 0.57);
    // 湿云增厚时漫射天光趋冷，枝影对比度下降。
    float neutral = max(0.0, y - 0.38 * warmOpening);
    float3 overcast = float3(0.033, 0.063, 0.096) + neutral * float3(0.88, 0.99, 1.11);
    overcast += albedo * float3(0.046, 0.064, 0.052);
    diffuse = mix(diffuse, overcast, smoothstep(0.29, 0.99, u.clouds));
    float3 sunset = mix(float3(0.016, 0.029, 0.044) + base * float3(0.81, 0.93, 1.07),
                        float3(0.044, 0.071, 0.092) + neutral * float3(0.77, 0.86, 1.02), sky);
    sunset = mix(sunset, base, saturate(1.5 * beam));
    float3 daylight = mix(diffuse, sunset, smoothstep(0.04, 0.80, gold));
    daylight += direct * leaves * mix(0.025, 0.093, leafShade) * u.sunColor.rgb;
    daylight += (0.035 + 0.092 * sky) * u.sunColor.rgb * beam * direct;
    daylight += (0.052 + 0.20 * sky) * float3(1.0, 0.49, 0.13) * beam * gold;
    // 雾中低角度的暖光向云层内散射，受云量和入射方向约束。
    daylight += float3(0.062, 0.046, 0.031) * sky * gold * beam * direct;
    daylight += u.sunColor.rgb * light * beam * (0.047 + 0.14 * sky + 0.16 * warmOpening);
    float3 night = float3(0.020, 0.038, 0.069) + neutral * float3(0.18, 0.29, 0.43);
    float3 col = mix(night, daylight, day);
    col = mix(col, base * float3(1.03, 1, 0.95), lampPower * lamps);
    // 对准远景中的路灯和窗光，将点光源扩展为不同景深的弥散圆。
    if (p.y > 0.56) {
        float bokeh = pointLamp(p, float2(0.550, 0.762), 0.013)
                    + pointLamp(p, float2(0.486, 0.849), 0.016)
                    + pointLamp(p, float2(0.648, 0.866), 0.018)
                    + pointLamp(p, float2(0.405, 0.727), 0.009) * 0.65
                    + pointLamp(p, float2(0.552, 0.656), 0.008) * 0.60
                    + pointLamp(p, float2(0.694, 0.830), 0.012) * 0.67
                    + pointLamp(p, float2(0.848, 0.633), 0.007) * 0.57;
        col = mix(col, float3(1.0, 0.74, 0.43), saturate(bokeh * lampPower));
        col += float3(0.17, 0.12, 0.068) * bokeh * lampPower;
    }
    if (u.rain > 0.01) {
        // 窗外失焦的短雨丝，方向与风速相关。玻璃上的水珠另行渲染。
        float2 q = float2(uv.x * aspect + uv.y * u.wind * 0.38, uv.y);
        q *= float2(94, 8);
        float variation = hash21(float2(floor(q.x), 14.3));
        q.y += variation * 3.72 - u.time * (2.7 + variation * 1.9);
        float2 id = floor(q);
        float2 center = 0.25 + hash22(id) * 0.50;
        float2 delta = (fract(q) - center) * float2(4.1, 4.7);
        float streak = exp(-dot(delta, delta)) * step(1.0 - u.rain * 0.55, hash21(id + 23.1));
        col += float3(0.10, 0.14, 0.17) * streak * u.rain;
    }
    if (u.snowFactor > 0.0) {
        for (uint i = 0; i < 32; ++i) {
            float2 d = (uv - snow[i].position) * float2(aspect, 1);
            float r = snow[i].size;
            col += (1.0 - smoothstep(0.1 * r, 1.4 * r, length(d))) * 0.48 * u.snowFactor;
        }
    }
    // 线性中间调加柔和的高光肩部，保留云层的层次与色相。
    float peak = max(col.r, max(col.g, col.b));
    if (peak > 0.78) {
        float shoulder = 0.78 + 0.22 * (1.0 - exp((0.78 - peak) / 0.22));
        col *= shoulder / peak;
    }
    return float4(saturate(col), 1);
}

// 内侧一缕亚麻纱。布边随风而动，叶影随布面起伏，衬出玻璃与远景之间的距离。
static float hemDistance(float2 uv, constant ShieldUniforms& u) {
    float y = uv.y;
    float drift = 0.002 + 0.010 * u.wind;
    float bow = sin(y * 3.65 + 0.32) * 0.016 + sin(y * 6.1 + u.time * 0.31) * drift;
    return uv.x - (0.038 + bow + y * y * (0.047 + drift * sin(u.time * 0.22)));
}

static float3 linen(float2 uv, float edge, float3 outside, constant ShieldUniforms& u) {
    float x = edge + 0.004 * sin(uv.y * 3.4);
    float fold = 0.46 + 0.32 * sin(92.0 * x + uv.y * 0.4 + 2.9) + 0.082 * cos(182.0 * x - 2.1);
    float fibre = noise2D(float2(x * 1414.0, uv.y * 4.0)) * 0.039 + hash21(uv * u.resolution) * 0.011;
    float leaf = canopy(float2(x * 2 + uv.y * 0.21, uv.y * 0.65) - u.lightPos * 0.52, u);
    float shade = 0.38 + 0.45 * fold + fibre + u.direct * (leaf - 0.4) * 0.11;
    shade += cloudLight(uv, u) * (0.055 + 0.07 * fold);
    float3 color = mix(float3(0.12, 0.16, 0.21), mix(float3(0.91, 0.93, 0.96), float3(1, 0.86, 0.72), u.goldenFactor), u.dayFactor);
    float3 cloth = mix(outside * 0.73, color * shade, 0.38 + 0.52 * fold);
    float hem = smoothstep(-0.014, -0.010, edge);
    cloth += color * (0.14 * hem + 0.05 * exp(-abs(edge + 0.011) * 930.0));
    return mix(cloth, outside, smoothstep(-0.003, 0.003, edge));
}

// 内侧仍留一层薄薄的水膜，复雾只改变散射，不改变任何外侧水珠的轮廓。
static float innerFilm(float wipe) {
    return 1.0 - 0.89 * smoothstep(0.0, 0.91, wipe);
}

fragment float4 rainFogFragment(
    VertexOut in [[stage_in]],
    constant ShieldUniforms& u [[buffer(0)]],
    texture2d<float> exterior [[texture(0)]],
    texture2d<float> history [[texture(1)]]
) {
    float2 uv = in.uv;
    float2 p = uv * float2(u.resolution.x / u.resolution.y, 1);
    float2 tracks = history.sample(windowSampler, uv).rg;
    float film = innerFilm(tracks.x);
    float trail = smoothstep(0.01, 0.94, tracks.y);
    float2 trailSlope = float2(dfdx(trail), dfdy(trail)) * u.resolution.y * 0.003;
    float rim = length(float2(dfdx(tracks.x), dfdy(tracks.x))) * u.resolution.y * 0.023;
    float body = fbm(p * float2(5.8, 3.2));
    float grain = hash21(floor(in.position.xy)) - 0.5;
    float drying = noise2D(p * float2(36, 24)) * 0.12 + body;
    float mist = saturate(u.mist * (0.46 + drying * 1.10) + pow(uv.y, 4.0) * 0.13) * film;
    float2 offset = float2(noise2D(p * 205), noise2D(p * 179 + 18)) - 0.5;
    // 外侧水膜沿湿道边缘折光，透过已擦开的玻璃仍能看到这条细线。
    float2 look = uv + offset * (0.0007 * u.wetness + 0.0014 * mist)
                + trailSlope * float2(u.resolution.y / u.resolution.x, 1) * 0.0035;
    float blur = mist * (1.0 - 0.78 * trail);
    float3 outside = exterior.sample(windowSampler, look, level(0.5 + blur * 2.0)).rgb;
    float2 tap = float2(0.006 * blur, 0);
    for (int i = 0; i < 7; ++i) {
        outside += exterior.sample(windowSampler, look + tap * float2(u.resolution.y / u.resolution.x, 1), level(0.51 + blur * 1.88)).rgb;
        tap = float2(0.62349 * tap.x - 0.78183 * tap.y, 0.78183 * tap.x + 0.62349 * tap.y);
    }
    outside *= 0.125;
    float3 scattered = exterior.sample(windowSampler, uv, level(4.9)).rgb;
    float3 col = mix(outside, scattered, mist * 0.28);
    float3 vapor = mix(float3(0.34, 0.43, 0.57), float3(0.74, 0.82, 0.84), u.dayFactor);
    float light = cloudLight(uv, u);
    vapor += u.sunColor.rgb * light * 0.28;
    col = mix(col, vapor, mist * (0.074 + 0.081 * body));
    // 内侧微反射、凝结的细小水汽以及擦过后的不规则湿边。
    col += (grain * 0.014 + (offset.x + offset.y) * 0.015) * (mist + 0.22);
    col += (body - 0.49) * (0.025 * film + 0.058 * mist);
    col += u.sunColor.rgb * rim * exp(-abs(tracks.x - 0.40) * 8.0) * u.mist * (0.045 + offset.x * 0.035);
    col += float3(0.84, 0.91, 0.99) * trail * (1.0 - trail) * (0.06 + 0.15 * drying)
         + u.sunColor.rgb * trailSlope.x * (0.019 + light * 0.028);
    // 针尖小珠只被外侧流过的水带走。
    if (u.wetness > 0.05) {
        float2 cell = p * 49.0;
        float2 id = floor(cell);
        float2 point = hash22(id);
        float density = smoothstep(0.36, 0.78, drying) * (0.54 + u.rain * 0.65);
        if (point.x < density) {
            float2 q = (fract(cell) - (hash22(id + 4.7) * 0.72 + 0.14)) * 15.0;
            float size = (0.32 + 1.23 * point.y * point.y) * u.wetness;
            float bead = (1.0 - trail) * (1.0 - smoothstep(size * 0.23, size + 0.43, length(q)));
            float3 through = exterior.sample(windowSampler, float2(uv.x, 0.52) - q * 0.46, level(3.0)).rgb;
            float3 lens = through * 0.87 + u.sunColor.rgb * smoothstep(0.20, 0.66, q.y) * (0.36 + light * 0.28);
            col = mix(col, mix(lens, scattered, mist * 0.23), bead * 0.83);
        }
    }
    float2 v = uv - 0.5;
    col *= 1.0 - 0.24 * dot(v, v);
    float edge = hemDistance(uv, u);
    if (edge < 0.004) col = linen(uv, edge, col, u);
    // 极窄窗扇内沿，玻璃上的侧向反射。
    col *= 0.74 + 0.26 * smoothstep(0.0, 0.045, 1.0 - uv.x);
    col = mix(col, float3(0.034, 0.046, 0.055), smoothstep(0.990, 0.995, uv.x));
    return float4(saturate(col), 1);
}

struct BeadOut {
    float4 position [[position]];
    float2 uv;
    float2 local;
    float2 center [[flat]];
    float radius [[flat]];
    float phase [[flat]];
    float stretch [[flat]];
};

// 每颗水珠只光栅化自己的小矩形。无需为每个像素遍历全屏粒子。
vertex BeadOut beadVertex(
    uint vertexID [[vertex_id]], uint index [[instance_id]],
    constant ShieldUniforms& u [[buffer(0)]], constant PhysicsDroplet* beads [[buffer(1)]]
) {
    PhysicsDroplet d = beads[index];
    float2 corner = float2(vertexID & 1, vertexID >> 1) * 2.0 - 1.0;
    float wet = smoothstep(0.0, 0.70, u.wetness + d.radius * 23.0 - 0.16 * hash21(d.position));
    float radius = d.radius * wet * sqrt(u.wetness) * (1.07 + 0.17 * sin(d.wobblePhase * 7.32));
    float2 local = corner * 1.60;
    float2 uv = d.position + radius * local * float2(u.resolution.y / u.resolution.x, d.stretch);
    return {float4(uv.x * 2 - 1, 1 - uv.y * 2, 0, 1), uv, local, d.position, radius, d.wobblePhase, d.stretch};
}

fragment float4 beadFragment(
    BeadOut in [[stage_in]], constant ShieldUniforms& u [[buffer(0)]],
    texture2d<float> exterior [[texture(0)]], texture2d<float> history [[texture(1)]]
) {
    float2 p = in.local;
    float phase = in.phase;
    // 重力将液体聚到底部；接触线的固定点让每一颗轮廓不同。
    p.x += 0.12 * sin(phase) * p.y + 0.043 * cos(p.y * 4.0 + phase);
    p.x *= 1.0 - p.y * (0.12 + 0.09 * sin(phase * 3.0) + (in.stretch - 1.0) * 0.2);
    p.y += 0.065 * sin(phase + p.x * 3.7) + 0.024 * sin(phase * 2.3 + p.x * 8.2);
    float r = length(p);
    float aa = clamp(0.71 / max(0.1, in.radius * u.resolution.y), 0.035, 0.75);
    if (r > 1.0 + aa || in.uv.x > 0.993 || hemDistance(in.uv, u) < 0.001) discard_fragment();
    float coverage = 1.0 - smoothstep(1.0 - aa, 1.0 + aa, r);
    float haze = u.mist * innerFilm(history.sample(windowSampler, in.uv, level(0)).r);
    // 球冠外法线和水/空气界面的折射方向。球面透镜在玻璃内侧成倒像。
    float3 n = normalize(float3(p.x, p.y / in.stretch, sqrt(max(0.025, 1.0 - 0.94 * r * r))));
    float3 ray = refract(float3(0, 0, -1), n, 1.0 / 1.333);
    float2 sampleUV = 0.57 * in.center + 0.43 * float2(0.5, 0.48) + ray.xy * float2(1.18, 1.62) * (1.0 + 0.24 * sin(phase * 5.2));
    float3 glass = exterior.sample(windowSampler, in.uv, level(2.1)).rgb;
    float3 through = exterior.sample(windowSampler, sampleUV, level(0.48 + 1.45 * haze)).rgb;
    float3 col = mix(glass, through, 0.82 + 0.14 * sin(phase * 0.7));
    float edge = smoothstep(0.69, 1.04, r);
    col *= 1.0 - (0.48 - 0.16 * n.y) * edge;
    float skyLight = smoothstep(0.30, 0.88, n.y);
    col += skyLight * 0.08 * u.sunColor.rgb * u.dayFactor;
    float3 key = normalize(float3((u.lightPos.x - in.center.x) * 0.7, -0.65, 0.64));
    float direct = u.direct + cloudLight(in.center, u);
    float glint = pow(saturate(dot(n, key)), 74.0) * (0.21 + direct * 0.85);
    float caustic = exp(-abs(r - 0.76) * 13.0) * smoothstep(0.33, 0.74, n.y) * (0.08 + direct * (0.29 + 0.16 * sin(phase)));
    col += (glint + caustic) * u.sunColor.rgb;
    float sheen = exp(-abs(r - 0.92) * 34.0) * max(0.0, -n.y + 0.18 * sin(phase));
    col += sheen * mix(float3(0.13, 0.18, 0.24), float3(0.24, 0.29, 0.33), u.dayFactor);
    return float4(saturate(mix(col, glass, haze * 0.19)), coverage);
}
"""#
