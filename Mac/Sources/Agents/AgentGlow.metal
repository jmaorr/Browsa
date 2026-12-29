#include <SwiftUI/SwiftUI_Metal.h>
#include "../Views/OrbLiquid.h"
using namespace metal;

/// The orb's light, low along the bottom of a page an agent is using, as if the orb were just below it: highest in
/// the middle, behind the agent's bar, and gone before the corners. No line and no edge anywhere, and the sides and
/// top of the page are left alone. `ramp` is `OrbColors.ramp`, three numbers a colour.
[[ stitchable ]] half4 agentGlow(float2 position, half4 color, float2 size, float time, device const float *ramp, int count) {
    const float wide = clamp(size.x * 0.42, 160.0, 620.0);
    const float x = (position.x - 0.5 * size.x) / wide;
    if (count < 33 || abs(x) >= 1.0) { return half4(0.0h); }
    const float rise = (1.0 - x * x) * (1.0 - x * x);

    const OrbForm form = { 1.5, 0.42, 0.30, 0.0, 0.0, 1.0, 0.0, 0.0 };
    const float h = saturate(orbSimpleHeight((position - float2(0.5 * size.x, size.y)) / 300.0, float4(0.7, 2.1, 1.3, 0.4), time, form, 0.20));

    // From just under the Space's own colour up to its highlights: the orb's dark hollows would look like dirt here.
    const float3 tint = orbColor(mix(0.36, 0.80, h), ramp).rgb;
    const float tall = size.y * (0.24 + 0.20 * h) * (0.35 + 0.65 * rise);
    const float up = (size.y - position.y) / tall;
    const float alpha = 0.62 * rise * exp(-pow(up, 1.5)) * smoothstep(0.0, 0.25 * size.y, position.y);
    return half4(half3(tint * alpha), half(alpha)) + half4(half3((orbGrain(position) - 0.5) / 160.0 * alpha), 0.0h);
}
