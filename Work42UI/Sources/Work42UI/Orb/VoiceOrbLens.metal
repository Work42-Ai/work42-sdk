// VoiceOrbLens.metal - the voice orb's glass ball, rendered from how glass behaves (WOR-793).
//
// `sphereLens` is applied as a `layerEffect` to the content behind the ball. For each pixel inside the ball, a ray from the viewer
// enters the front surface, bends (Snell), crosses the ball, bends again leaving the back, and lands on the content, which sits `depth`
// radii behind the ball's centre. Each colour bends by a slightly different index (dispersion). The glass absorbs a little light per
// radius crossed, as one neutral grey, and filters it through its colour (`tintColor` at `tintStrength`). `sphereSurface` is drawn
// over everything inside the ball: a Fresnel reflection of a soft studio, a specular highlight from a light at the top left, and a
// caustic crescent inside the bottom rim. The ball casts a faint contact shadow. Fixed values: the same in light and dark mode.
//
// Screen space: x right, y down, z toward the viewer. The ball has radius 1 in its own units.

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

/// Where the ray through the ball at `p` lands on the content behind, in ball units, for refractive index `ior`.
static float2 landing(float2 p, float z, float ior, float depth) {
    float3 entry = float3(p, z);
    float3 inside = refract(float3(0, 0, -1), entry, 1.0 / ior);
    float3 exit = entry + inside * (-2.0 * dot(entry, inside));
    float3 out = refract(inside, -exit, ior);
    if (all(out == 0.0)) out = inside;                    // total internal reflection: carry on straight
    out.z = min(out.z, -0.05);
    return exit.xy + out.xy * ((-depth - exit.z) / out.z);
}

/// The soft studio the surface reflects: light above, darker below, and one bright softbox at the top left.
static float3 environment(float3 r) {
    float sky = smoothstep(-0.35, 0.55, -r.y);
    float base = mix(0.22, 0.96, sky);
    float box = smoothstep(0.90, 0.985, dot(r, normalize(float3(-0.35, -0.75, 0.55))));
    return float3(base + box * 1.4);
}

/// `outsideBackdrop` is 1 when the layer's own content shows around the ball (darkened a little by the shadow), 0 when only the
/// shadow is drawn there, as black with alpha, over whatever is behind the layer (a panel floating over a chat).
[[ stitchable ]] half4 sphereLens(float2 position, SwiftUI::Layer layer, float2 center, float radius,
                                  float ior, float depth, float absorption, float dispersion,
                                  float shadow, half4 tintColor, float tintStrength, float outsideBackdrop) {
    float2 p = (position - center) / radius;
    float d = length(p);
    half4 behind = layer.sample(position);
    float3 tint = float3(tintColor.rgb);

    // Outside: the contact shadow, a small faint ellipse right under the ball that only darkens what is there.
    float2 s = float2(p.x / 0.72, (p.y - 1.0) / 0.16);
    float shade = shadow * 0.18 * exp(-dot(s, s) * 2.0);
    half4 outside = outsideBackdrop > 0.5 ? half4(behind.rgb * half(1.0 - shade), behind.a) : half4(0.0h, 0.0h, 0.0h, half(shade));
    if (d >= 1.0) return outside;

    float z = sqrt(max(0.0, 1.0 - d * d));
    float3 n = float3(p, z);

    // Refraction, one index per colour.
    float spread = dispersion * (0.4 + 0.6 * d * d);
    half4 red = layer.sample(center + landing(p, z, ior - spread, depth) * radius);
    half4 green = layer.sample(center + landing(p, z, ior, depth) * radius);
    half4 blue = layer.sample(center + landing(p, z, ior + spread, depth) * radius);
    float3 seen = float3(red.r, green.g, blue.b);

    // Absorption: one neutral grey, stronger where the ray crosses more glass (2 radii in the middle, none at the rim).
    float3 inside = refract(float3(0, 0, -1), n, 1.0 / ior);
    float path = -2.0 * dot(n, inside);
    seen *= exp(-absorption * path);

    // Coloured glass: the colour filters the light that passes through, more where the ray crosses more glass (Beer's law), so
    // the whole ball takes the tint, deepest in the middle and thinning at the rim. Kept light, so what is behind stays clearly
    // visible through the ball.
    float3 filter = mix(float3(1.0), tint, tintStrength * 0.7);
    seen *= pow(filter, float3(path * 0.5));
    // Light scattered inside the glass gives it a body colour of its own, so it reads as coloured even over a black page. A wash,
    // not a fill: the content behind still shows through.
    float body = smoothstep(0.0, 1.4, path);
    seen = mix(seen, tint * 0.8, tintStrength * 0.28 * body);

    // The surface (reflection, highlight, caustic) is not drawn here: `sphereSurface` draws it on top of what is inside the ball,
    // so the tinted glass sits under the ink and ribbons and the surface over them.

    // A soft edge, one pixel wide, into the outside.
    float edge = smoothstep(1.0, 1.0 - 1.5 / radius, d);
    return mix(outside, half4(half3(seen), 1.0), half(edge));
}

