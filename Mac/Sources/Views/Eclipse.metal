#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

static float eclipseHash(float2 p) {
    float3 q = fract(float3(p.xyx) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

static float eclipseNoise(float2 p) {
    const float2 i = floor(p), f = fract(p), u = f * f * (3.0 - 2.0 * f);
    return mix(mix(eclipseHash(i), eclipseHash(i + float2(1, 0)), u.x),
               mix(eclipseHash(i + float2(0, 1)), eclipseHash(i + float2(1, 1)), u.x), u.y);
}

/// Browsa's orb gone out: a black disc with light only at its edge, uneven, and brightest in one place (`turn`,
/// an angle). `strength` is how much light is left: 0 is none, 1 the usual, more when it's coming back.
[[ stitchable ]] half4 eclipse(float2 position, half4 color, float2 center, float radius, float3 tint,
                               float strength, float turn) {
    const float2 q = (position - center) / radius;
    const float d = length(q);
    const float2 way = q / max(d, 0.001);
    const float toBright = saturate(0.5 + 0.5 * dot(way, float2(cos(turn), sin(turn))));

    // Streamers: long, fine rays of different lengths. Noise along the circle itself, so there's no seam.
    const float ray = 0.6 * eclipseNoise(way * 3.2 + 11.0) + 0.4 * eclipseNoise(way * 11.0 + 4.0);
    const float reach = mix(16.0, 4.2, ray * (0.35 + 0.65 * toBright));
    const float out = max(d - 1.0, 0.0);
    const float corona = exp(-out * reach) * (0.10 + 0.50 * ray) * mix(0.35, 1.0, toBright);

    // The edge: a hairline all round, and the one bead where the light breaks through.
    const float edge = abs(d - 1.0) * radius;
    const float line = exp(-edge * edge / 2.2) * mix(0.30, 1.0, toBright * toBright);
    const float spot = pow(toBright, 90.0);
    const float bead = spot * exp(-abs(d - 1.0) * 30.0);

    const float inside = 1.0 - smoothstep(1.0 - 1.5 / radius, 1.0, d);
    const float light = strength * (corona * (1.0 - inside) + 0.9 * line);
    // White-hot where it's brightest.
    float3 lit = tint * light + mix(tint, float3(1.0), 0.75) * strength * (0.55 * line * toBright + 0.9 * bead);

    const float3 sky = float3(0.043, 0.043, 0.051);
    const float3 disc = float3(0.012, 0.012, 0.016);
    // A trace of grain, so the long fades have no rings in them.
    const float grain = (eclipseHash(position) - 0.5) / 110.0;
    return half4(half3(saturate(mix(sky, disc, inside) + lit + grain)), 1.0h);
}
