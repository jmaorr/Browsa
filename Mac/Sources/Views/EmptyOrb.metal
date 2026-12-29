#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

#include "OrbLiquid.h"

/// Paints the orb over `position`. `swell` lifts the liquid there. `calm` sinks its middle into the deeper colours, folds
/// and all, for words to sit on. Nothing is drawn outside the orb.
static half4 orb(float2 position, float2 center, float radius, float turn, float4 seed, OrbForm form, float swell,
                 float calm, float shown, device const float *ramp) {
    const float2 q = (position - center) / radius;
    const float d = length(q);
    const float cover = 1.0 - smoothstep(1.0 - 1.0 / radius, 1.0 + 0.5 / radius, d);
    if (cover <= 0.0 || shown <= 0.0) { return half4(0.0h); }

    // Seen through a ball: broad in the middle, crowded at the edge.
    const float z = sqrt(max(1.0 - d * d, 0.0)), wide = 0.55 + 0.75 * z;
    const float pixel = 2.0 / radius * (1.0 / wide + 0.75 * d * d / (max(z, 0.02) * wide * wide));
    float h = form.loops > 0.5 ? orbHeight(q / wide, seed, turn, form, pixel)
                               : orbSimpleHeight(q / wide, seed, turn * 48.0 / (2.0 * M_PI_F), form, pixel);
    h += swell;
    h = min(h, 1.2) * (1.0 - calm * (1.0 - smoothstep(0.56, 0.96, d)));
    // The edge comes back to one height all the way round.
    h = mix(h, form.rim, pow(1.0 - z, 1.7));

    float4 c = orbColor(mix(form.low, form.high, h), ramp);
    // Inside a hollow is the far wall of the ball: darkest in the middle, its own colour gathering at the edge.
    const float3 deep = orbColor(0.20, ramp).rgb;
    const float3 wall = mix(deep * 0.16, deep * 0.75, 0.75 * pow(1.0 - z, 1.4));
    // A trace of grain, too fine to see, so the long soft fades have no rings in them.
    const float3 body = c.rgb * c.a + wall * (1.0 - c.a) + (orbGrain(position) - 0.5) / 160.0;
    return half4(half3(saturate(body)), 1.0h) * half(cover * shown);
}

/// The orb on a page, moving. `turn` is where it is in its movement, a full circle from 0 to 2π. `form` and `tone` are
/// `OrbShape.form`, four numbers each. The liquid swells toward `pointer` by `reach`, and all over as `wake` goes to 1.
/// `ramp` is `OrbColors.ramp`, three numbers a colour.
[[ stitchable ]] half4 emptyOrb(float2 position, half4 color, float2 center, float radius, float turn, float4 seed,
                                float4 form, float4 tone, float2 pointer, float reach, float wake, float calm, float shown, device const float *ramp, int count) {
    if (count < 33) { return half4(0.0h); }
    const float2 away = (position - pointer) / radius;
    return orb(position, center, radius, turn, seed, OrbForm { form.x, form.y, form.z, form.w, tone.x, tone.y, tone.z, tone.w },
               0.20 * reach * exp(-dot(away, away) * 5.0) + 0.12 * wake, calm, shown, ramp);
}

/// Any orb, held still: the app icon's. `form` and `tone` are `OrbShape.form`, four numbers each.
[[ stitchable ]] half4 iconOrb(float2 position, half4 color, float2 center, float radius, float turn, float4 seed,
                               float4 form, float4 tone, device const float *ramp, int count) {
    if (count < 33) { return half4(0.0h); }
    return orb(position, center, radius, turn, seed, OrbForm { form.x, form.y, form.z, form.w, tone.x, tone.y, tone.z, tone.w }, 0.0, 0.0, 1.0, ramp);
}
