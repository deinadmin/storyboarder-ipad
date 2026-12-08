#include <metal_stdlib>
using namespace metal;

// MARK: - Shared

struct QuadOut {
    float4 position [[position]];
    float2 uv;       // 0…1 across the canvas (or quad)
    float2 local;    // canvas pixels (for SDF / grain)
};

struct CanvasUniforms {
    float3x3 canvasToClip;   // working canvas px → clip space
    float2 canvasSize;       // working px
    float2 pad;
};

// A canvas-aligned quad, optionally outset by `outset` px (for the shadow).
vertex QuadOut canvasQuadVertex(uint vid [[vertex_id]],
                                constant CanvasUniforms &u [[buffer(0)]],
                                constant float &outset [[buffer(1)]]) {
    float2 corners[4] = { float2(0, 0), float2(1, 0), float2(0, 1), float2(1, 1) };
    float2 c = corners[vid];
    float2 px = mix(float2(-outset), u.canvasSize + outset, c);
    float3 clip = u.canvasToClip * float3(px, 1);
    QuadOut out;
    out.position = float4(clip.xy, 0, 1);
    out.uv = px / u.canvasSize;
    out.local = px;
    return out;
}

// Full-target quad for offscreen passes (commit, flatten). uv (0,0) = top-left.
vertex QuadOut fullscreenVertex(uint vid [[vertex_id]], constant float2 &size [[buffer(0)]]) {
    float2 corners[4] = { float2(0, 0), float2(1, 0), float2(0, 1), float2(1, 1) };
    float2 c = corners[vid];
    QuadOut out;
    out.position = float4(c.x * 2 - 1, 1 - c.y * 2, 0, 1);
    out.uv = c;
    out.local = c * size;
    return out;
}

constexpr sampler linearSampler(filter::linear, mip_filter::linear, address::clamp_to_edge);
constexpr sampler repeatSampler(filter::linear, address::repeat);

// MARK: - Display compositing (premultiplied, source-over)

fragment float4 paperFragment(QuadOut in [[stage_in]], constant float4 &color [[buffer(0)]]) {
    return color;
}

// Soft drop shadow under the sheet, from a rounded-rect distance field.
fragment float4 shadowFragment(QuadOut in [[stage_in]], constant CanvasUniforms &u [[buffer(0)]],
                               constant float2 &params [[buffer(1)]]) {
    float radius = params.x;   // blur radius in canvas px
    float strength = params.y;
    float2 center = u.canvasSize * 0.5;
    float2 p = in.local - float2(0, radius * 0.35) - center; // shadow falls slightly down
    float2 d = abs(p) - center;
    float dist = length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
    float a = strength * (1.0 - smoothstep(-radius * 0.2, radius, dist));
    return float4(0, 0, 0, a);
}

fragment float4 layerFragment(QuadOut in [[stage_in]], texture2d<float> layer [[texture(0)]],
                              constant float &opacity [[buffer(0)]]) {
    return layer.sample(linearSampler, in.uv) * opacity;
}

struct StrokeStyle {
    float4 color;     // straight RGB + tool opacity in .a
    float erase;      // 1 = eraser (destination-out)
    float3 pad;
};

// Flow accumulation approaches but never reaches 1; the eraser snaps the last few percent
// so erased areas end up truly empty.
static inline float eraseCurve(float a) { return saturate(a * 1.08); }

static inline float strokeCoverage(texture2d<float> mask, texture2d<float> prediction, float2 uv) {
    float m = mask.sample(linearSampler, uv).r;
    float p = prediction.sample(linearSampler, uv).r;
    return m + p * (1.0 - m);
}

// The layer being drawn on, with the live stroke composited into it.
fragment float4 activeLayerFragment(QuadOut in [[stage_in]],
                                    texture2d<float> layer [[texture(0)]],
                                    texture2d<float> mask [[texture(1)]],
                                    texture2d<float> prediction [[texture(2)]],
                                    constant float &opacity [[buffer(0)]],
                                    constant StrokeStyle &style [[buffer(1)]]) {
    float4 base = layer.sample(linearSampler, in.uv);
    float a = strokeCoverage(mask, prediction, in.uv) * style.color.a;
    if (style.erase > 0.5) a = eraseCurve(a);
    float4 result;
    if (style.erase > 0.5) {
        result = base * (1.0 - a);
    } else {
        result = float4(style.color.rgb * a, a) + base * (1.0 - a);
    }
    return result * opacity;
}

