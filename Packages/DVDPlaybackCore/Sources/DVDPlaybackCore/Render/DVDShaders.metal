#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 texCoord;
};

vertex VertexOut vertexPassthrough(uint vid [[vertex_id]]) {
    float4 positions[] = {
        float4(-1, -1, 0, 1), float4( 1, -1, 0, 1),
        float4(-1,  1, 0, 1), float4( 1,  1, 0, 1)
    };
    float2 texCoords[] = {
        float2(0, 1), float2(1, 1),
        float2(0, 0), float2(1, 0)
    };
    VertexOut out;
    out.position = positions[vid];
    out.texCoord = texCoords[vid];
    return out;
}

fragment float4 fragmentYCbCrToRGB(
    VertexOut in [[stage_in]],
    texture2d<float, access::sample> textureY   [[texture(0)]],
    texture2d<float, access::sample> textureCbCr [[texture(1)]]
) {
    constexpr sampler s(filter::linear);
    float y = textureY.sample(s, in.texCoord).r;
    float2 cbcr = textureCbCr.sample(s, in.texCoord).rg;

    // BT.601 video-range matrix (standard for DVD MPEG-2)
    float4x4 ycbcrToRGB = float4x4(
        float4(+1.1644, +1.1644, +1.1644, +0.0),
        float4(+0.0000, -0.3918, +2.0172, +0.0),
        float4(+1.5960, -0.8130, +0.0000, +0.0),
        float4(-0.8708, +0.5296, -1.0811, +1.0)
    );
    return ycbcrToRGB * float4(y, cbcr.x, cbcr.y, 1.0);
}
