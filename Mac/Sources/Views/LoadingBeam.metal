#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

/// The page-load laser: a thin accent-colored core, a bright leading head, and light falling
/// mostly downward from the page's top edge. `progress` is the eased fraction of the width;
/// `time` drives only the subtle shimmer, so Reduce Motion can pause it without hiding progress.
/// The returned color is premultiplied, as SwiftUI expects for a translucent color effect.
[[ stitchable ]] half4 loadingBeam(float2 position, half4 color, float2 size, float progress, float time) {
    const float width = max(size.x, 1.0);
    const float height = max(size.y, 1.0);
    const float head = max(0.05, saturate(progress)) * width;
    const float x = position.x;
    const float y = position.y;
    // color is the accent fill supplied by the view. Unpremultiply it before adding white light.
    const float3 tint = float3(color.rgb) / max(float(color.a), 0.001);

    // The trail ends at the loading fraction; the head is allowed to bloom a few points ahead.
    const float trail = 1.0 - smoothstep(head - 1.0, head + 0.75, x);
    const float core = exp(-pow((y - 1.0) / 0.72, 2.0)) * trail;

    // Almost no light is cast above the top edge. The exponential falloff and final fade keep
    // the 24 pt layer from ending as a visible horizontal strip.
    const float down = smoothstep(0.0, 1.2, y) * exp(-max(y - 1.0, 0.0) / 10.0);
    const float shimmer = 0.94 + 0.06 * sin(x * 0.06 - time * 5.0);
    const float bodyGlow = down * trail * (0.28 + 0.08 * sin(x * 0.035 - time * 3.0));

    // A compact vertical flare at the leading edge makes left-to-right motion legible.
    const float headX = exp(-pow((x - head) / 5.0, 2.0));
    const float headY = smoothstep(0.0, 0.8, y) * exp(-max(y - 1.0, 0.0) / 10.0);
    const float headGlow = headX * headY * 0.42;
    const float headCore = exp(-pow((x - head) / 1.4, 2.0))
        * exp(-pow((y - 1.0) / 1.1, 2.0));

    float alpha = saturate(core * 0.9 * shimmer + bodyGlow + headGlow + headCore * 0.75);
    alpha *= 1.0 - smoothstep(height * 0.65, height, y);
    const float white = saturate(core * 0.72 + headCore * 0.9 + headGlow * 0.35);
    const float3 rgb = mix(tint, float3(1.0), white);
    return half4(half3(rgb * alpha), half(alpha));
}
