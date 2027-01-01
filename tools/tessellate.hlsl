// Tessellation of Direct3D 12 as an amplification and a mesh shader. tools/stagemerge.py (patches) compiles this for a hull shader
// and puts the game's stages in: the vertex and hull shaders where st_patch is, the domain shader where a position is written.
//   W words that the stages hand on per patch, G patches per amplification group, V and P the most vertices and triangles of a mesh
//   group, AT{...} where the tessellation factors are in those words, QUAD a patch with four sides, PART 1 whole steps, 3 fractional
//   odd, 4 fractional even, FLIP triangles the other way round, MOST the largest factor that the hull shader allows.
// The points are where Direct3D's own tessellator puts them, so patches meet without gaps. A patch is made of strips: each lies between
// an outer line of points and an inner one. Small patches share a mesh group, a large one gets a group for each part of a strip.
#if QUAD
#define SIDES 4
#else
#define SIDES 3
#endif
#define INNER SIDES                 // where the inner factors are, after those of the sides
#define K (V - 2)                   // triangles in a part of a strip: it has two points more
struct st_Load { uint base, parts, first[G], some[G], size[G]; float f[G * 6]; uint d[G * W]; };
static float F[6];                  // the factors of the patch at hand

float whole(float f) { return round(f * 65536) / 65536; }       // Direct3D counts in such steps, and one minus such a number is exact
float factor(float f) {
#if PART == 3
    return whole(clamp(f, 1, min(MOST, 63)));
#elif PART == 4
    return whole(clamp(f, 2, MOST));
#else
    return clamp(ceil(f), 1, MOST);
#endif
}
uint steps(float f) {
#if PART == 3
    return 2 * (uint)ceil(f / 2 + .5) - 1;
#elif PART == 4
    return 2 * (uint)ceil(f / 2);
#else
    return (uint)f;
#endif
}
uint below(uint v) { return v ^ 1u << firstbithigh(v); }        // without its highest bit
float place(uint i, float f) {      // point i of a line from 0 to 1, the same from either end
    uint n = steps(f);
    if (2 * i == n) return .5;
    bool far = 2 * i > n;
    uint k = far ? n - i : i;
#if PART == 1
    float x = whole(k / (float)n);
#else
    float h = PART == 3 ? f / 2 + .5 : f / 2, lo = floor(h), hi = ceil(h);
    uint odd = PART == 3, same = lo == hi ? 1000 : odd ? lo == 1 ? 0 : 2 * below((uint)lo - 1) + 1 : 2 * below((uint)lo) + 1;
    float x = whole(lerp((k > same ? k - 1 : k) / (2 * lo - odd), k / (2 * hi - odd), h - lo));
#endif
    return far ? 1 - x : x;
}

