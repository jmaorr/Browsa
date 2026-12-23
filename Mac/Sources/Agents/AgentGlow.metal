#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

static float glowHash(float2 p) {
    float3 q = fract(float3(p.xyx) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

static float glowNoise(float2 p) {
    const float2 i = floor(p), f = fract(p), u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    return mix(mix(glowHash(i), glowHash(i + float2(1, 0)), u.x),
               mix(glowHash(i + float2(0, 1)), glowHash(i + float2(1, 1)), u.x), u.y);
}

/// The app icon's colours, dark to light: oxblood, red, orange, amber, yellow.
static float3 glowHeat(float x) {
    const float3 c[5] = { float3(0.42, 0.05, 0.03), float3(0.84, 0.17, 0.03), float3(0.97, 0.42, 0.04),
                          float3(0.98, 0.64, 0.10), float3(0.99, 0.84, 0.32) };
    const float v = saturate(x) * 4.0;
    const int i = int(min(floor(v), 3.0));
    return mix(c[i], c[i + 1], smoothstep(0.0, 1.0, v - float(i)));
}

/// Light drifting in over the edges of a page an agent is using, as if it's under a spell: the app icon's
/// liquid colour in broad, slow folds, with a thin streak of green and aqua where one turns over. The
/// middle of the page stays clear to read. `radius` is the page card's corner.
[[ stitchable ]] half4 agentGlow(float2 position, half4 color, float2 size, float time, float strength, float radius) {
    const float reach = clamp(min(size.x, size.y) * 0.12, 34.0, 104.0);

    // How far in from the edges. The two sides are joined by one smooth curve, zero on both edges and
    // nowhere else, so the light rounds a corner without a seam or a flat patch.
    const float2 side = max(min(position, size - position), 0.01);
    const float edge = side.x * side.y / pow(dot(side * side * side, side), 0.25);
    // Nothing reaches this far: most of the page costs nothing to draw.
    if (edge > reach * 2.2) { return half4(0.0h); }

    // Noise bent by noise, slow and large: that's what makes it pour rather than flicker.
    const float2 p = position / 300.0;
    const float2 q = float2(glowNoise(p + float2(time * 0.07, -time * 0.05)),
                            glowNoise(p + float2(5.2 - time * 0.06, 1.3 + time * 0.065)));
    const float2 r = float2(glowNoise(p + 2.2 * q + float2(1.7 + time * 0.09, 9.2)),
                            glowNoise(p + 2.2 * q + float2(8.3, 2.8 - time * 0.08)));
    const float flow = glowNoise(1.25 * p + 2.0 * r + 3.7);

    const float breath = 1.0 + 0.08 * sin(time * 0.8);
    const float depth = reach * (0.30 + 0.72 * smoothstep(0.15, 0.85, flow)) * breath;
    const float body = exp(-pow(edge / depth, 1.35));

    // Hotter where the light is thicker, as in the icon, with the folds running through it.
    float3 tint = glowHeat(0.16 + 0.62 * smoothstep(0.12, 0.88, r.x) + 0.18 * body - 0.08);
    // The streak: a narrow band of the fold, green on one side and aqua on the other.
    const float band = (r.y - 0.60) / 0.085;
    const float streak = exp(-band * band) * smoothstep(0.35, 0.7, q.x);
    tint = mix(tint, mix(float3(0.45, 0.80, 0.18), float3(0.22, 0.74, 0.82), smoothstep(-0.7, 0.9, band)), 0.85 * streak);
    // A soft sheen along the top of a fold.
    const float crest = (r.x - 0.70) / 0.07;
    const float sheen = exp(-crest * crest) * (1.0 - streak);
    tint = mix(tint, float3(1.0, 0.90, 0.68), 0.35 * sheen);

    // A bright line that follows the card's own corners.
    const float2 corner = max(radius - side, 0.0);
    const float inside = max(min(side.x, side.y) >= radius ? min(side.x, side.y)
                             : (corner.x > 0.0 && corner.y > 0.0 ? radius - length(corner) : min(side.x, side.y)), 0.0);
    const float rim = exp(-inside / 4.0);
    tint = mix(tint, float3(1.0, 0.80, 0.45), 0.45 * rim);

    const float fade = 1.0 - smoothstep(reach * 1.3, reach * 2.2, edge);
    // A trace of grain, too fine to see, so the long fade has no bands.
    const float grain = (glowHash(position + fract(time) * 61.0) - 0.5) / 128.0;
    const float alpha = saturate(body * (0.66 + 0.10 * sheen) + rim * 0.22 + grain * body) * fade * strength;
    return half4(half3(tint * alpha), half(alpha));
}
