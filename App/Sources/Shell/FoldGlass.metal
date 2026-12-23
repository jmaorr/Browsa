#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

/// The turning half of the little iPhone Duo. What it shows stays flat behind the glass, and goes soft and dark
/// the further the glass has lifted away from it: sharp at the hinge, softest at the free edge.
///
/// hinge: its x, in the view. bounds: the screen's left, top, right and bottom, whose edges carry on outwards.
/// turn: cosine and sine of the angle, 0 when open flat. glass: half the device's width, the glass's depth from
/// the hinge's axis, the axis's height, and the eye's distance, all in device points.
/// look: the blur at the free edge, how much the light drops there, and the light overall.
[[ stitchable ]] half4 foldGlass(float2 position, SwiftUI::Layer layer, float scale, float hinge, float4 bounds,
                                 float2 turn, float4 glass, float3 look) {
    float c = turn.x, s = turn.y, x = (position.x - hinge) / scale;
    // Where on the glass this point is: `LayoutFold.point` the other way round.
    float below = x * s - c * glass.w;
    float along = abs(below) < 1e-3 ? 0.0 : (x * (glass.w - glass.z - glass.y * c) - glass.y * s * glass.w) / below;
    // Past the free edge: cut away afterwards, so not worth blurring. The other half never is, being 0 away.
    if (along > glass.x + 4.0) return half4(0);
    float away = saturate(along / glass.x);
    float blur = look.x * scale * s * away * away * away;
    float2 low = bounds.xy + 0.5, high = bounds.zw - 0.5;
    half3 sum = 0;
    if (blur < 0.15) {
        sum = layer.sample(clamp(position, low, high)).rgb;
    } else {
        // More where it's softest, or bright words break up into specks.
        int taps = int(clamp(blur * 11.0, 24.0, 112.0));
        float start = fract(sin(dot(position, float2(12.9898, 78.233))) * 43758.5453) * 6.2831853;
        float2 way = float2(cos(start), sin(start));
        // The golden angle, which spreads the samples evenly.
        const float2x2 turnOn = float2x2(-0.7373688, 0.6754903, -0.6754903, -0.7373688);
        for (int i = 0; i < taps; i++) {
            float r = blur * sqrt(-2.0 * log(1.0 - 0.94 * (float(i) + 0.5) / float(taps)));
            sum += layer.sample(clamp(position + r * way, low, high)).rgb;
            way = turnOn * way;
        }
        sum /= half(taps);
    }
    return half4(sum * half(look.z * (1.0 - look.y * s * away)), 1.0h);
}