/// The ball's surface, drawn over everything inside it: the reflected studio (Fresnel: stronger at grazing angles), the specular
/// highlight from the light at the top left, and the caustic crescent inside the bottom rim. Applied as a `colorEffect` to a nearly
/// clear layer; returns premultiplied colour, so the reflection covers what is under it by its Fresnel amount and the light adds.
[[ stitchable ]] half4 sphereSurface(float2 position, half4 color, float2 center, float radius, float ior,
                                     float reflection, float specular, float caustic, half4 tintColor, float tintStrength) {
    float2 p = (position - center) / radius;
    float d = length(p);
    if (d >= 1.0) return half4(0);
    float z = sqrt(max(0.0, 1.0 - d * d));
    float3 n = float3(p, z);
    float3 tint = float3(tintColor.rgb);

    // Reflection, by Schlick's Fresnel term. The darker part of the reflected studio takes the glass's colour, instead of grey.
    float f0 = pow((ior - 1.0) / (ior + 1.0), 2.0);
    float fresnel = saturate((f0 + (1.0 - f0) * pow(1.0 - z, 5.0)) * reflection);
    float3 studio = environment(reflect(float3(0, 0, -1), n));
    float3 mirrored = studio * mix(float3(1.0), tint, tintStrength * saturate(1.2 - studio.r));

    // Specular highlight (Blinn-Phong). Kept soft: it sits on top of the ink, where a hard white dot would read as a blob.
    float3 light = normalize(float3(-0.4, -0.7, 0.6));
    float3 halfway = normalize(light + float3(0, 0, 1));
    float spec = specular * (pow(saturate(dot(n, halfway)), 300.0) * 0.55 + pow(saturate(dot(n, halfway)), 30.0) * 0.07);

    // Caustic: light through the ball gathers in a bright crescent just inside the bottom rim.
    float crescent = caustic * 0.6 * exp(-pow((d - 0.88) / 0.07, 2.0)) * smoothstep(0.1, 0.9, p.y);

    float edge = smoothstep(1.0, 1.0 - 1.5 / radius, d);
    float3 rgb = (mirrored * fresnel + spec + crescent) * edge;
    return half4(half3(rgb), half(fresnel * edge));
}

/// The thinking 42 seen through the ball (WOR-1089). Content near the rim is sampled from further out, so it looks pushed in and squeezed
/// the way it does through a glass sphere (`bend`); `disp` splits red and blue radially (dispersion), strongest at the rim. Both 0 is the
/// identity.
[[ stitchable ]] half4 insideSphere(float2 position, SwiftUI::Layer layer, float2 center, float radius, float bend, float disp) {
    float2 d = position - center;
    float r2 = dot(d, d) / (radius * radius);
    float k = bend * 0.55;
    float sR = 1.0 + k * r2 * (1.0 + disp * 1.5);
    float sG = 1.0 + k * r2;
    float sB = 1.0 + k * r2 * (1.0 - disp * 1.5);
    half4 g = layer.sample(center + d * sG);
    half4 r = layer.sample(center + d * sR);
    half4 b = layer.sample(center + d * sB);
    return half4(r.r, g.g, b.b, max(g.a, max(r.a, b.a)));
}
