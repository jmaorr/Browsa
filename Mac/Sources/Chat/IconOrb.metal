#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

/// The app icon's orb, stirred: its own artwork, turning slowly while the middle runs ahead and folds over itself.
/// Nothing moves at the edge but the turn, so it stays a clean ball.
[[ stitchable ]] half4 iconOrb(float2 position, SwiftUI::Layer layer, float size, float time) {
    const float r = size * 0.5;
    float2 q = (position - r) / r;
    const float d = length(q);
    if (d >= 1.0) { return layer.sample(position); }
    const float inside = (1.0 - d * d);
    // Slow folds, as liquid has.
    q += inside * 0.16 * float2(sin(q.y * 3.1 + time * 1.25) + 0.5 * sin(q.x * 4.3 - time * 0.9),
                                cos(q.x * 2.7 - time * 1.05) + 0.5 * cos(q.y * 3.9 + time * 1.4));
    // The middle goes ahead of the rim and swings back.
    const float a = -time * 0.55 + inside * 1.15 * sin(time * 0.8);
    q = float2(cos(a) * q.x - sin(a) * q.y, sin(a) * q.x + cos(a) * q.y);
    const float l = length(q);
    if (l > 0.985) { q *= 0.985 / l; }
    half4 c = layer.sample(q * r + r);
    // Light from the top left stays where it is while the colours turn under it.
    const float2 p = (position - r) / r;
    const float light = 1.0 - 0.34 * smoothstep(0.2, 1.25, length(p - float2(-0.35, -0.45)));
    const float gloss = 0.42 * exp(-dot(p - float2(-0.38, -0.50), p - float2(-0.38, -0.50)) * 14.0);
    c.rgb = c.rgb * half(light) + half3(half(gloss)) * c.a;
    // The rim, smooth at any size.
    return c / max(c.a, 0.001h) * half(1.0 - smoothstep(1.0 - 1.6 / r, 1.0, d));
}
