#include <SwiftUI/SwiftUI_Metal.h>
#include "../Views/OrbLiquid.h"
using namespace metal;

/// A thin line of the orb's liquid along the edge of a page an agent is using, with a little of its light falling
/// inside. The same few points deep on any window, so the page itself stays as it was. `radius` is the page card's
/// corner, and `ramp` is `OrbColors.ramp`, three numbers a colour.
[[ stitchable ]] half4 agentGlow(float2 position, half4 color, float2 size, float time, float radius, device const float *ramp, int count) {
    // How far in from the card's edge, corners and all.
    const float2 corner = abs(position - 0.5 * size) - 0.5 * size + radius;
    const float inside = max(radius - length(max(corner, 0.0)) - min(max(corner.x, corner.y), 0.0), 0.0);
    // Most of the page is further in than this and costs nothing to draw.
    const float reach = 34.0;
    if (count < 33 || inside > reach) { return half4(0.0h); }

    // Broad folds, so an edge of the window has a few long stretches of colour and not a pattern.
    const float scale = 420.0;
    const OrbForm form = { 1.5, 0.42, 0.30, 0.0, 0.0, 1.0, 0.0, 0.0 };
    const float h = saturate(orbSimpleHeight((position - 0.5 * size) / scale, float4(0.7, 2.1, 1.3, 0.4), time, form, 0.12));

    // From just under the agent's own colour up to its highlights: the orb's dark hollows would look like dirt here.
    const float3 tint = orbColor(mix(0.36, 0.80, h), ramp).rgb;
    const float line = 1.0 - smoothstep(0.75, 2.0, inside);
    const float glow = (0.30 + 0.22 * h) * exp(-inside / (6.0 + 5.0 * h)) * (1.0 - smoothstep(0.6 * reach, reach, inside));
    const float alpha = saturate(max(0.75 * line, glow) + (orbGrain(position) - 0.5) / 160.0 * glow);
    return half4(half3(tint * alpha), half(alpha));
}
