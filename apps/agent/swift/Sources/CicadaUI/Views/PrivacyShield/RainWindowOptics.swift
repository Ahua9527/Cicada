// 三种幕帘共用的天空、降水和雨窗表面光学。
let rainWindowOptics = #"""
// 三种材质共享同一片天光。低分辨率绘制云层与远景，玻璃和水珠在各自的表面采样。
static float rainLayer(float2 p, float scale, float speed, float seed, constant ShieldUniforms& u) {
    float2 q = float2(p.x - p.y * u.crosswind * 0.38, p.y);
    q *= float2(58.0, 5.0) * scale;
    float lane = hash21(float2(floor(q.x), seed));
    q.y += lane * 5.4 - u.time * speed * (0.72 + 0.63 * lane);
    float2 id = floor(q) + seed;
    float2 r = hash22(id);
    float2 d = fract(q) - (0.20 + r * 0.60);
    float width = 0.018 + r.y * 0.027;
    float length = 0.05 + 0.11 * lane;
    float streak = (1.0 - smoothstep(0.0, width + 0.025, abs(d.x))) * (1.0 - smoothstep(0.0, length, abs(d.y)));
    return streak * smoothstep(0.96 - u.rain * 0.68, 1.0 - u.rain * 0.55, hash21(id + 17.8));
}

// 雨夜、薄暮时被雾和水珠散射的远处灯光，亮度随天光和能见度变化。
static float3 distantLights(float2 p, float scale, float seed) {
    float2 q = p * scale;
    float2 cell = floor(q) + seed;
    float2 r = hash22(cell);
    float2 d = fract(q) - (0.24 + 0.52 * hash22(cell + 7.1));
    float radius = 0.045 + r.x * r.x * 0.12;
    float r2 = dot(d, d) / (radius * radius);
    float falloff = exp(-1.25 * r2) + 0.12 * exp(-0.21 * r2);
    float3 tint = mix(float3(0.42, 0.74, 1), float3(1.0, 0.59, 0.26), step(0.35, r.y));
    return tint * falloff * smoothstep(0.57, 0.98, hash21(cell - 13.3));
}

fragment float4 skyFragment(VertexOut in [[stage_in]], constant ShieldUniforms& u [[buffer(0)]]) {
    float2 uv = in.uv;
    float aspect = u.resolution.x / u.resolution.y;
    float2 p = uv * float2(aspect, 1.0);
    float2 ray = (uv - u.lightPos) * float2(aspect, 1.0);
    float r2 = dot(ray, ray);
    float height = smoothstep(0.0, 0.74, uv.y);
    float day = u.dayFactor;
    float gold = u.goldenFactor;
    float3 nightTop = float3(0.023, 0.043, 0.097);
    float3 zenith = mix(nightTop, float3(0.26, 0.56, 0.84), day);
    zenith = mix(zenith, float3(0.30, 0.37, 0.56), gold);
    float3 horizon = mix(float3(0.13, 0.20, 0.31), float3(0.92, 0.94, 0.95), day);
    horizon = mix(horizon, float3(1.0, 0.61, 0.34), gold);
    float3 col = mix(zenith, horizon, height);
    float cloudCover = u.clouds;
    float2 wind = float2(u.drift * 0.024, u.time * 0.0009);
    float2 q = p * float2(2.8, 5.4) - wind;
    float high = fbm(q * 0.88 + float2(1.3, -0.72));
    float low = fbm(q * 1.53 - wind * 1.6 + float2(high, high * 0.63));
    float mass = high * 0.54 + low * 0.46;
    float cloud = smoothstep(0.69 - cloudCover * 0.57, 0.93 - cloudCover * 0.57, mass);
    float3 vapor = mix(float3(0.084, 0.115, 0.19), float3(0.86, 0.91, 0.96), day);
    vapor = mix(vapor, float3(0.70, 0.50, 0.46), gold * 0.82);
    vapor *= 1.05 - 0.37 * cloudCover * cloudCover + (0.46 - low) * 0.42;
    col = mix(col, vapor, saturate(cloud * 0.83 + cloudCover * cloudCover * 0.21));

    float transmittance = (1.0 - 0.84 * cloud) * u.direct;
    float broad = exp(-r2 * 3.0);
    float aureole = 0.25 * broad + 0.54 * exp(-r2 * 37.0) + 0.72 * exp(-r2 * 390.0);
    float sun = 1.0 - smoothstep(0.00032, 0.00062, r2);
    float beam = noise2D(float2(ray.x / max(0.21, ray.y + 0.52) * 12.0 - wind.x, 1.4));
    float shafts = (beam - 0.44) * 0.16 * cloudCover * smoothstep(0.03, 0.30, ray.y);
    col += u.sunColor.rgb * (aureole * transmittance + gold * broad * 0.27 + shafts * u.direct);
    col = mix(col, max(col, float3(1.0, 0.98, 0.85)), saturate(sun * transmittance * 2.9));

    // 近地雾与高空云层的漂移速率不同，夜间不绘制太阳。
    float2 nearP = p * float2(2.5, 5.8) - wind * 2.2;
    float mist = fbm(nearP + 9.1);
    float dusk = saturate(1.0 - day + gold * 0.7 + u.rain * 0.29);
    float horizonBand = smoothstep(0.52, 0.85, uv.y + 0.16 * (mist - 0.45));
    float3 ground = mix(float3(0.021, 0.043, 0.081), float3(0.19, 0.32, 0.41), day);
    ground += float3(0.18, 0.15, 0.13) * u.snowfall * (0.22 + 0.78 * day);
    ground = mix(ground, float3(0.34, 0.22, 0.23), gold);
    col = mix(col, ground * (0.64 + 0.72 * mist), horizonBand * 0.93);
    float fog = saturate(u.fog * (0.65 + 0.45 * mist) + u.rain * 0.17 * mist);
    col = mix(col, u.ambient.rgb * (0.91 + 0.21 * mist), fog);
    if (dusk > 0.001 && uv.y > 0.54) {
        float3 lights = distantLights(p, 10.3, 31.7) + 0.60 * distantLights(p, 18.0, 7.3);
        col += lights * dusk * horizonBand * (0.83 - 0.52 * fog);
    }
    if (u.rain > 0.001) {
        float rain = rainLayer(p, 1.7, 4.3, 5.1, u) * 0.21 + rainLayer(p, 0.94, 5.8, 13.4, u) * 0.42;
        col += mix(u.ambient.rgb, float3(1), 0.38) * rain * sqrt(u.rain);
    }
    return float4(saturate(col), 1);
}

