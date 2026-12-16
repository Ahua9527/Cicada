// 三种透明光学材质共用的天光散射、擦雾雨窗与物理水珠着色器（直接叠加在真实窗口之上，无内置风景画）。
let rainWindowOptics = #"""

constexpr sampler windowSampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);

// 两层云的透光量缓慢错开，沿真实太阳入射方向在白纱、玻璃与雾面上形成自然明暗波动。
static float cloudLight(float2 uv, constant ShieldUniforms& u) {
    float2 d = (uv - u.lightPos) * float2(u.resolution.x / max(1.0, u.resolution.y), 1.0);
    float across = d.x + d.y * (u.lightPos.x - 0.5) * 1.7;
    float t = u.time * (0.105 + 0.20 * u.wind);
    float light = 0.25 * sin(7.0 * across + t) + 0.12 * sin(13.0 * across - d.y * 2.1 + t * 1.67 - 1.2);
    return light * u.direct * smoothstep(0.0, 0.46, u.clouds);
}

// 内侧水汽膜：指尖擦过后透出底层真实窗口，随后 4 秒自然复雾。
static float innerFilm(float wipe) {
    return 1.0 - 0.92 * smoothstep(0.0, 0.90, wipe);
}

// 实况降雨丝与飘雪粒子层（仅在实况天气有雨/雪时出现，透明叠在真实窗口与玻璃上）。
static float4 weatherPrecipitation(
    float2 uv,
    constant ShieldUniforms& u,
    constant PhysicsSnowflake* snow
) {
    float aspect = u.resolution.x / max(1.0, u.resolution.y);
    float3 col = float3(0.0);
    float alpha = 0.0;

    if (u.rain > 0.03) {
        float2 q = float2(uv.x * aspect + uv.y * u.wind * 0.35, uv.y);
        q *= float2(88.0, 7.5);
        float variation = hash21(float2(floor(q.x), 14.3));
        q.y += variation * 3.72 - u.time * (2.6 + variation * 1.8);
        float2 id = floor(q);
        float2 center = 0.25 + hash22(id) * 0.50;
        float2 delta = (fract(q) - center) * float2(4.4, 4.8);
        float streak = exp(-dot(delta, delta)) * step(1.0 - u.rain * 0.52, hash21(id + 23.1));
        float3 rainTint = mix(float3(0.68, 0.78, 0.92), float3(0.92, 0.96, 1.0), u.dayFactor);
        col += rainTint * streak * u.rain * 0.45;
        alpha = max(alpha, streak * u.rain * 0.34);
    }

    if (u.snowFactor > 0.03) {
        uint count = min(u.snowCount, 64u);
        for (uint i = 0; i < count; ++i) {
            PhysicsSnowflake s = snow[i];
            float2 d = (uv - s.position) * float2(aspect, 1.0);
            float dist = length(d);
            float r = s.size * 1.35;
            if (dist < r * 2.1) {
                float angle = atan2(d.y, d.x) + s.phase;
                float hexStar = 0.74 + 0.26 * cos(angle * 6.0);
                float core = 1.0 - smoothstep(r * 0.25, r * hexStar, dist);
                float bokeh = exp(-pow(dist / max(0.001, r * 1.05), 2.0)) * 0.48;
                float twinkle = 0.78 + 0.22 * sin(u.time * 2.8 + s.phase * 2.0);
                float weight = (core * 0.82 + bokeh) * u.snowFactor * (0.35 + 0.65 * s.depth) * twinkle;
                col += float3(0.93, 0.97, 1.0) * weight * 0.78;
                alpha = max(alpha, weight * 0.58);
            }
        }
    }

    return float4(saturate(col), saturate(alpha));
}

