#include <metal_stdlib>
#include <RealityKit/RealityKit.h>
using namespace metal;

/// The outline shell, sized on screen like the desktop's three.js OutlineEffect: each vertex
/// is pushed out along its normal by a fixed share of the view height, whatever its distance,
/// so outlines stay the same weight from a wide shot to a close-up.
/// custom_parameter().x is that share (the desktop's `thickness`, in clip space).
[[visible]]
void sgOutlineGeometry(realitykit::geometry_parameters params)
{
    auto geometry = params.geometry();
    auto uniforms = params.uniforms();
    float thickness = uniforms.custom_parameter().x;

    float3 normal = normalize(uniforms.normal_to_world() * geometry.normal());
    float4 view = uniforms.model_to_view() * float4(geometry.model_position(), 1.0);
    float depth = max(-view.z, 0.0);
    // A clip-space offset of `thickness` is `thickness · depth / P[1][1]` metres at that depth.
    float focal = max(uniforms.view_to_projection()[1][1], 1e-4);
    geometry.set_world_position_offset(normal * (thickness * depth / focal));
}

/// Flat colour from the material's base tint (black, or the selection colour).
[[visible]]
void sgOutlineSurface(realitykit::surface_parameters params)
{
    half3 color = half3(params.material_constants().base_color_tint());
    params.surface().set_emissive_color(color);
}