struct SnowOut {
    float4 position [[position]];
    float2 local;
    float2 phaseDepth [[flat]];
};

vertex SnowOut snowVertex(uint vid [[vertex_id]], uint index [[instance_id]],
                          constant ShieldUniforms& u [[buffer(0)]], constant PhysicsSnowflake* snow [[buffer(1)]]) {
    PhysicsSnowflake s = snow[index];
    float2 corner = float2(vid & 1, vid >> 1) * 2.0 - 1.0;
    float2 uv = s.position + corner * s.size * 2.15 * float2(u.resolution.y / u.resolution.x, 1.0);
    return {float4(uv.x * 2 - 1, 1 - uv.y * 2, 0, 1), corner, float2(s.phase, s.depth)};
}

fragment float4 snowFragment(SnowOut in [[stage_in]], constant ShieldUniforms& u [[buffer(0)]]) {
    float depth = in.phaseDepth.y;
    float2 p = in.local;
    p.x *= 1 + 0.30 * sin(in.phaseDepth.x);
    float r2 = dot(p, p);
    float density = mix(0.52, 1.12, depth) * (1 - 0.28 * u.fog);
    float flake = mix(exp(-r2 * 5.3), 1.0 - smoothstep(0.02, 0.39, r2), (1.0 - smoothstep(0.2, 0.54, abs(depth - 0.46))));
    float3 color = mix(float3(0.63, 0.74, 0.91), float3(1.0), u.dayFactor);
    return float4(color, saturate(flake * density * sqrt(u.snowfall)));
}
// 擦过的玻璃先保持短暂清晰。随着微滴从边缘长回，透光率按光学厚度指数衰减。
static float clearFilm(float wipe, constant ShieldUniforms& u) {
    float growth = saturate(1.0 - wipe / 0.84);
    return exp(-4.0 * growth * growth) * (1.0 - smoothstep(0.72, 1.0, growth)) * u.reveal;
}

