// for shaders12.c: what a build finds none of, so the app makes them on the device
#define RS "RootConstants(num32BitConstants=4,b0),UAV(u0)"
cbuffer Frame : register(b0) { float2 at; uint times, add; };
struct V { float4 at : SV_Position; float2 u : TEXCOORD; };
RWStructuredBuffer<uint> o : register(u0);

[RootSignature(RS)] V vertex(uint i : SV_VertexID) { V v; v.u = float2(i << 1 & 2, i & 2); v.at = float4(v.u * 2 - 1, 0.5, 1); return v; }
[RootSignature(RS)] float4 pixel(V v) : SV_Target { return v.u.x < at.x ? float4(1, 0, at.y, 1) : float4(at.y, v.u.y > 0.25, 0, 1); }
[RootSignature(RS)] [numthreads(16, 1, 1)] void compute(uint i : SV_DispatchThreadID) { uint n = add; for (uint k = 0; k < times; k++) n += i * k; o[i] = n; o[16] = 1; uint w = WaveActiveCountBits(i < 16); if (WaveIsFirstLane()) InterlockedAdd(o[17], w); }
