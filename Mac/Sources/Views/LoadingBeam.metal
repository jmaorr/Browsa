#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

/// Page lines use a hairline trail with a white-hot leading point and a restrained violet-blue bloom.
/// Address fields use a translucent full-height fill that stays behind a soft leading front—not a
/// second laser. The window-level variant is only a short chrome reflection.
/// `originY` positions the page core, `time` drives a faint shimmer, and `motion` removes it for Reduce
/// Motion. The returned color is premultiplied, as SwiftUI expects.
[[ stitchable ]] half4 loadingBeam(float2 position, half4 color, float2 size, float progress, float time, float motion, float originY, float upwardOnly, float insideField) {
    const float width = max(size.x, 1.0);
    const float height = max(size.y, 1.0);
    const float field = saturate(insideField);
    const float requestedInset = mix(8.0, 14.0, field);
    const float inset = min(requestedInset, width * 0.25);
    // Keep the hot front inside the rounded corners even at 100%. In the old shader its independent
    // late-life fade made the last part of a fast load disappear before the line could finish.
    const float head = inset + saturate(progress) * max(width - 2.0 * inset, 0.0);
    const float x = position.x;
    const float y = position.y;
    const float dy = y - originY;
    const float down = max(dy, 0.0);
    const float up = max(-dy, 0.0);
    const float3 tint = float3(color.rgb) / max(float(color.a), 0.001);
    // Preserve some of the Space's own accent instead of turning every loader the same saturated violet.
    const float3 accent = mix(tint, float3(0.40, 0.22, 0.96), 0.65);
    const float edgeFade = smoothstep(0.0, 12.0, x)
        * (1.0 - smoothstep(max(0.0, width - 18.0), width, x));
    const float shimmer = mix(1.0, 0.98 + 0.02 * sin(x * 0.035 - max(time, 0.0) * 3.0),
                              saturate(motion));
    const float trailLight = mix(0.38, 1.0,
        smoothstep(max(0.0, head - 170.0), max(1.0, head), x));

    if (saturate(upwardOnly) > 0.5 && field < 0.5) {
        // A short, quiet reflection immediately above the page edge, not an address-bar-sized beam.
        const float upY = smoothstep(0.0, 1.0, up) * exp(-up / 8.0);
        const float headX = exp(-pow((x - head) / 30.0, 2.0));
        const float trailX = 1.0 - smoothstep(head - 18.0, head + 4.0, x);
        const float reflection = upY * edgeFade * (0.16 * trailX + 0.42 * headX);
        const float alpha = saturate(reflection * 0.28);
        const float3 rgb = mix(accent, float3(1.0), 0.16 * saturate(reflection));
        return half4(half3(rgb * alpha), half(alpha));
    }

    if (field > 0.5) {
        // Keep the traversed portion filled so the address pill reads as a progress bar, not a
        // scanner. The caller's clip shape owns the rounded corners; only the front is feathered.
        const float front = mix(-8.0, width + 8.0, saturate(progress));
        const float fill = 1.0 - smoothstep(front - 5.0, front + 3.0, x);
        const float alpha = saturate(fill * 0.22);
        return half4(half3(accent * alpha), half(alpha));
    }

    // The page core is a hairline; its front and the light it casts feather independently so the
    // leading edge never becomes a rectangular cliff.
    const float trail = edgeFade * trailLight * (1.0 - smoothstep(head - 1.2, head + 0.8, x));
    const float core = exp(-pow(dy / 0.90, 2.0)) * trail;
    const float bodyTrail = edgeFade * trailLight * (1.0 - smoothstep(head - 18.0, head + 5.0, x));
    const float bodyDistance = mix(down, up, field);
    const float falloff = mix(7.0, 5.5, field);
    const float bodyY = smoothstep(0.0, 0.8, bodyDistance) * exp(-bodyDistance / falloff);
    const float bodyGlow = bodyY * bodyTrail * 0.17 * shimmer;

    // A small white core, a tight colored bloom, and one wide but faint pool of spilled light. Keeping
    // these as separate falloffs makes the front read as light rather than a cartoon laser bolt.
    const float headX = exp(-pow((x - head) / 16.0, 2.0));
    const float headGlow = headX * exp(-pow(dy / 3.0, 2.0)) * 0.46;
    const float spillX = exp(-pow((x - head) / 38.0, 2.0));
    const float headSpill = spillX * bodyY * 0.24;
    const float headWhite = exp(-pow((x - head) / 5.5, 2.0))
        * exp(-pow(dy / 1.6, 2.0)) * 0.60;
    const float headCore = exp(-pow((x - head) / 2.2, 2.0))
        * exp(-pow(dy / 0.85, 2.0));
    const float coreAlpha = mix(0.90, 0.68, field);
    float alpha = saturate(core * coreAlpha * shimmer + bodyGlow + headGlow + headSpill
                           + headWhite + headCore * 0.98);
    const float pageFade = 1.0 - smoothstep(height * 0.70, height, y);
    alpha *= mix(pageFade, 1.0, field);
    const float white = saturate(core * mix(0.14, 0.22, field) + headGlow * 0.34
                                 + headWhite * 0.90 + headCore * 0.98 + headSpill * 0.04);
    const float3 rgb = mix(accent, float3(1.0), white);
    return half4(half3(rgb * alpha), half(alpha));
}
