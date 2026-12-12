#include <metal_stdlib>
using namespace metal;

// One canvas in editor coordinates, shared by the window and each lens.
// Only the light behind the controls bends. Text stays in native SwiftUI views.
static float3 canvas(float2 uv, float dark) {
    float3 base = mix(float3(0.95, 0.94, 0.97), float3(0.105, 0.10, 0.15), dark);
    float3 violet = mix(float3(0.72, 0.70, 0.91), float3(0.27, 0.22, 0.43), dark);
    float3 ember = mix(float3(1.0, 0.77, 0.66), float3(0.45, 0.21, 0.22), dark);

    float2 glow = (uv - float2(0.95, 0.0)) * float2(2.6, 2.0);
    float3 color = mix(base, ember, exp(-dot(glow, glow)));
    float curve = uv.y + 0.42 * uv.x + 0.18 * uv.x * uv.x;
    float band = smoothstep(0.32, 0.85, curve) * (1.0 - smoothstep(0.85, 1.18, curve));
    color = mix(color, violet, band * (1.0 - smoothstep(0.0, 0.82, uv.x)));
    float fold = smoothstep(0.835, 0.86, curve) * (1.0 - smoothstep(0.86, 1.25, curve));
    float glint = exp(-abs(curve - 0.86) * 145.0);
    return color + fold * mix(0.088, 0.062, dark) + glint * 0.035;
}

[[ stitchable ]] half4 editorBackdrop(float2 position, float2 size, float dark) {
    return half4(half3(canvas(position / size, dark)), 1);
}

[[ stitchable ]] half4 editorLens(float2 position, float2 size, float2 origin,
                                 float2 canvasSize, float radius, float dark, half4 tint) {
    // Distance and outward normal of the nearest point on a rounded rectangle.
    float2 p = position - size * 0.5;
    float2 q = abs(p) - size * 0.5 + radius;
    float2 corner = max(q, 0.0);
    float inset = max(0.0, radius - length(corner) - min(max(q.x, q.y), 0.0));
    float2 normal = length(corner) > 0.0 ? normalize(corner) :
                    (q.x > q.y ? float2(1, 0) : float2(0, 1));
    normal *= sign(p);

    float edge = 1.0 - smoothstep(0.0, min(radius, 9.0), inset);
    float2 ray = origin + position - normal * edge * 14.0;
    float3 color = canvas(ray / canvasSize, dark);
    color = color * (1.0 - float(tint.a)) + float3(tint.rgb);

    float light = dot(normal, float2(-0.6, -0.8));
    float rim = 1.0 - smoothstep(0.25, 1.3, inset);
    color += edge * (0.032 * light - 0.018);
    color += rim * (0.09 + 0.36 * light * light + 0.12 * light);
    return half4(half3(saturate(color)), 1);
}