// 预烘焙与时间无关的雨窗静态底纹（body / drying / 仅边角计算 frostCrystal，跳过中心屏 fbm），仅在纵横比或尺寸变化时执行一次。
kernel void bakeRainStaticMap(
    texture2d<half, access::write> outTex [[texture(0)]],
    constant float& aspect [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint2 size = uint2(outTex.get_width(), outTex.get_height());
    if (any(gid >= size)) return;
    float2 uv = (float2(gid) + 0.5) / float2(size);
    float2 p = uv * float2(aspect, 1.0);
    float body = fbm(p * float2(5.8, 3.2));
    float drying = noise2D(p * float2(36.0, 24.0)) * 0.12 + body;
    float border = 1.0 - smoothstep(0.02, 0.38, min(min(uv.x, 1.0 - uv.x) * aspect, min(uv.y, 1.0 - uv.y)));
    float frostCrystal = 0.0;
    if (border > 0.001) {
        float ice = fbm(p * float2(39.0, 62.0) + 7.0 * body);
        frostCrystal = border * (0.12 + 0.54 * smoothstep(0.36, 0.75, ice + (drying - 0.5) * 0.47));
    }
    outTex.write(half4(half(body), half(drying * 0.5), half(frostCrystal), 1.0h), gid);
}

fragment half4 rainFogFragment(
    VertexOut in [[stage_in]],
    constant ShieldUniforms& u [[buffer(0)]],
    texture2d<half> history [[texture(0)]],
    texture2d<half> sky [[texture(1)]],
    texture2d<half> staticMap [[texture(2)]]
) {
    float2 uv = in.uv;
    float aspect = u.resolution.x / u.resolution.y;
    float2 p = uv * float2(aspect, 1.0);
    half2 tracks = history.sample(windowSamplerH, uv).rg;
    half wipe = half(clearFilm(float(tracks.x), u));
    half trail = smoothstep(0.11h, 0.97h, tracks.y) * smoothstep(0.02h, 0.30h, half(u.wetness));
    float2 trailSlope = float2(dfdx(float(trail)), dfdy(float(trail))) * u.resolution.y * 0.003f;
    half rim = half(length(float2(dfdx(float(tracks.x)), dfdy(float(tracks.x)))) * u.resolution.y * 0.016f);

    half3 sMap = staticMap.sample(windowSamplerH, uv).rgb;
    half body = sMap.r;
    half drying = sMap.g * 2.0h;
    half frostFactor = sMap.b;

    half grain = half(hash21(floor(in.position.xy))) - 0.5h;
    half mist = saturate((0.17h + half(u.mist) * 0.76h) * (0.5h + drying) + half(pow(uv.y, 4.0f)) * 0.09h);
    float2 offset = (0.002f + 0.013f * float(mist)) * float2(1.0f / aspect, 1.0f);
    half3 scene = sky.sample(windowSamplerH, uv).rgb;
    half3 scattered = sky.sample(windowSamplerH, uv + offset).rgb + sky.sample(windowSamplerH, uv - offset).rgb
                    + sky.sample(windowSamplerH, uv + float2(offset.x, -offset.y)).rgb
                    + sky.sample(windowSamplerH, uv + float2(-offset.x, offset.y)).rgb;
    half3 col = mix(scene, scattered * 0.25h, 0.68h * mist);
    half3 film = mix(half3(u.ambient.rgb), half3(0.71h, 0.79h, 0.89h), half(u.frost) * 0.31h);
    col = mix(col, film, mist * 0.54h);
    col += (body - 0.47h) * (0.045h + 0.10h * mist);
    col += grain * (0.011h + 0.034h * mist);
    col = mix(col, scene, trail * 0.48h);
    col += half3(u.sunColor.rgb) * (0.09h * min(1.0h, rim) + half(clamp(trailSlope.x, -0.7f, 0.7f)) * 0.058h + 0.11h * trail * (1.0h - trail));
    if (u.frost > 0.001f) {
        col = mix(col, half3(0.79h, 0.90h, 1.0h), half(u.frost) * frostFactor);
    }

    // 贴在玻璃上的细小凝结珠，不跟随远处的风场平移。
    if (u.wetness > 0.01f) {
        float2 cell = p * 58.0f;
        float2 id = floor(cell);
        float2 point = hash22(id);
        half density = smoothstep(0.34h, 0.71h, drying) * half(0.46f + u.rain * 0.52f);
        float2 q = (fract(cell) - (hash22(id + 4.7f) * 0.72f + 0.14f)) * 10.0f;
        half size = half((0.34f + 0.86f * point.y * point.y) * sqrt(u.wetness));
        half bead = (1.0h - trail) * (1.0h - smoothstep(size * 0.30h, size + 0.31h, half(length(q))));
        half sheen = smoothstep(0.02h, 0.65h, half(q.y)) + 0.52h * smoothstep(0.32h, 0.71h, half(-q.y));
        col += (sheen * half3(u.sunColor.rgb) * 0.40h - col * 0.23h) * bead * smoothstep(half(point.x), half(point.x) + 0.06h, density);
    }
    float2 v = uv - 0.5f;
    col *= half(1.0f - 0.19f * dot(v, v));
    half snowLight = half(u.snowfall) * max(0.0h, scene.b - scattered.b * 0.25h);
    col = half3(softHighlightRolloff(float3(col))) + half3(0.84h, 0.91h, 1.0h) * snowLight * 0.70h;
    half a = 1.0h - 0.97h * wipe;
    return half4(saturate(col) * a, a);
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

vertex BeadOut beadVertex(
    uint vertexID [[vertex_id]], uint index [[instance_id]],
    constant ShieldUniforms& u [[buffer(0)]], constant PhysicsDroplet* beads [[buffer(1)]]
) {
    PhysicsDroplet d = beads[index];
    float2 corner = float2(vertexID & 1, vertexID >> 1) * 2.0 - 1.0;
    // 变长时收窄，保持投影面积。相位取自水珠自身，避免移动时按位置重采样导致闪烁。
    float radius = d.radius * sqrt(u.wetness / d.stretch);
    float2 local = corner * 1.52;
    float2 uv = d.position + radius * local * float2(u.resolution.y / u.resolution.x, d.stretch);
    return {float4(uv.x * 2 - 1, 1 - uv.y * 2, 0, 1), uv, local, d.position, radius, d.wobblePhase, d.stretch};
}

fragment float4 beadFragment(
    BeadOut in [[stage_in]], constant ShieldUniforms& u [[buffer(0)]],
    texture2d<float> history [[texture(0)]], texture2d<float> sky [[texture(1)]]
) {
    float2 p = in.local;
    float phase = in.phase;
    // 接触线轻微不规则。滑落时上端收尖、下端积水。
    p.x += 0.064 * sin(phase) * p.y + 0.031 * cos(p.y * 4.0 + phase);
    p.x *= 1.0 - p.y * (0.073 + 0.06 * sin(phase * 3.0) + (in.stretch - 1.0) * 0.28);
    p.y += 0.04 * sin(phase + p.x * 3.7) + 0.015 * sin(phase * 2.3 + p.x * 8.2);
    float r = length(p);
    float aa = clamp(0.72 / max(0.1, in.radius * u.resolution.y), 0.023, 0.75);
    if (r > 1.0 + aa) discard_fragment();
    float coverage = 1.0 - smoothstep(1.0 - aa, 1.0 + aa, r);
    float wipe = clearFilm(history.sample(windowSampler, in.uv, level(0)).r, u);
    float3 n = normalize(float3(p.x, p.y / in.stretch, sqrt(max(0.018, 1.0 - 0.98 * r * r))));

    // 球冠水滴像小凸透镜。用水的折射率把同一片天光倒映到珠内，边缘转为暗部反射。
    float3 ray = refract(float3(0, 0, -1), n, 1.0 / 1.333);
    float2 aspect = float2(u.resolution.y / u.resolution.x, 1);
    float2 offset = (ray.xy / max(0.15, -ray.z)) * aspect;
    float2 refUV = in.center + offset * (1.1 + min(in.radius * 22, 0.34));
    float3 transmitted = sky.sample(windowSampler, refUV, level(0)).rgb;
    float3 reflected = sky.sample(windowSampler, in.center + aspect * n.xy * 0.42, level(0)).rgb;
    float fresnel = 0.02 + 0.98 * pow(1.0 - n.z, 4.0);
    float3 col = mix(transmitted, reflected, fresnel);
    float edge = smoothstep(0.64, 1.0, r);
    col *= 0.85 - 0.52 * edge - 0.18 * max(0.0, -n.y);
    float2 sun = (u.lightPos - in.center) / aspect;
    float3 key = normalize(float3(clamp(sun.x, -0.65, 0.65), min(-0.32, sun.y - 0.21), 0.77));
    float spec = pow(saturate(dot(n, key)), 89.0);
    float crescent = exp(-abs(r - 0.76) * 12.0) * smoothstep(0.31, 0.82, -dot(n.xy, key.xy) * 1.5);
    float glint = spec * (0.61 + u.direct) + crescent * (0.32 + 0.64 * u.direct);
    float rim = exp(-abs(r - 0.92) * 29.0) * max(0.0, -n.y);
    float3 white = mix(float3(0.85, 0.93, 1.0), u.sunColor.rgb, 0.41 + 0.46 * u.direct);
    col += white * (glint + 0.36 * rim);
    float opacity = saturate(0.59 + 0.28 * edge + 0.7 * glint) * (1.0 - 0.96 * wipe);
    return float4(saturate(col), coverage * opacity);
}
"""#