// A point: x is its ring, y the side, z the number on that side. Ring 0 is the edge of the patch. Inside a patch with four sides x is 1 and
// (y, z) a place in the grid.
#define Point uint3
Point on(uint r, uint s, uint i, uint n) { return i == n ? uint3(r, (s + 1) % SIDES, 0) : uint3(r, s, i); }   // a corner has one name
#if QUAD
static const uint EDGE[4] = {1, 2, 3, 0};           // the factor of each side, in the order that goes round the patch
uint across() { return steps(F[4]); }
uint down() { return steps(F[5]); }
bool single() { return across() == 1 && down() == 1; }
uint strips() { return single() ? 1 : 2 + down(); }
uint2 strip(uint s) { return single() ? uint2(1, 1) : s < 4 ? uint2(steps(F[EDGE[s]]), (s & 1 ? down() : across()) - 2) : across() - 2; }
Point outer(uint s, uint a) { return single() || s < 4 ? on(0, s, a, strip(s).x) : uint3(1, 1 + a, s - 3); }
Point inner(uint s, uint b) {
    if (single()) return uint3(0, 3 - b, 0);
    return s == 0 ? uint3(1, 1 + b, 1) : s == 1 ? uint3(1, across() - 1, 1 + b) : s == 2 ? uint3(1, across() - 1 - b, down() - 1) : s == 3 ? uint3(1, 1, down() - 1 - b) : uint3(1, 1 + b, s - 2);
}
float3 at(Point p) {
    if (p.x) return float3(place(p.y, F[4]), place(p.z, F[5]), 0);
    float x = place(p.z, F[EDGE[p.y]]);
    return p.y == 0 ? float3(x, 0, 0) : p.y == 1 ? float3(1, x, 0) : p.y == 2 ? float3(1 - x, 1, 0) : float3(0, 1 - x, 0);
}
uint inside() { return single() ? 0 : (across() - 1) * (down() - 1); }
uint number(Point p) { return (p.z - 1) * (across() - 1) + p.y - 1; }
Point inside(uint i) { return uint3(1, 1 + i % (across() - 1), 1 + i / (across() - 1)); }
#else
static const uint EDGE[3] = {2, 0, 1};
uint rings() { return steps(F[3]); }
uint strips() { uint n = rings(); return 3 * (n / 2) + (n & 1); }               // an odd number leaves a triangle in the middle
uint2 strip(uint s) { uint r = s / 3, n = rings() - 2 * r; return n == 1 ? uint2(1, 0) : uint2(r ? n : steps(F[EDGE[s % 3]]), n - 2); }
Point outer(uint s, uint a) { return on(s / 3, s % 3, a, strip(s).x); }
Point inner(uint s, uint b) { uint r = s / 3, n = rings() - 2 * r; return n == 1 ? uint3(r, 2, 0) : n == 2 ? uint3(r + 1, 0, 0) : on(r + 1, s % 3, b, n - 2); }
float3 at(Point p) {
    float x, y = 0;
    if (p.x) { y = place(p.x, F[3]) * (2 / 3.); x = place(p.x + p.z, F[3]) - y / 2; } else x = place(p.z, F[EDGE[p.y]]);
    float3 o = float3(1 - y - x, x, y);
    return p.y == 0 ? o : p.y == 1 ? o.zxy : o.yzx;
}
uint before(uint r) { return 3 * ((r - 1) * rings() - r * (r - 1)); }           // points on the rings from 1 to r - 1
uint inside() { uint n = rings(); return n & 1 ? before((n + 1) / 2) : before(n / 2) + 1; }
uint number(Point p) { return before(p.x) + p.y * (rings() - 2 * p.x) + p.z; }
Point inside(uint i) {
    uint n = rings() - 2, r = 1;
    [loop] while (n && i >= 3 * n) { i -= 3 * n; n -= 2; r++; }
    return n ? uint3(r, i / n, i % n) : uint3(r, 0, 0);
}
#endif
uint points() { uint n = inside(); for (uint s = 0; s < SIDES; s++) n += steps(F[s]); return n; }
uint number_(Point p) {             // of a point among all of its patch
    uint n = 0;
    for (uint s = 0; s < SIDES; s++) if (p.x || s < p.y) n += steps(F[EDGE[s]]);
    return p.x ? n + number(p) : n + p.z;
}
Point nth(uint i) {
    for (uint s = 0; s < SIDES; s++) { uint n = steps(F[EDGE[s]]); if (i < n) return uint3(0, s, i); i -= n; }
    return inside(i);
}
// how many steps of the outer line the first t triangles of a strip take. The others are on the inner line.
uint outward(uint t, uint2 n) { return (t * n.x + (n.x + n.y) / 2) / (n.x + n.y); }

