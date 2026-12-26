#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

/// The Space's colour at a fixed mid lightness: a pale colour would vanish on a white page and a dark
/// one on a dark page.
static float3 beamMetal(float3 beamTint) {
    const float3 hue = mix(beamTint, float3(0.35, 0.45, 1.0), 0.25);
    return saturate(hue * (0.45 / max(dot(hue, float3(0.2126, 0.7152, 0.0722)), 0.05)));
}

/// A laser beam, as a camera sees one: the whole length is the light. An overexposed white core,
/// a coloured inner glow and a soft outer halo, all running the full length, with a faint shimmer.
/// It ends where it has reached, a little hotter and stretched along the beam, never a round dot.
/// `x`/`dy` are along and across the beam (dy from its centre line); `head` is where it has reached.
/// `tipFade` quietens the hot end near the finish. Returns (alpha, how far towards white).
static float2 laser(float x, float dy, float head, float time, float motion, float edgeFade, float tipFade) {
    // Slightly brighter towards the front, never fading out of sight behind it.
    const float rise = mix(0.70, 1.0, smoothstep(0.0, max(head, 1.0), x));
    // The beam ends cleanly: a short taper, not a blob.
    const float reached = 1.0 - smoothstep(head - 10.0, head + 1.0, x);
    const float along = edgeFade * rise * reached;
    // A faint, irregular shimmer along the length, as air and optics make a real beam do.
    const float t = max(time, 0.0);
    const float shimmer = 1.0 + saturate(motion) * 0.07
        * sin(x * 0.110 - t * 9.0) * sin(x * 0.031 + t * 2.7);

    const float core = exp(-pow(dy / 0.55, 2.0));
    const float inner = exp(-pow(dy / 1.5, 2.0)) * 0.70;
    const float outer = exp(-abs(dy) / 4.5) * 0.20;
    // The hot end: stretched along the beam (about 6:1), so it reads as the beam's leading end.
    const float tip = exp(-pow((x - head + 8.0) / 16.0, 2.0)) * exp(-pow(dy / 1.2, 2.0)) * 0.55
        + exp(-pow((x - head) / 9.0, 2.0)) * exp(-pow(dy / 3.5, 2.0)) * 0.14;
    const float tipLit = tip * tipFade * edgeFade;
    // Light the front casts around itself: soft, coloured and wide (about 4:1), centred just behind
    // the end, so the front glows without becoming a dot.
    const float glow = exp(-pow((x - head + 12.0) / 38.0, 2.0)) * exp(-pow(dy / 8.0, 2.0)) * 0.30
        * tipFade * edgeFade;

    const float alpha = saturate((core + inner + outer) * along * shimmer + tipLit + glow);
    const float white = saturate(core * along * 0.95 + tipLit * 1.2 + glow * 0.25);
    return float2(alpha, white);
}

/// Page lines are the laser along the page's top edge; the window-level layer draws the same light
/// above the edge, in the chrome, so the two read as one beam. Address fields only show that light
/// reflected: a faint glow along their bottom edge, brightest under the front; `frontOverride`
/// (field pixels, or below -5000 for none) lets that front follow the page beam. `originY` is the beam's centre line, `time`
/// drives the shimmer, and `motion` removes it for Reduce Motion. The colour is premultiplied.
[[ stitchable ]] half4 loadingBeam(float2 position, half4 color, float2 size, float progress, float time,
                                  float motion, float originY, float upwardOnly, float insideField,
                                  float frontOverride) {
    const float width = max(size.x, 1.0);
    const float height = max(size.y, 1.0);
    const float field = saturate(insideField);
    const float inset = min(field > 0.5 ? 14.0 : 8.0, width * 0.25);
    // Keep the front inside the rounded corners even at 100%.
    const float head = inset + saturate(progress) * max(width - 2.0 * inset, 0.0);
    // The hot end quietens over the last stretch, so a finished load doesn't park it on the page's
    // rounded corner.
    const float tipFade = 1.0 - smoothstep(width - inset - 80.0, width - inset, head);
    const float x = position.x;
    const float y = position.y;
    const float3 tint = float3(color.rgb) / max(float(color.a), 0.001);
    // Every part shares the Space's own colour, barely nudged to violet.
    const float3 beamTint = mix(tint, float3(0.40, 0.22, 0.96), 0.15);
    const float3 metal = beamMetal(beamTint);
    const float edgeFade = smoothstep(0.0, 12.0, x)
        * (1.0 - smoothstep(max(0.0, width - 18.0), width, x));

    if (field > 0.5) {
        // No beam of its own: the page beam's light reflected up onto the field. A faint, blurred
        // glow along the bottom edge that is brightest under the front and fades behind it.
        const float front = frontOverride > -5000.0 ? frontOverride : mix(-8.0, width + 24.0, saturate(progress));
        const float frontFade = 1.0 - smoothstep(width - 40.0, width, front);
        const float fromBottom = max(height - y, 0.0);
        const float behind = 1.0 - smoothstep(front - 24.0, front + 6.0, x);
        const float rise = mix(0.35, 1.0, smoothstep(0.0, max(front, 1.0), x));
        const float along = behind * rise * smoothstep(0.0, 10.0, x);
        const float sheet = exp(-fromBottom / 10.0) * 0.20 * along;
        // The edge nearest the beam catches the most: a soft line, not a second laser.
        const float rim = exp(-fromBottom / 2.0) * 0.22 * along;
        const float hot = exp(-pow((x - front + 10.0) / 50.0, 2.0)) * exp(-fromBottom / 11.0) * 0.38 * frontFade;
        const float alpha = saturate(sheet + rim + hot);
        const float3 rgb = mix(metal, float3(1.0), saturate(hot * 1.2));
        return half4(half3(rgb * alpha), half(alpha));
    }

    const float dy = y - originY;
    const float2 light = laser(x, dy, head, time, motion, edgeFade, tipFade);

    if (saturate(upwardOnly) > 0.5) {
        // Only the part above the page edge (1 pt above the beam's centre line), in the chrome. The
        // page layer draws the rest from the same function, so the two meet with no seam.
        const float edgeY = originY - 1.0;
        const float aboveEdge = 1.0 - smoothstep(edgeY - 0.5, edgeY + 0.5, y);
        const float alpha = light.x * aboveEdge;
        const float3 rgb = mix(metal, float3(1.0), light.y);
        return half4(half3(rgb * alpha), half(alpha));
    }

    // The page edge. A short pool of the beam's light falls onto the page below it.
    const float down = max(dy, 0.0);
    const float pool = smoothstep(0.0, 1.0, down) * exp(-down / 7.0) * 0.08 * edgeFade
        * (1.0 - smoothstep(head - 4.0, head + 2.0, x));
    float alpha = saturate(light.x + pool);
    alpha *= 1.0 - smoothstep(height * 0.70, height, y);
    const float3 rgb = mix(metal, float3(1.0), light.y);
    return half4(half3(rgb * alpha), half(alpha));
}
