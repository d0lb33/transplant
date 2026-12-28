#!/bin/bash
# Every place where 64-bit Direct3D changes a window's layer from the program's thread must send the change
# (w64/d3d11.m, layer_changed): the thread has no run loop, and until then iOS and macOS drop every frame.
set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd)/sandbox.sh"
cd "$(dirname "$0")/../.."
bad=$(grep -nE 'layer\.(drawableSize|pixelFormat|device) *= ' w64/d3d11.m w64/d3d12.h | grep -v layer_changed | grep -v '\[CAMetalLayer layer\]' || true)
if [[ -n "$bad" ]]; then echo "changed but not sent: $bad"; exit 1; fi
# A program's thread has no autorelease pool either: each call that makes Metal objects needs its own (POOL), or they stay.
bad=$(grep -nE '^M\(ID3D11(Device|DeviceContext), (Create(Buffer|Texture|ShaderResourceView|RenderTargetView|DepthStencilView|UnorderedAccessView)|Draw|Dispatch|Clear[A-RT-Z]|Copy|Map|UpdateSubresource)' w64/d3d11.m | grep -vE 'POOL|return mk(tex|buffer)\(' || true)
for f in mktex mkbuffer; do grep -A1 -E "^static uint32_t $f\(.*\{" w64/d3d11.m | grep -q POOL || bad="$bad $f"; done
if [[ -n "$bad" ]]; then echo "no autorelease pool: $bad"; exit 1; fi
echo "shown: passed"
