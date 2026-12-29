#pragma once
#include <metal_stdlib>
using namespace metal;

// The liquid itself, shared by the orb (EmptyOrb.metal) and the light under a page an agent is using (AgentGlow.metal).

// Browsa's orb: one smooth surface of slow liquid, coloured only by its height. There's no lamp and no gloss.
// What looks like light is the surface climbing through the ramp of colours from `OrbColors`.

/// How the liquid lies (`OrbShape.form`): how many folds, how stirred, how bright the crests, the height of the edge,
/// the part of the ramp it uses, how much of a second sheet there is, and whether it moves in a loop.
struct OrbForm { float folds, swirl, lift, rim, low, high, layers, loops; };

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
static float2 orbStir(float2 p, float2 s, float turn, float swirl) {
    for (int k = 1; k < 4; k++) {
        const float i = float(k), way = (k % 2 == 0 ? -turn : turn) + s.x * i;
        p += swirl / i * sin(i * 1.35 * p.yx + s * (1.0 + 0.7 * i) + 0.9 * float2(cos(way), sin(way)));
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
static float orbOver(float under, float top, float line, float soft, float lift, float pixel) {
    const float sharp = 1.0 - smoothstep(0.02, 0.5, soft);
    top += lift * 1.05 * exp(-max(line, 0.0) / 0.26) * sharp;
    under *= 1.0 - 0.8 * exp(min(line, 0.0) / 0.30) * sharp;
    soft = max(soft, pixel);
    return mix(under, top, smoothstep(-soft, soft, line));
}

/// Two sheets of liquid, folded over each other and circling the middle, so there's always a fold in view.
/// `pixel` is how much of the surface one point covers: no edge is sharper than that.
static float orbHeight(float2 p, float4 seed, float turn, OrbForm form, float pixel) {
    const float2 w = orbStir(p, seed.xy, turn, form.swirl) - orbStir(float2(0), seed.xy, turn, form.swirl);
    const float2 u = orbStir(p * 0.9, seed.zw, turn, form.swirl) - orbStir(float2(0), seed.zw, turn, form.swirl);
    const float a = 0.5 + 0.5 * sin(form.folds * (w.x + 0.55 * w.y) + seed.x * 3.0 + 0.8 * sin(turn + seed.y));
    const float b = 0.5 + 0.5 * sin(form.folds * 1.15 * (u.x - 0.5 * u.y) + seed.z * 3.0 + 0.8 * cos(turn));
    float soft;
    const float2 m1 = 0.16 * float2(cos(seed.z - turn), sin(seed.z - turn));
    const float l1 = orbFold(w * 0.55 + p * 0.45, seed.w + turn + 0.5 * sin(turn), m1, 0.45 * sin(turn + seed.x), soft);
    const float h = orbOver(0.10 + 0.72 * a, 0.52 + 0.52 * b, l1, soft, form.lift, pixel);
    if (form.layers <= 0.0) { return h; }
    const float2 m2 = 0.34 * float2(cos(turn + seed.w + 2.0), sin(turn + seed.w + 2.0));
    const float l2 = orbFold(u * 0.55 + p * 0.45, seed.w + 2.4 - turn, m2, 0.8 + 0.3 * sin(2.0 * turn), soft);
    const float c = 1.06 - 0.74 * smoothstep(0.0, 1.1, l2) + 0.22 * sin(form.folds * 1.3 * (u.y + w.x) + seed.y);
    return mix(h, orbOver(h, c, l2, soft, form.lift, pixel), form.layers);
}

/// The simple ones, the standard icon's family: one sheet sliding over another, the liquid piled up against the sharp
/// part of the fold. They drift rather than loop, so `time` can be anything.
static float2 orbDrift(float2 p, float2 s, float time, float swirl) {
    for (int k = 1; k < 4; k++) {
        const float i = float(k);
        p += swirl / i * sin(i * 1.35 * p.yx + s * (1.0 + 0.7 * i) + float2(0.13, -0.11) * time * (0.6 + 0.4 * i));
    }
    return p;
}

static float orbSheet(float2 p, float2 s, float time, OrbForm form) {
    const float2 w = orbDrift(p + s, s.yx, time, form.swirl);
    return 0.5 + 0.5 * sin(form.folds * (w.x + 0.55 * w.y) + s.x * 3.0);
}

static float orbSimpleHeight(float2 p, float4 seed, float time, OrbForm form, float pixel) {
    const float2 v = orbDrift(p * 0.8 + seed.yz, seed.wx, time, form.swirl) - seed.yz;
    const float angle = seed.x * 2.7 + seed.w;
    const float2 d = float2(cos(angle), sin(angle));
    const float line = dot(v, d);
    float soft = mix(0.012, 0.6, smoothstep(-0.9, 0.7, dot(v, float2(-d.y, d.x))));
    const float crest = form.lift * exp(min(line, 0.0) / 0.24) * (1.0 - smoothstep(0.02, 0.35, soft));
    soft = max(soft, pixel);
    return mix(orbSheet(p, seed.xy, time, form) + crest, orbSheet(p * 0.9, seed.zw, time, form), smoothstep(-soft, soft, line));
}
