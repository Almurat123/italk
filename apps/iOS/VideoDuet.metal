#include <metal_stdlib>
using namespace metal;

// IT-1225-DUET (VideoDuet.swift). Same perimeter, counter-moving wavefronts
// and palette as the selected preview. This shader only shades its own overlay.
[[ stitchable ]] half4 iTalkDuet(float2 xy, half4 source, float2 size, float4 corners, float time) {
    float2 near = min(xy, size - xy);
    float unit = clamp(min(size.x, size.y) / 280.0f, .85f, 2.0f);
    if (min(near.x, near.y) >= 40.0f * unit) return half4(0);
    bool left = xy.x < size.x * .5f;
    bool top = xy.y < size.y * .5f;
    // An edge-to-edge hosting view can supply zero container insets even
    // on a rounded phone. The preview's 40/280 ratio is for tall phones only.
    float shorter = min(size.x, size.y);
    float radius = top ? (left ? corners.x : corners.y) : (left ? corners.z : corners.w);
    float fallback = max(size.x, size.y) > 1.9f * shorter ? shorter / 7.0f : 0.0f;
    float r = clamp(radius > 0.0f ? radius : fallback, 0.0f, shorter * .5f);
    float2 q = max(float2(r) - near, 0.0f);
    float d = (max(r, min(near.x, near.y)) - length(q)) / unit;
    if (d >= 40.0f || d <= -5.0f) return half4(0);

    // Arc length measured from the bottom midpoint. Treat the curved part
    // as the corresponding fraction of the horizontal and vertical runs.
    float halfWidth = size.x * .5f;
    float u;
    if (near.x < r && near.y < r) {
        u = halfWidth - r + (4.0f / M_PI_F) * r * atan2(q.x, q.y);
    } else if (near.x < near.y) {
        // Even when r == 0, vertical edges advance with y, not x.
        u = halfWidth + near.y;
    } else {
        u = halfWidth - near.x;
    }
    if (top) u = size.x + size.y - u;
    float y = u / (size.x + size.y);
    float s = left ? y * .5f : 1.0f - y * .5f;
    float angle = 2.0f * M_PI_F * s;
    float p = .5f + .43f * cos(3.5f * time - .55f);
    float2 fronts = float2(y - p, y + p - 1.0f) / float2(.19f, .155f);
    float flare = dot(float2(.85f,.65f), exp(-fronts * fronts));
    float flow = .48f * sin(3 * angle - 2.3f * time) + .29f * sin(5 * angle + 1.8f * time)
               + .23f * sin(2 * angle + .7f * time);
    float hue = .032f + .82f * (1 - y) + .135f * sin(3 * time + angle)
              + .105f * sin(1.63f * time) + .018f * flow;
    constexpr float3 stops[] = {
        {229,106,255}, {92,82,252}, {57,127,255}, {128,222,255},
        {157,117,251}, {239,105,212}, {255,186,99}, {255,118,71},
        {255,69,152}, {255,92,181}, {173,83,255}, {95,108,255}
    };
    float pos = fract(hue) * 12;
    int j = min(11, int(pos));
    float3 base = mix(stops[j], stops[(j+1)%12], smoothstep(0.0f,1.0f,fract(pos)));
    float breath = sin(3.65f * time - .82f);
    float onset = .24f * smoothstep(0.0f,.12f,time) + .76f * smoothstep(0.0f,.107f,time - .14f * abs(y-.5f) + .018f);
    float energy = .15f + .7f * exp(-3.6f * time);
    float height = max(.5f,.94f * (.9f + .18f*flow + .13f*breath + .23f*energy + .37f*flare));
    float w = (.54f+.46f*onset) * .944f * height;
    float3 width = float3(.91f + 1.35f*w, 2.4f + w*(2.1f+1.85f*flare),
        5.4f + (.83f+.22f*cos(3.2f*time))*(5.6f + 5.6f*flare + 2.3f*energy)*w);
    float3 z = max(d, 0.0f) / width;
    float3 band = exp(-z*z);
    float lean = .44f * sin(2*angle-time*2.4f);
    float split = (.14f+.36f*abs(lean))*(1-band.y);
    float white = (.08f+.115f*energy+.07f*flow*flow+.19f*flare)*band.x+.04f*band.y;
    float3 ink = mix(base, stops[(j+(lean<0 ? 11 : 1))%12], split) / 255.0f;
    float3 color = mix(ink * (.92f+.08f*band.y), float3(1), white);
    float alpha = .89f * onset * (dot(band,float3(.289f,.434f,.375f)) * min(1.0f,.9f*height+.086f)+.07f*band.x)
                * (1-smoothstep(30.0f,40.0f,d));
    return half4(half3(color),1) * half(alpha * smoothstep(-5.0f,0.0f,d)) * source.a;
}