fragment float4 rainFogFragment(
    VertexOut in [[stage_in]],
    constant ShieldUniforms& u [[buffer(0)]],
    constant PhysicsSnowflake* snow [[buffer(1)]],
    texture2d<float> history [[texture(0)]]
) {
    float2 uv = in.uv;
    float aspect = u.resolution.x / max(1.0, u.resolution.y);
    float2 p = uv * float2(aspect, 1.0);
    float2 tracks = history.sample(windowSampler, uv).rg;
    float film = innerFilm(tracks.x);
    float trail = smoothstep(0.01, 0.94, tracks.y);
    float2 trailSlope = float2(dfdx(trail), dfdy(trail)) * u.resolution.y * 0.003;
    float rim = length(float2(dfdx(tracks.x), dfdy(tracks.x))) * u.resolution.y * 0.022;

    float body = fbm(p * float2(5.8, 3.2));
    float grain = hash21(floor(in.position.xy)) - 0.5;
    float drying = noise2D(p * float2(36.0, 24.0)) * 0.12 + body;
    float mist = saturate(u.mist * (0.50 + drying * 0.95) + pow(uv.y, 4.0) * 0.11) * film;
    float light = cloudLight(uv, u);

    // 随真实昼夜、日照高度与云量自动演进的凝雾基底色（叠加在真实模糊窗口上方）
    float3 nightVapor = float3(0.08, 0.13, 0.21);
    float3 dayVapor = mix(float3(0.66, 0.74, 0.80), float3(0.56, 0.44, 0.35), u.goldenFactor * 0.72);
    float3 overcastVapor = float3(0.46, 0.53, 0.60);
    float3 baseDayVapor = mix(dayVapor, overcastVapor, smoothstep(0.35, 0.98, u.clouds) * 0.60);
    float3 col = mix(nightVapor, baseDayVapor, u.dayFactor);

    // 太阳方向微光散射 + 雾面颗粒肌理 + 指尖擦拭湿边 + 雨珠滑落湿道
    float2 toSun = (uv - u.lightPos) * float2(aspect, 1.0);
    float sunGlow = exp(-dot(toSun, toSun) * 2.4) * (0.14 + 0.34 * u.direct);
    col += u.sunColor.rgb * (sunGlow + max(0.0, light) * 0.18) * (0.45 + 0.55 * mist);
    col += (body - 0.48) * (0.045 * film + 0.075 * mist);
    col += grain * 0.018 * (mist + 0.22);
    col += u.sunColor.rgb * rim * exp(-abs(tracks.x - 0.40) * 8.0) * u.mist * 0.16;
    col += float3(0.84, 0.92, 0.99) * trail * (1.0 - trail) * (0.12 + 0.18 * drying)
         + u.sunColor.rgb * trailSlope.x * (0.035 + max(0.0, light) * 0.03);

    // 凝结微雾透明度：起雾区域柔和遮挡防窥，擦净区域直接通透露出底层真实窗口
    float baseAlpha = mix(0.74, 0.62, u.dayFactor);
    float alpha = mix(0.06, baseAlpha, mist * (1.0 - 0.45 * trail));
    alpha = max(alpha, rim * 0.22);

    // 针尖凝结细珠（只出现在未被滑落水珠带走的雾面上）
    if (u.wetness > 0.05) {
        float2 cell = p * 46.0;
        float2 id = floor(cell);
        float2 point = hash22(id);
        float density = smoothstep(0.38, 0.78, drying) * (0.50 + u.rain * 0.60);
        if (point.x < density) {
            float2 q = (fract(cell) - (hash22(id + 4.7) * 0.72 + 0.14)) * 15.0;
            float size = (0.30 + 1.18 * point.y * point.y) * u.wetness;
            float bead = (1.0 - trail) * (1.0 - smoothstep(size * 0.23, size + 0.43, length(q)));
            float3 beadSpec = u.sunColor.rgb * smoothstep(0.18, 0.66, q.y) * (0.32 + max(0.0, light) * 0.26);
            col = mix(col, col * 0.82 + beadSpec, bead * 0.78);
            alpha = max(alpha, bead * 0.36);
        }
    }

    float4 precip = weatherPrecipitation(uv, u, snow);
    col = mix(col, col + precip.rgb, precip.a);
    alpha = max(alpha, precip.a);

    float2 v = uv - 0.5;
    col *= 1.0 - 0.14 * dot(v, v);
    col = softHighlightRolloff(col);
    return float4(saturate(col), clamp(alpha, 0.0, 0.88));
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

// 每颗水珠只光栅化自己的小矩形，透明光学水滴直接浮在真实桌面与玻璃上方。
vertex BeadOut beadVertex(
    uint vertexID [[vertex_id]], uint index [[instance_id]],
    constant ShieldUniforms& u [[buffer(0)]], constant PhysicsDroplet* beads [[buffer(1)]]
) {
    PhysicsDroplet d = beads[index];
    float2 corner = float2(vertexID & 1, vertexID >> 1) * 2.0 - 1.0;
    float wet = smoothstep(0.0, 0.70, u.wetness + d.radius * 23.0 - 0.16 * hash21(d.position));
    float radius = d.radius * wet * sqrt(max(0.0, u.wetness)) * (1.07 + 0.17 * sin(d.wobblePhase * 7.32));
    float2 local = corner * 1.60;
    float2 uv = d.position + radius * local * float2(u.resolution.y / max(1.0, u.resolution.x), d.stretch);
    return {float4(uv.x * 2 - 1, 1 - uv.y * 2, 0, 1), uv, local, d.position, radius, d.wobblePhase, d.stretch};
}

fragment float4 beadFragment(
    BeadOut in [[stage_in]], constant ShieldUniforms& u [[buffer(0)]],
    texture2d<float> history [[texture(0)]]
) {
    float2 p = in.local;
    float phase = in.phase;
    p.x += 0.12 * sin(phase) * p.y + 0.043 * cos(p.y * 4.0 + phase);
    p.x *= 1.0 - p.y * (0.12 + 0.09 * sin(phase * 3.0) + (in.stretch - 1.0) * 0.2);
    p.y += 0.065 * sin(phase + p.x * 3.7) + 0.024 * sin(phase * 2.3 + p.x * 8.2);
    float r = length(p);
    float aa = clamp(0.71 / max(0.1, in.radius * u.resolution.y), 0.035, 0.75);
    if (r > 1.0 + aa) discard_fragment();

    float coverage = 1.0 - smoothstep(1.0 - aa, 1.0 + aa, r);
    float haze = u.mist * innerFilm(history.sample(windowSampler, in.uv, level(0)).r);
    float3 n = normalize(float3(p.x, p.y / max(0.1, in.stretch), sqrt(max(0.025, 1.0 - 0.94 * r * r))));

    // 水珠透明光学折射边缘 + 底部新月焦散 + 顶部高光点（不遮死底层真实桌面）
    float3 bodyTint = mix(float3(0.16, 0.24, 0.34), float3(0.70, 0.78, 0.85), u.dayFactor);
    float edge = smoothstep(0.62, 1.02, r);
    float3 col = bodyTint * (1.0 - (0.48 - 0.16 * n.y) * edge);

    float3 key = normalize(float3((u.lightPos.x - in.center.x) * 0.7, -0.65, 0.64));
    float direct = u.direct + max(0.0, cloudLight(in.center, u));
    float glint = pow(saturate(dot(n, key)), 64.0) * (0.35 + direct * 0.85);
    float caustic = exp(-abs(r - 0.76) * 12.5) * smoothstep(0.30, 0.74, n.y) * (0.16 + direct * (0.38 + 0.14 * sin(phase)));
    col += (glint + caustic) * u.sunColor.rgb;

    float sheen = exp(-abs(r - 0.92) * 32.0) * max(0.0, -n.y + 0.18 * sin(phase));
    col += sheen * mix(float3(0.24, 0.32, 0.42), float3(0.65, 0.74, 0.82), u.dayFactor);
    col = softHighlightRolloff(col);

    float beadAlpha = coverage * saturate(0.28 + edge * 0.38 + (glint + caustic) * 0.55 + haze * 0.10);
    return float4(saturate(col), beadAlpha);
}
"""#
