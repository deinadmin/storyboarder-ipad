#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The live canvas's sheet shadow (BrushEngine's `shadowFragment`), in points, so pictures that
// stand in for the canvas (the flying board, the loading cover) wear exactly the same one.
// `sheet` is the sheet's rect in this layer (x, y, width, height); the result is premultiplied.
[[ stitchable ]] half4 sheetShadow(float2 position, half4 color, float4 sheet, float blur, float strength) {
    float2 half_size = sheet.zw * 0.5;
    float2 p = position - float2(0, blur * 0.35) - (sheet.xy + half_size); // shadow falls slightly down
    float2 d = abs(p) - half_size;
    float dist = length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
    float a = strength * (1.0 - smoothstep(-blur * 0.2, blur, dist));
    return half4(0, 0, 0, half(a));
}
