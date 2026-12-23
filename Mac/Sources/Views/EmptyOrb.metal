#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

static float orbHash(float2 p) {
    float3 q = fract(float3(p.xyx) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

static float orbNoise(float2 p) {
    const float2 i = floor(p), f = fract(p), u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    return mix(mix(orbHash(i), orbHash(i + float2(1, 0)), u.x),
               mix(orbHash(i + float2(0, 1)), orbHash(i + float2(1, 1)), u.x), u.y);
}

/// The app icon's colours, dark to light: oxblood, red, orange, amber, yellow.
static float3 orbHeat(float x) {
    const float3 c[5] = { float3(0.30, 0.03, 0.02), float3(0.80, 0.14, 0.03), float3(0.96, 0.40, 0.04),
                          float3(0.98, 0.64, 0.10), float3(0.99, 0.86, 0.34) };
    const float v = saturate(x) * 4.0;
    const int i = int(min(floor(v), 3.0));
    return mix(c[i], c[i + 1], smoothstep(0.0, 1.0, v - float(i)));
}

/// How high the liquid stands at a point, in a few broad folds. `turn` comes back as a second, slower field.
static float orbFold(float2 p, float time, thread float &turn) {
    const float2 q = float2(orbNoise(p + float2(time * 0.050, -time * 0.035)),
                            orbNoise(p + float2(5.2 - time * 0.040, 1.3 + time * 0.045)));
    const float2 r = float2(orbNoise(p + 2.3 * q + float2(1.7 + time * 0.060, 9.2)),
                            orbNoise(p + 2.3 * q + float2(8.3, 2.8 - time * 0.055)));
    turn = r.y;
    return 0.5 + 0.5 * sin(6.2831853 * (0.95 * r.x + 0.55 * q.y + 0.22 * p.x));
}

/// Browsa's orb from the app icon, huge and at rest. Quiet, it's liquid in the Space's own colour; the
/// icon's heat comes up in it around `pointer`, and all over as `wake` goes to 1. Only the orb and a little
/// light around it are drawn, so whatever is behind shows everywhere else. `heat` is 0 for a private Space.
[[ stitchable ]] half4 emptyOrb(float2 position, half4 color, float2 center, float radius, float time,
                                float2 pointer, float wake, float3 tint, float dark, float heat, float shown) {
    const float2 q = (position - center) / radius;
    const float d = length(q);
    if (d > 1.7 || shown <= 0.0) { return half4(0.0h); }

    // Where the warmth is: around the pointer, and always a little in one slow drifting place.
    const float2 away = (position - pointer) / radius;
    const float2 roam = q - float2(-0.42 + 0.16 * sin(time * 0.11), -0.40 + 0.14 * cos(time * 0.09));
    const float near = exp(-dot(away, away) * 3.2);
    const float warm = heat * saturate(0.42 * exp(-dot(roam, roam) * 4.5) + near * 0.95 + wake);

    // Light in the air around it.
    const float air = exp(-max(d - 1.0, 0.0) * 6.5) * (1.0 - smoothstep(1.25, 1.7, d));
    const float side = 0.35 + 0.65 * saturate(0.5 - 0.7 * dot(q, normalize(float2(0.55, 0.8))));
    const float3 airTint = mix(tint, orbHeat(0.55), warm);
    const float airAlpha = air * side * mix(dark > 0.5 ? 0.16 : 0.12, 0.34, warm);

    const float cover = 1.0 - smoothstep(1.0 - 1.5 / radius, 1.0 + 0.5 / radius, d);
    float3 body = float3(0.0);
    if (cover > 0.0) {
        const float z = sqrt(max(1.0 - d * d, 0.0));
        // Wrapped round the ball: the folds crowd together towards the edge.
        const float2 p = q / (0.50 + 0.62 * z) * 0.92 + 3.1;
        float turn, skip;
        const float h = orbFold(p, time, turn);
        const float e = 0.015;
        const float2 slope = float2(orbFold(p + float2(e, 0), time, skip) - h, orbFold(p + float2(0, e), time, skip) - h) / e;
        const float3 n = normalize(float3(q - slope * 0.085 * (0.3 + 0.7 * z), z + 0.12));
        const float3 lamp = normalize(float3(-0.55, -0.70, 0.62));
        const float light = saturate(dot(n, lamp));
        const float gloss = pow(saturate(dot(reflect(-lamp, n), float3(0, 0, 1))), 26.0);
        const float rim = pow(1.0 - z, 3.0);

        // At rest: one colour, close to the page, shaped only by light.
        const float3 low = dark > 0.5 ? tint * 0.10 + 0.045 : mix(float3(0.70), tint, 0.50);
        const float3 high = dark > 0.5 ? tint * 0.42 + 0.10 : mix(float3(0.94), tint, 0.20);
        float3 still = mix(low, high, saturate(0.10 + 0.58 * light + 0.26 * h));
        still += gloss * (dark > 0.5 ? 0.12 : 0.10);

        // Awake: the icon. Dark in the hollows, yellow on the crests, green and aqua where a fold turns over.
        float3 lit = orbHeat(0.06 + 0.72 * h * (0.55 + 0.45 * light) + 0.20 * light);
        const float band = (turn - 0.60) / 0.075;
        const float streak = exp(-band * band) * smoothstep(0.35, 0.75, h);
        lit = mix(lit, mix(float3(0.42, 0.80, 0.16), float3(0.20, 0.72, 0.82), smoothstep(-0.6, 0.9, band)), 0.82 * streak);
        lit = lit * (0.72 + 0.42 * light) + float3(1.0, 0.93, 0.78) * gloss * 0.55;

        // Warmth climbs the crests before it fills the hollows, so it spreads like liquid, not like a lamp.
        const float melt = smoothstep(0.0, 1.0, saturate(warm * 1.55 - 0.42 * (1.0 - h)));
        body = mix(still, lit, melt);
        // In light mode the edge can't get lighter than the page, so it's only warmed.
        body += rim * side * mix(tint * 0.20, float3(1.0, 0.62, 0.28) * 0.55, max(melt, 0.35 * heat)) * (dark > 0.5 ? 1.0 : 0.3);
    }
    // A trace of grain, too fine to see, so the long soft fades have no rings in them.
    const float grain = (orbHash(position + fract(time) * 61.0) - 0.5) / 90.0;
    const float airOut = saturate(airAlpha + grain * smoothstep(0.0, 0.04, airAlpha)) * (1.0 - cover);
    const float3 premultiplied = (body + grain) * cover + airTint * airOut;
    return half4(half3(saturate(premultiplied)), half(cover + airOut)) * half(shown);
}
