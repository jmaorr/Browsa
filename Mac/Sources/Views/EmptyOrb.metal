#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// Browsa's orb: one smooth surface of slow liquid, coloured only by its height. There's no lamp and no gloss.
// What looks like light is the surface climbing through the ramp of colours from `OrbColors`.

constant float orbSwirl = 0.38, orbFolds = 1.6, orbLift = 0.4, orbLow = 0.06, orbHigh = 0.72, orbRim = 0.46;

static float orbGrain(float2 p) {
    float3 q = fract(float3(p.xyx) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

/// The colour at a height, with how solid it is there: the lowest parts open onto the inside of the ball.
/// A smooth curve through all eleven colours: straight steps between them show as stripes at this size.
static float4 orbColor(float x, device const float *ramp) {
    const float at[11] = { 0, 0.10, 0.22, 0.34, 0.46, 0.60, 0.70, 0.78, 0.86, 0.93, 1 };
    const float solid[11] = { 0, 0.30, 0.80, 0.95, 1, 1, 1, 1, 1, 1, 1 };
    x = saturate(x);
    int i = 0;
    while (i < 9 && x > at[i + 1]) { i++; }
    const int n[4] = { max(i - 1, 0), i, i + 1, min(i + 2, 10) };
    float4 c[4];
    for (int k = 0; k < 4; k++) { c[k] = float4(ramp[n[k] * 3], ramp[n[k] * 3 + 1], ramp[n[k] * 3 + 2], solid[n[k]]); }
    const float wide = at[i + 1] - at[i], t = (x - at[i]) / wide, t2 = t * t, t3 = t2 * t;
    const float4 leaving = (c[2] - c[0]) / (at[n[2]] - at[n[0]]) * wide, arriving = (c[3] - c[1]) / (at[n[3]] - at[n[1]]) * wide;
    return saturate((2 * t3 - 3 * t2 + 1) * c[1] + (t3 - 2 * t2 + t) * leaving + (3 * t2 - 2 * t3) * c[2] + (t3 - t2) * arriving);
}

/// Stirs the plane with three slow sines, each bending the last: thick liquid, with no noise in it. Everything
/// moves in circles, so a full `turn` comes back to where it began.
static float2 orbStir(float2 p, float2 s, float turn) {
    for (int k = 1; k < 4; k++) {
        const float i = float(k), way = (k % 2 == 0 ? -turn : turn) + s.x * i;
        p += orbSwirl / i * sin(i * 1.35 * p.yx + s * (1.0 + 0.7 * i) + 0.9 * float2(cos(way), sin(way)));
    }
    return p;
}

/// One fold: which side of it a point is on (`line`), and how soft it is there. Sharp at one end, melting at the other.
static float orbFold(float2 w, float angle, float2 middle, float curl, thread float &soft) {
    const float2 d = float2(cos(angle), sin(angle)), v = w - middle;
    const float along = dot(v, float2(-d.y, d.x));
    soft = mix(0.012, 0.6, smoothstep(-0.7, 0.8, along));
    return dot(v, d) + curl * along * along;
}

/// Lays one sheet over another: bright at the crest, in shadow just beneath it.
static float orbOver(float under, float top, float line, float soft, float pixel) {
    const float sharp = 1.0 - smoothstep(0.02, 0.5, soft);
    top += orbLift * 1.05 * exp(-max(line, 0.0) / 0.26) * sharp;
    under *= 1.0 - 0.8 * exp(min(line, 0.0) / 0.30) * sharp;
    soft = max(soft, pixel);
    return mix(under, top, smoothstep(-soft, soft, line));
}

/// Two sheets of liquid, folded over each other and circling the middle, so there's always a fold in view.
/// `pixel` is how much of the surface one point covers: no edge is sharper than that.
static float orbHeight(float2 p, float4 seed, float turn, float pixel) {
    const float2 w = orbStir(p, seed.xy, turn) - orbStir(float2(0), seed.xy, turn);
    const float2 u = orbStir(p * 0.9, seed.zw, turn) - orbStir(float2(0), seed.zw, turn);
    const float a = 0.5 + 0.5 * sin(orbFolds * (w.x + 0.55 * w.y) + seed.x * 3.0 + 0.8 * sin(turn + seed.y));
    const float b = 0.5 + 0.5 * sin(orbFolds * 1.15 * (u.x - 0.5 * u.y) + seed.z * 3.0 + 0.8 * cos(turn));
    float soft;
    const float2 m1 = 0.16 * float2(cos(seed.z - turn), sin(seed.z - turn));
    const float l1 = orbFold(w * 0.55 + p * 0.45, seed.w + turn + 0.5 * sin(turn), m1, 0.45 * sin(turn + seed.x), soft);
    const float h = orbOver(0.10 + 0.72 * a, 0.52 + 0.52 * b, l1, soft, pixel);
    const float2 m2 = 0.34 * float2(cos(turn + seed.w + 2.0), sin(turn + seed.w + 2.0));
    const float l2 = orbFold(u * 0.55 + p * 0.45, seed.w + 2.4 - turn, m2, 0.8 + 0.3 * sin(2.0 * turn), soft);
    const float c = 1.06 - 0.74 * smoothstep(0.0, 1.1, l2) + 0.22 * sin(orbFolds * 1.3 * (u.y + w.x) + seed.y);
    return orbOver(h, c, l2, soft, pixel);
}

/// The orb for an empty Space. `turn` is where it is in its movement, a full circle from 0 to 2π. The liquid
/// swells toward `pointer` by `reach`, and all over as `wake` goes to 1. `ramp` is `OrbColors.ramp`, three
/// numbers a colour. Nothing is drawn outside the orb.
[[ stitchable ]] half4 emptyOrb(float2 position, half4 color, float2 center, float radius, float turn, float4 seed,
                                float2 pointer, float reach, float wake, float shown, device const float *ramp, int count) {
    const float2 q = (position - center) / radius;
    const float d = length(q);
    const float cover = 1.0 - smoothstep(1.0 - 1.0 / radius, 1.0 + 0.5 / radius, d);
    if (cover <= 0.0 || shown <= 0.0 || count < 33) { return half4(0.0h); }

    // Seen through a ball: broad in the middle, crowded at the edge.
    const float z = sqrt(max(1.0 - d * d, 0.0)), wide = 0.55 + 0.75 * z;
    const float pixel = 2.0 / radius * (1.0 / wide + 0.75 * d * d / (max(z, 0.02) * wide * wide));
    float h = orbHeight(q / wide, seed, turn, pixel);
    const float2 away = (position - pointer) / radius;
    h += 0.20 * reach * exp(-dot(away, away) * 5.0) + 0.12 * wake;
    // The edge comes back to one height all the way round.
    h = mix(h, orbRim, pow(1.0 - z, 1.7));

    float4 c = orbColor(mix(orbLow, orbHigh, h), ramp);
    // Inside a hollow is the far wall of the ball: darkest in the middle, its own colour gathering at the edge.
    const float3 deep = orbColor(0.20, ramp).rgb;
    const float3 wall = mix(deep * 0.16, deep * 0.75, 0.75 * pow(1.0 - z, 1.4));
    // A trace of grain, too fine to see, so the long soft fades have no rings in them.
    const float3 body = c.rgb * c.a + wall * (1.0 - c.a) + (orbGrain(position) - 0.5) / 160.0;
    return half4(half3(saturate(body)), 1.0h) * half(cover * shown);
}
