#include <metal_stdlib>
using namespace metal;

// A zapped element coming apart: its picture is cut into small tiles that lie exactly where the element was,
// then let go one after another from where you clicked, glow for a moment and drift off.

struct ZapDustParams {
    float2 view;      // the page view, in points
    float2 origin;    // the element's top left in it
    float2 size;      // the element
    float2 click;     // where it starts
    uint2 grid;       // tiles across and down
    float time;
    float reach;      // from the click to the element's furthest corner
};

struct ZapDustVertex {
    float4 position [[position]];
    float2 uv;
    float2 corner;    // -1 to 1 across the tile
    float round;      // 0 a square tile, 1 a round grain
    float alpha;
    float ember;
    float heat;
};

static float zapHash(float2 p) {
    float3 q = fract(float3(p.xyx) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

static float zapNoise(float2 p) {
    const float2 i = floor(p), f = fract(p), u = f * f * (3.0 - 2.0 * f);
    return mix(mix(zapHash(i), zapHash(i + float2(1, 0)), u.x),
               mix(zapHash(i + float2(0, 1)), zapHash(i + float2(1, 1)), u.x), u.y);
}

/// Which way the air moves at a point: round in eddies, never piling the dust up in one place.
static float2 zapCurl(float2 p) {
    const float e = 0.1, h = zapNoise(p);
    return float2(zapNoise(p + float2(0, e)) - h, h - zapNoise(p + float2(e, 0))) / e;
}

vertex ZapDustVertex zapDustVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant ZapDustParams &d [[buffer(0)]]) {
    const float2 corners[6] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, -1), float2(1, 1), float2(-1, 1) };
    const float2 corner = corners[vid];
    const float2 cell = float2(iid % d.grid.x, iid / d.grid.x), tile = d.size / float2(d.grid);
    const float2 home = d.origin + (cell + 0.5) * tile;
    const float a = zapHash(cell + 0.7), b = zapHash(cell + 41.3);

    const float2 out = home - d.click;
    // A little under zero at the click, so the first grains are already moving in the first frame.
    const float delay = -0.09 + 0.48 * length(out) / max(d.reach, 1.0) + 0.16 * zapNoise(home / 46.0) + 0.05 * a;
    const float p = saturate((d.time - delay) / (0.60 + 0.55 * b));
    const float go = p * p * (1.6 - 0.6 * p);

    float2 at = home;
    at += zapCurl(home / 90.0 + float2(0, d.time * 0.35)) * 34.0 * go;
    at += float2(16.0 + 34.0 * a, -34.0 - 74.0 * b) * go;
    at += out / max(length(out), 1.0) * 22.0 * go;

    const float scale = (1.0 + 0.35 * smoothstep(0.0, 0.15, p)) * (1.0 - 0.85 * smoothstep(0.2, 1.0, p));
    const float2 point = at + corner * tile * 0.5 * scale;

    ZapDustVertex v;
    v.position = float4(point.x / d.view.x * 2.0 - 1.0, 1.0 - point.y / d.view.y * 2.0, 0.0, 1.0);
    v.uv = (cell + 0.5 + corner * 0.5) / float2(d.grid);
    v.corner = corner;
    v.round = smoothstep(0.0, 0.12, p);
    v.alpha = p >= 1.0 ? 0.0 : 1.0 - smoothstep(0.45, 1.0, p);
    v.ember = smoothstep(0.0, 0.08, p) * (1.0 - smoothstep(0.10, 0.62, p)) * (0.45 + 0.55 * a);
    v.heat = saturate(1.0 - p * 1.7 + 0.25 * (b - 0.5));
    return v;
}

fragment float4 zapDustFragment(ZapDustVertex v [[stage_in]], texture2d<float> picture [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    const float grain = 1.0 - smoothstep(0.75, 1.0, length(v.corner));
    float4 c = picture.sample(s, v.uv);
    // The app icon's heat: yellow as it catches, cooling through orange to red.
    const float3 hot = v.heat > 0.5 ? mix(float3(0.97, 0.45, 0.05), float3(1.0, 0.84, 0.32), v.heat * 2.0 - 1.0)
                                    : mix(float3(0.80, 0.14, 0.03), float3(0.97, 0.45, 0.05), v.heat * 2.0);
    c = mix(c, float4(hot, 1.0), v.ember * 0.8);
    return c * v.alpha * mix(1.0, grain, v.round);
}
