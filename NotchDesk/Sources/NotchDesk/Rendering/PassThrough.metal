#include <metal_stdlib>
using namespace metal;

// One oversized triangle covers the target without a seam or vertex buffers.
vertex float4 desktopVertex(uint index [[vertex_id]]) {
    const float2 corners[] = { float2(-1, -1), float2(3, -1), float2(-1, 3) };
    return float4(corners[index], 0, 1);
}

// Both the fragment position and the SCK texture have a top-left origin.
// Input and output dimensions are validated by Swift. No filtering or y flip.
fragment half4 desktopPixel(float4 position [[position]],
                            texture2d<half, access::read> source [[texture(0)]]) {
    return half4(source.read(uint2(position.xy)).rgb, 1.0h);
}