#if STAGE == 0
groupshared st_Load L;
groupshared uint parts[G], all;
static const uint AT_[] = AT;
[noinline] uint st_patch(uint prim, uint instance, inout uint d[W]) { d[0] = prim; d[W - 1] = instance; return prim; }
[numthreads(G, 1, 1)] void main(uint t : SV_GroupIndex, uint3 g : SV_GroupID) {
    uint d[W], i, n = 0, m = 0, v = 0;
    for (i = 0; i < W; i++) d[i] = 0;
    bool there = st_patch(g.x * G + t, g.y, d) != 0;
    for (i = 0; i < SIDES; i++) { F[i] = asfloat(d[AT_[i]]); there = there && F[i] > 0; F[i] = factor(F[i]); }      // not a number: no patch
    bool more = false;
    for (i = 0; i < SIDES; i++) more = more || F[i] > 1;
    for (i = INNER; i < INNER + (QUAD ? 2 : 1); i++) { F[i] = factor(asfloat(d[AT_[i]])); more = more || F[i] > 1; }
    if (more) for (i = INNER; i < INNER + (QUAD ? 2 : 1); i++) F[i] = max(F[i], PART == 3 ? 1 + 1 / 65536. : 2);      // points on the sides need one inside
    if (there) {
        v = points();
        uint s = strips();
        for (i = 0; i < s; i++) { uint2 q = strip(i); n += q.x + q.y; m += (q.x + q.y + K - 1) / K; }
        for (i = 0; i < W; i++) L.d[t * W + i] = d[i];
        for (i = 0; i < 6; i++) L.f[t * 6 + i] = F[i];
    }
    L.size[t] = v | n << 16;
    parts[t] = m;
    GroupMemoryBarrierWithGroupSync();
    if (t == 0) {
        uint some = 0, groups = 0, vertices = 0, triangles = 0;
        bool open = false;
        for (i = 0; i < G; i++) {
            v = L.size[i] & 0xffff; n = L.size[i] >> 16;
            if (!n) continue;
            if (v > V || n > P) { L.first[some] = groups; L.some[some++] = i; groups += parts[i]; open = false; continue; }
            if (!open || vertices + v > V || triangles + n > P) { L.first[some] = groups++; L.some[some++] = i; vertices = triangles = 0; open = true; }
            vertices += v; triangles += n;
            L.some[some - 1] = (L.some[some - 1] & 0xff) | (i + 1 - (L.some[some - 1] & 0xff)) << 8;
        }
        L.base = g.x * G; L.parts = some; all = groups;
    }
    GroupMemoryBarrierWithGroupSync();
    DispatchMesh(all, 1, 1, L);
}
#else
#define TAKE(p) for (uint f_ = 0; f_ < 6; f_++) F[f_] = L.f[(p) * 6 + f_]
struct Vertex { float4 p : SV_Position; };
[outputtopology("triangle")] [numthreads(T, 1, 1)]
void main(uint t : SV_GroupIndex, uint3 g : SV_GroupID, in payload st_Load L, out vertices Vertex o[V], out indices uint3 x[P]) {
    uint e = 0, i, vertices = 0, triangles = 0, s = 0, a0 = 0, t0 = 0;
    for (i = 1; i < L.parts; i++) if (L.first[i] <= g.x) e = i;
    uint q = L.some[e] & 0xff, some = L.some[e] >> 8;
    uint2 n = 1;
    if (some) for (i = 0; i < some; i++) { vertices += L.size[q + i] & 0xffff; triangles += L.size[q + i] >> 16; }
    else {
        TAKE(q);
        uint part = g.x - L.first[e];
        [loop] while (true) { n = strip(s); uint m = (n.x + n.y + K - 1) / K; if (part < m) break; part -= m; s++; }
        t0 = part * K; triangles = min(K, n.x + n.y - t0); vertices = triangles + 2; a0 = outward(t0, n);
    }
    uint out_ = some ? 0 : outward(t0 + triangles, n) - a0 + 1;         // points of this part on its outer line
    SetMeshOutputCounts(vertices, triangles);
    if (t < vertices) {
        uint p = q, k = t;
        Point w;
        if (some) {
            [loop] while (k >= (L.size[p] & 0xffff)) { k -= L.size[p] & 0xffff; p++; }
            TAKE(p);
            w = nth(k);
        } else { TAKE(q); if (k < out_) w = outer(s, a0 + k); else w = inner(s, t0 - a0 + k - out_); }
        float3 u = at(w);
        o[t].p = float4(u, asfloat(p));
    }
    for (i = t; i < triangles; i += T) {
        uint p = q, k = i, from = 0;
        if (some) {
            [loop] while (k >= L.size[p] >> 16) { k -= L.size[p] >> 16; from += L.size[p] & 0xffff; p++; }
            TAKE(p);
            s = 0;
            [loop] while (true) { n = strip(s); if (k < n.x + n.y) break; k -= n.x + n.y; s++; }
        } else k += t0;
        uint a = outward(k, n), b = k - a;
        bool step = outward(k + 1, n) > a;
        uint3 c;
        if (some) {
            Point second;
            if (step) second = outer(s, a + 1); else second = inner(s, b + 1);
            c = from + uint3(number_(outer(s, a)), number_(second), number_(inner(s, b)));
        } else c = uint3(a - a0, step ? a + 1 - a0 : out_ + b + 1 - (t0 - a0), out_ + b - (t0 - a0));
        x[i] = FLIP ? c.xzy : c;
    }
}
#endif