// Onion skin: a neighbouring board's drawing, recolored to a single tint.
fragment float4 onionFragment(QuadOut in [[stage_in]], texture2d<float> flat [[texture(0)]],
                              constant float4 &tint [[buffer(0)]]) {
    float a = flat.sample(linearSampler, in.uv).a * tint.a;
    return float4(tint.rgb * a, a);
}

// MARK: - Stamping

struct Stamp {
    float2 position;   // working canvas px
    float size;        // diameter px
    float angle;       // radians
    float aspect;      // width / height of the stamp ellipse (tilt elongation)
    float alpha;
    float2 pad;
};

struct StampOut {
    float4 position [[position]];
    float2 uv;
    float2 canvas;
    float alpha;
};

vertex StampOut stampVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                            const device Stamp *stamps [[buffer(0)]],
                            constant float2 &targetSize [[buffer(1)]]) {
    float2 corners[4] = { float2(-0.5, -0.5), float2(0.5, -0.5), float2(-0.5, 0.5), float2(0.5, 0.5) };
    Stamp s = stamps[iid];
    float2 c = corners[vid];
    float2 scaled = c * float2(s.size * s.aspect, s.size);
    float cs = cos(s.angle), sn = sin(s.angle);
    float2 rotated = float2(scaled.x * cs - scaled.y * sn, scaled.x * sn + scaled.y * cs);
    float2 px = s.position + rotated;
    StampOut out;
    out.position = float4(px.x / targetSize.x * 2 - 1, 1 - px.y / targetSize.y * 2, 0, 1);
    out.uv = c + 0.5;
    out.canvas = px;
    out.alpha = s.alpha;
    return out;
}

struct GrainParams {
    float amount;   // 0 = no grain, 1 = full tooth
    float scale;    // canvas px per grain texture repeat
    float2 pad;
};

// Writes coverage into a single-channel mask. Blending is (one, oneMinusSourceColor),
// so stamps accumulate like source-over within the stroke.
fragment float4 stampFragment(StampOut in [[stage_in]],
                              texture2d<float> tip [[texture(0)]],
                              texture2d<float> grain [[texture(1)]],
                              constant GrainParams &g [[buffer(0)]]) {
    float t = tip.sample(linearSampler, in.uv).r;
    float n = grain.sample(repeatSampler, in.canvas / g.scale).r;
    float tooth = saturate((n - 0.32) * 2.6);
    float a = t * mix(1.0, tooth, g.amount) * in.alpha;
    return float4(a, 0, 0, a);
}

// MARK: - Committing a stroke into its layer

fragment float4 commitFragment(QuadOut in [[stage_in]], texture2d<float> mask [[texture(0)]],
                               constant StrokeStyle &style [[buffer(0)]]) {
    float a = mask.sample(linearSampler, in.uv).r * style.color.a;
    if (style.erase > 0.5) a = eraseCurve(a);
    // Paint: premultiplied color, blended source-over.
    // Erase: alpha only, blended (zero, oneMinusSourceAlpha).
    return style.erase > 0.5 ? float4(0, 0, 0, a) : float4(style.color.rgb * a, a);
}

// Copies a texture (with opacity) into a target — used for flattening.
fragment float4 copyFragment(QuadOut in [[stage_in]], texture2d<float> src [[texture(0)]],
                             constant float &opacity [[buffer(0)]]) {
    return src.sample(linearSampler, in.uv) * opacity;
}

// Lifts a selection: the source layer's pixels inside the selection mask.
fragment float4 maskedCopyFragment(QuadOut in [[stage_in]], texture2d<float> src [[texture(0)]],
                                   texture2d<float> selection [[texture(1)]]) {
    return src.sample(linearSampler, in.uv) * selection.sample(linearSampler, in.uv).r;
}
