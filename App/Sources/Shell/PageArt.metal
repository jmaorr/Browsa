#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// Silky bands of colour that melt into the page's own colour at their edges: the art on the made-up
// website in the layout welcome sheet. Ported from our demo pages' WebGL shader. Same maths and colours.

namespace pageart {

float hash(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }

float noise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    return mix(mix(hash(i), hash(i + float2(1, 0)), f.x),
               mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), f.x), f.y);
}

float layers(float2 p) {
    const float2x2 m = float2x2(0.6, 0.8, -0.8, 0.6);
    return noise(p) * 0.7 + noise(m * p * 1.9 + 7.3) * 0.25 + noise(m * m * p * 3.1 + 2.1) * 0.05;
}

float3 ramp(float x, float3 a, float3 b, float3 c, float3 d, float3 e) {
    x = saturate(x);
    if (x < 0.30) return mix(a, b, smoothstep(0.0, 0.30, x));
    if (x < 0.55) return mix(b, c, smoothstep(0.30, 0.55, x));
    if (x < 0.78) return mix(c, d, smoothstep(0.55, 0.78, x));
    return mix(d, e, smoothstep(0.78, 1.0, x));
}

float3 ember(float x) {
    return ramp(x, float3(.075, .018, .012), float3(.42, .05, .02), float3(.93, .25, .03), float3(1.0, .62, .13), float3(1.0, .86, .52));
}

} // namespace pageart

/// scale: view points for each point of the page. edge: how far across, in page points, the art has gone by
/// the time it has melted into `page`.
[[ stitchable ]] half4 pageArt(float2 position, half4 color, float2 size, float scale, float edge,
                               float time, float2 offset, float3 page) {
    using namespace pageart;
    float2 q = position / scale, whole = size / scale;
    float2 p = float2x2(0.8, 0.6, -0.6, 0.8) * q / 600.0 + offset;
    float2 warp = float2(layers(p * 0.8 + time), layers(p * 0.8 + float2(5.2, 1.3) - time));
    float v = layers(p * 0.75 + 2.6 * warp);
    float band = 0.5 + 0.5 * sin(v * 15.0 + warp.x * 4.0);
    float3 art = ember(mix(v * 1.15 - 0.12, band, 0.62));
    art *= 0.5 + 0.85 * smoothstep(0.25, 0.7, v);
    art += ember(0.62) * pow(1.0 - abs(band * 2.0 - 1.0), 6.0) * 0.09;
    float inside = smoothstep(0.0, min(480.0, edge * 0.52), edge - q.x) * smoothstep(-30.0, 170.0, q.y)
                 * smoothstep(0.0, 150.0, whole.y - q.y);
    float3 c = mix(page, art, inside);
    c += (hash(position) - 0.5) / 200.0;
    return half4(half3(saturate(c)), 1.0h) * color.a;
}
