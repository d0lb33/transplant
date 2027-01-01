/* DXIL, or the older DXBC, to Metal source on the device. dxil-spirv (for DXBC with dxbc-spirv) reads it and writes SPIR-V, SPIRV-Cross writes Metal source from that. This file gives every resource
   its place in the shader's own list (w64/d3d12_own.h) and changes the source so that the function reads them from there: buffer 2 holds 8 bytes for each
   place, the address of a constant buffer or of a descriptor. What a stage hands to the next one is named as Apple's converter names it, so a stage made here
   works with one that was converted at build. */
#include "dxil_metal.h"
#include "dxil_spirv_c.h"
#include "spirv_msl.hpp"
#include <map>
#include <pthread.h>
#include <regex>
#include <string.h>
using namespace spirv_cross;
using std::string; using std::to_string;

namespace {
struct Part { const uint8_t *p = nullptr; uint32_t n = 0; };
uint32_t word(const uint8_t *p) { uint32_t v; memcpy(&v, p, 4); return v; }
struct Place { char c; uint32_t low, space, count; };
struct Element { string name; uint32_t index, row, start, comps; };
struct Shader {
    std::map<string, Part> parts; std::vector<Place> places; std::vector<Element> in, out; string why, log; std::vector<Element> attributes; bool array = false, lost = false, older = false;   /* older: DXBC */
    int find(char c, uint32_t low, uint32_t space, uint32_t count) { if (!count) count = 1; for (size_t i = 0; i < places.size(); i++) if (places[i].c == c && places[i].low == low && places[i].space == space) { if (places[i].count != 1) array = true; return (int)i; }
        if (!older || places.size() >= 96) { lost = true; return 0; } places.push_back({c, low, space, count}); if (count != 1) array = true; return (int)places.size() - 1; }   /* DXBC has no such list. It is made as the shader is read, and the note says what is in it */
};
bool read_parts(const uint8_t *b, size_t n, Shader &s) {
    if (n < 36 || memcmp(b, "DXBC", 4)) return false; uint32_t size = word(b + 24), count = word(b + 28); if (size > n || !count || count > 64 || 32 + 4 * count > size) return false;
    for (uint32_t i = 0; i < count; i++) { uint32_t at = word(b + 32 + 4 * i); if (at < 32 + 4 * count || at > size - 8) return false; uint32_t len = word(b + at + 4); if (len > size - at - 8) return false; s.parts[string((const char *)b + at, 4)] = {b + at + 8, len}; }
    return true; }
/* as tools/dx12_own.py (places) reads it: the two have to agree on the order */
bool read_places(Shader &s) {
    Part p = s.parts["PSV0"]; if (p.n < 8) return false; uint64_t at = 4 + (uint64_t)word(p.p); if (at + 4 > p.n) return false; uint32_t n = word(p.p + at); if (!n) return true; if (n > 96 || at + 8 > p.n) return false; uint32_t w = word(p.p + at + 4); if (w < 16 || at + 8 + (uint64_t)w * n > p.n) return false;
    static const char kinds[10] = {0, 's', 'b', 't', 't', 't', 'u', 'u', 'u', 'u'};
    for (uint32_t i = 0; i < n; i++) { const uint8_t *q = p.p + at + 8 + (uint64_t)w * i; uint32_t t = word(q), lo = word(q + 8), hi = word(q + 12); if (t > 9 || !kinds[t] || hi < lo) return false; s.places.push_back({kinds[t], lo, word(q + 4), hi == ~0u ? ~0u : hi - lo + 1}); }
    return true; }
/* an entry: 1 has its stream first and its precision last, 5 the stream, and the first form (N) neither */
std::vector<Element> read_signature(Shader &s, const char *tag) {
    Part p; char form = 0; for (char f : {'1', '5', 'N'}) if (auto i = s.parts.find(string(tag) + f); !form && i != s.parts.end()) { p = i->second; form = f; } uint32_t size = form == '1' ? 32 : form == '5' ? 28 : 24, skip = form == 'N' ? 0 : 4;
    std::vector<Element> v; if (p.n < 8) return v; uint32_t n = word(p.p), at = word(p.p + 4); if (n > 64 || at > p.n || (uint64_t)at + size * n > p.n) return v;
    for (uint32_t i = 0; i < n; i++) { const uint8_t *q = p.p + at + size * i + skip - 4; uint32_t name = word(q + 4); if (name >= p.n) continue; const char *t = (const char *)p.p + name; Element e; e.name = string(t, strnlen(t, p.n - name)); for (char &c : e.name) c = (char)tolower(c); e.index = word(q + 8); e.row = word(q + 20); uint32_t mask = q[24]; e.start = mask ? __builtin_ctz(mask) : 0; e.comps = __builtin_popcount(mask); v.push_back(e); }
    return v; }

dxil_spv_bool srv(void *u, const dxil_spv_d3d_binding *d, dxil_spv_srv_vulkan_binding *o) { memset(o, 0, sizeof *o); o->buffer_binding.binding = ((Shader *)u)->find('t', d->register_index, d->register_space, d->range_size); if (d->kind == DXIL_SPV_RESOURCE_KIND_RAW_BUFFER || d->kind == DXIL_SPV_RESOURCE_KIND_STRUCTURED_BUFFER) o->buffer_binding.descriptor_type = DXIL_SPV_VULKAN_DESCRIPTOR_TYPE_SSBO; return DXIL_SPV_TRUE; }
dxil_spv_bool uav(void *u, const dxil_spv_uav_d3d_binding *d, dxil_spv_uav_vulkan_binding *o) { memset(o, 0, sizeof *o); /* its counter is the texture of the same descriptor (CreateUnorderedAccessView in d3d12.h) */ o->buffer_binding.binding = ((Shader *)u)->find('u', d->d3d_binding.register_index, d->d3d_binding.register_space, d->d3d_binding.range_size); o->counter_binding = o->buffer_binding; o->counter_binding.descriptor_type = DXIL_SPV_VULKAN_DESCRIPTOR_TYPE_TEXEL_BUFFER; auto k = d->d3d_binding.kind; if (k == DXIL_SPV_RESOURCE_KIND_RAW_BUFFER || k == DXIL_SPV_RESOURCE_KIND_STRUCTURED_BUFFER) o->buffer_binding.descriptor_type = DXIL_SPV_VULKAN_DESCRIPTOR_TYPE_SSBO; return DXIL_SPV_TRUE; }
dxil_spv_bool cbv(void *u, const dxil_spv_d3d_binding *d, dxil_spv_cbv_vulkan_binding *o) { memset(o, 0, sizeof *o); o->vulkan.uniform_binding.binding = ((Shader *)u)->find('b', d->register_index, d->register_space, d->range_size); return DXIL_SPV_TRUE; }
dxil_spv_bool smp(void *u, const dxil_spv_d3d_binding *d, dxil_spv_vulkan_binding *o) { memset(o, 0, sizeof *o); o->binding = ((Shader *)u)->find('s', d->register_index, d->register_space, d->range_size); return DXIL_SPV_TRUE; }
/* vertex attributes from 11, as Apple's converter has them */
dxil_spv_bool vertex(void *u, const dxil_spv_d3d_vertex_input *d, dxil_spv_vulkan_vertex_input *o) { auto &a = ((Shader *)u)->attributes; o->location = 11 + (unsigned)a.size(); string n = d->semantic; for (char &c : n) c = (char)tolower(c); for (unsigned r = 0; r < (d->rows ? d->rows : 1); r++) a.push_back({n, d->semantic_index + r, 0, 0, 0}); return DXIL_SPV_TRUE; }

/* the arguments of a function, apart */
std::vector<string> split(const string &a) { std::vector<string> v; int deep = 0; string now; for (size_t i = 0; i < a.size(); i++) { char c = a[i]; if (c == '(' || c == '[' || c == '<') deep++; if (c == ')' || c == ']' || c == '>') deep--; if (c == ',' && !deep) { v.push_back(now); now.clear(); if (i + 1 < a.size() && a[i + 1] == ' ') i++; } else now += c; } if (!now.empty()) v.push_back(now); return v; }
void swap_all(string &s, const string &a, const string &b) { for (size_t i = 0; (i = s.find(a, i)) != string::npos; i += b.size()) s.replace(i, a.size(), b); }

const char *helpers = R"(
struct daisyView { ulong at, texture, more; };
template <typename T> struct daisyTexture { ulong at; T t; ulong more; };
struct daisySampler { sampler s; ulong none, bias; };
/* f32tof16 goes toward zero. For the smallest numbers Apple's converter takes the nearest, and so does this */
static inline uint daisyHalves(float2 v) { half2 h = half2(v); ushort2 u = as_type<ushort2>(h); return as_type<uint>(ushort2(u - select(ushort2(0), ushort2(1), abs(float2(h)) > abs(v) && abs(v) >= 0x1p-14f))); }
template <typename T, access A = access::read> struct daisyTexels { texture_buffer<T, A> t; uint first;
    vec<T, 4> read(uint i) const { return t.read(i + first); }
    void write(vec<T, 4> v, uint i) const { t.write(v, i + first); }
    void fence() const { auto x = t; x.fence(); }
    uint get_width() const { return t.get_width() - first; }
    vec<T, 4> atomic_load(uint i) const { return t.atomic_load(i + first); }
    void atomic_store(vec<T, 4> v, uint i) const { t.atomic_store(v, i + first); }
    template <typename V> vec<T, 4> atomic_exchange(uint i, V v) const { return t.atomic_exchange(i + first, v); }
    template <typename V> bool atomic_compare_exchange_weak(uint i, thread vec<T, 4> *e, V v) const { return t.atomic_compare_exchange_weak(i + first, e, v); }
    template <typename V> vec<T, 4> atomic_fetch_add(uint i, V v) const { return t.atomic_fetch_add(i + first, v); }
    template <typename V> vec<T, 4> atomic_fetch_sub(uint i, V v) const { return t.atomic_fetch_sub(i + first, v); }
    template <typename V> vec<T, 4> atomic_fetch_min(uint i, V v) const { return t.atomic_fetch_min(i + first, v); }
    template <typename V> vec<T, 4> atomic_fetch_max(uint i, V v) const { return t.atomic_fetch_max(i + first, v); }
    template <typename V> vec<T, 4> atomic_fetch_and(uint i, V v) const { return t.atomic_fetch_and(i + first, v); }
    template <typename V> vec<T, 4> atomic_fetch_or(uint i, V v) const { return t.atomic_fetch_or(i + first, v); }
    template <typename V> vec<T, 4> atomic_fetch_xor(uint i, V v) const { return t.atomic_fetch_xor(i + first, v); } };
)";

/* SPIRV-Cross writes a read of a texture or a typed buffer where its value is used, which can be after a later write to the same place: a shader that
   reads its counters and then clears them got what it wrote. Here each read gets a variable of its own, at the place the shader has it. */
struct InOrder : CompilerMSL { using CompilerMSL::CompilerMSL;
    void emit_instruction(const Instruction &i) override { if (i.op == spv::OpImageRead || i.op == spv::OpImageSparseRead) forced_temporaries.insert(stream(i)[1]);
        /* The GPU can let a write overtake a read of the same place before it (about one in 500 when a shader does nothing else). A fence comes before a write to what is also read */
        if (i.op == spv::OpImageWrite) if (auto *v = maybe_get_backing_variable(stream(i)[0])) if (!has_decoration(v->self, spv::DecorationNonReadable)) { add_spv_func_and_recompile(SPVFuncImplImageFence); statement("spvImageFence(", to_expression(stream(i)[0]), ");"); }
        CompilerMSL::emit_instruction(i); } };

/* the function's resources come from the shader's own list instead of from arguments */
string reroute(string s, Shader &sh) {
    size_t at = string::npos; for (const char *k : {"kernel ", "vertex ", "fragment "}) for (size_t i = 0; at == string::npos && (i = s.find(k, i)) != string::npos; i++) { size_t l = s.rfind('\n', i), e = s.find('\n', i); if (l != string::npos && (i == l + 1 || s.compare(l + 1, 2, "[[") == 0) && s.find(" main0(", i) < e) at = l; } if (at == string::npos) throw std::runtime_error("no entry point in the Metal source");
    size_t open = s.find("main0(", at), line = s.find('\n', at + 1); if (open == string::npos || line == string::npos || open > line) throw std::runtime_error("an entry point that spans lines"); open += 6; size_t close = s.rfind(')', line), body = s.find("{\n", line); if (close == string::npos || close < open || body == string::npos) throw std::runtime_error("an entry point without a body");
    string keep, load; static const std::regex slot(R"(^(.*?)\s*\[\[(buffer|texture|sampler)\((\d+)\)(?:, [^\]]*)?\]\]$)"), named(R"(^(.*?)([&*]?)\s*(\w+)$)"); bool sizes = false;
    for (const string &a : split(s.substr(open, close - open))) {
        std::smatch m, d; if (!std::regex_match(a, m, slot)) { if (a.find("[[") == string::npos) throw std::runtime_error("an argument without a place: " + a); if (a.find("[[buffer(") != string::npos) throw std::runtime_error("an array of buffers"); keep += (keep.empty() ? "" : ", ") + a; continue; }
        string decl = m[1], what = m[2]; swap_all(decl, " __restrict", ""); unsigned n = (unsigned)std::stoul(m[3]); if (decl.find("spvBufferSizeConstants") != string::npos) { sizes = true; continue; } if (n >= sh.places.size()) throw std::runtime_error("an argument of unknown use: " + a); string root = "daisyRoot[" + to_string(n) + "]";
        if (!std::regex_match(decl, d, named)) throw std::runtime_error("an argument of unknown form: " + a); string type = d[1], ref = d[2], name = d[3];
        if (what == "buffer") { bool plain = ref == "*" && name.compare(0, 14, "spvBufferAlias") == 0; if (ref != "&" && !plain) throw std::runtime_error("a buffer of unknown form: " + a); string to = sh.places[n].c == 'b' ? root : "((constant daisyView *)" + root + ")->at"; load += plain ? "    " + type + "* " + name + " = (" + type + " *)(" + to + ");\n" : "    " + type + "& " + name + " = *(" + type + " *)(" + to + ");\n"; }
        else if (what == "sampler") load += "    sampler " + name + " = ((constant daisySampler *)" + root + ")->s;\n";
        else if (type.compare(0, 15, "texture_buffer<") == 0) load += "    " + type + " " + name + " = { ((constant daisyTexture<" + ("daisyPlain<" + type.substr(15)) + "> *)" + root + ")->t, uint(((constant daisyView *)" + root + ")->more >> 32) & 0xffu };\n";
        else { if (type.compare(0, 6, "array<") == 0) throw std::runtime_error("an array of textures"); load += "    " + type + " " + name + " = ((constant daisyTexture<" + type + "> *)" + root + ")->t;\n"; } }
    /* SPIRV-Cross writes some stores to arrays as through a pointer */
    static const std::regex shared(R"(\n\s*(?:threadgroup )?spvUnsafeArray<[^;=\n]*> (\w+)(?=[;\s=]))"); std::vector<string> arrays; for (std::sregex_iterator i(s.begin() + body, s.end(), shared), e; i != e; ++i) arrays.push_back((*i)[1]); string rest = s.substr(body + 2); for (auto &n : arrays) swap_all(rest, "*" + n + "[", n + "[");
    if (!sh.places.empty()) keep += (keep.empty() ? "" : ", ") + string("constant ulong *daisyRoot [[buffer(2)]]");
    s = s.substr(0, open) + keep + s.substr(close, body + 2 - close) + load + rest;
    swap_all(s, "as_type<uint>(half2(", "daisyHalves((");
    swap_all(s, "texture_buffer<", "daisyTexels<"); swap_all(s, "daisyPlain<", "texture_buffer<");
    if (sizes) { static const std::regex size(R"(constant uint& (\w+) = spvBufferSizeConstants\[(\d+)\];)"), param(R"(constant uint& (\w+BufferSize))"); s = std::regex_replace(s, size, "const uint $1 = uint(((constant daisyView *)daisyRoot[$2])->more);"); s = std::regex_replace(s, param, "const uint $1"); if (s.find("spvBufferSizeConstants") != string::npos) throw std::runtime_error("buffer lengths of unknown use"); }
    size_t head = s.find("using namespace metal;\n"); if (head == string::npos) throw std::runtime_error("no header in the Metal source"); s.insert(head + 23, helpers); return s; }

/* [[user(locn3)]] and [[user(locn3_2)]] are a row of the signature and where in it a value starts */
string rename(const string &s, const std::vector<Element> &sig) {
    static const std::regex user(R"(user\(locn(\d+)(?:_(\d+))?\))"); string out; size_t last = 0;
    for (std::sregex_iterator i(s.begin(), s.end(), user), e; i != e; ++i) { unsigned row = (unsigned)std::stoul((*i)[1]), col = (*i)[2].matched ? (unsigned)std::stoul((*i)[2]) : 0; const Element *f = nullptr; for (auto &x : sig) if (x.row <= row && x.start == col && (!f || x.row > f->row)) f = &x;
        if (!f) throw std::runtime_error("a value between stages that the signature does not have"); unsigned index = f->index; if (f->row != row) { unsigned up = row - f->row; index += up; } out += s.substr(last, i->position() - last) + "user(" + f->name + to_string(index) + ")"; last = i->position() + i->length(); }
    return out + s.substr(last); }

template <typename T> void option(dxil_spv_converter c, T o) { dxil_spv_converter_add_option(c, &o.base); }
struct Run { dxil_spv_parsed_blob blob = nullptr; dxil_spv_converter conv = nullptr; Run() { dxil_spv_begin_thread_allocator_context(); } ~Run() { if (conv) dxil_spv_converter_free(conv); if (blob) dxil_spv_parsed_blob_free(blob); dxil_spv_set_thread_log_callback(nullptr, nullptr); dxil_spv_end_thread_allocator_context(); } };

void make(const string &kind, const void *code, size_t n, Shader &sh, string &source, string &note) {
    if (kind != "vs" && kind != "ps" && kind != "pd" && kind != "cs") throw std::runtime_error("a " + kind + " shader");
    if (!read_parts((const uint8_t *)code, n, sh) ) throw std::runtime_error("a damaged container"); if (!sh.parts.count("DXIL")) { if (!sh.parts.count("SHEX") && !sh.parts.count("SHDR")) throw std::runtime_error("a damaged container, or no shader in it"); sh.older = true; }
    else if (!read_places(sh)) throw std::runtime_error("no list of its resources"); sh.in = read_signature(sh, "ISG"); sh.out = read_signature(sh, "OSG");
    Run r; dxil_spv_set_thread_log_callback([](void *u, dxil_spv_log_level l, const char *m) { auto &s = *(Shader *)u; if (l >= DXIL_SPV_LOG_LEVEL_ERROR && s.log.empty()) s.log = m; }, &sh);
    if (dxil_spv_parse_dxil_blob(code, n, &r.blob) != DXIL_SPV_SUCCESS) throw std::runtime_error("bytecode that cannot be read: " + sh.log); auto stage = dxil_spv_parsed_blob_get_shader_stage(r.blob);
    if (stage != (kind == "vs" ? DXIL_SPV_STAGE_VERTEX : kind == "cs" ? DXIL_SPV_STAGE_COMPUTE : DXIL_SPV_STAGE_PIXEL)) throw std::runtime_error("another stage than was asked for"); if (dxil_spv_create_converter(r.blob, &r.conv) != DXIL_SPV_SUCCESS) throw std::runtime_error("no converter");
    auto c = r.conv; dxil_spv_converter_set_srv_remapper(c, srv, &sh); dxil_spv_converter_set_uav_remapper(c, uav, &sh); dxil_spv_converter_set_cbv_remapper(c, cbv, &sh); dxil_spv_converter_set_sampler_remapper(c, smp, &sh); if (kind == "vs") dxil_spv_converter_set_vertex_input_remapper(c, vertex, &sh);
    option(c, dxil_spv_option_typed_uav_read_without_format{{DXIL_SPV_OPTION_TYPED_UAV_READ_WITHOUT_FORMAT}, DXIL_SPV_TRUE}); option(c, dxil_spv_option_ssbo_alignment{{DXIL_SPV_OPTION_SSBO_ALIGNMENT}, 4}); option(c, dxil_spv_option_shader_demote_to_helper{{DXIL_SPV_OPTION_SHADER_DEMOTE_TO_HELPER}, DXIL_SPV_TRUE});
    option(c, dxil_spv_option_subgroup_properties{{DXIL_SPV_OPTION_SUBGROUP_PROPERTIES}, 32, 32}); option(c, dxil_spv_option_dead_code_eliminate{{DXIL_SPV_OPTION_DEAD_CODE_ELIMINATE}, DXIL_SPV_TRUE});
    if (kind == "pd") option(c, dxil_spv_option_dual_source_blending{{DXIL_SPV_OPTION_DUAL_SOURCE_BLENDING}, DXIL_SPV_TRUE});
    if (dxil_spv_converter_run(c) != DXIL_SPV_SUCCESS) throw std::runtime_error("to SPIR-V: " + sh.log); if (sh.array) throw std::runtime_error("an array of resources"); if (sh.lost) throw std::runtime_error("a resource that its list does not have");
    dxil_spv_compiled_spirv v; if (dxil_spv_converter_get_compiled_spirv(c, &v) != DXIL_SPV_SUCCESS) throw std::runtime_error("no SPIR-V"); unsigned tg[3] = {1, 1, 1}, wave = 0; if (kind == "cs") { dxil_spv_converter_get_compute_workgroup_dimensions(c, tg, tg + 1, tg + 2); if (dxil_spv_converter_get_compute_required_wave_size(c, &wave) == DXIL_SPV_SUCCESS && wave && wave != 32) throw std::runtime_error("a wave size of " + to_string(wave)); }
    InOrder m((const uint32_t *)v.data, v.size / 4); auto o = m.get_msl_options(); o.platform = CompilerMSL::Options::iOS; o.set_msl_version(3, 1); o.texture_buffer_native = true; o.enable_decoration_binding = true; o.ios_use_simdgroup_functions = true; o.ios_support_base_vertex_instance = true; o.buffer_size_buffer_index = 1000; o.pad_fragment_output_components = true; m.set_msl_options(o);
    /* DXBC declares only the parts of an input that a pixel shader reads, and Metal wants the type that the vertex shader writes */
    if (kind != "vs" && sh.older) for (auto &e : sh.in) m.add_msl_shader_input({e.row, e.start, MSL_SHADER_VARIABLE_FORMAT_OTHER, spv::BuiltInMax, e.comps, MSL_SHADER_VARIABLE_RATE_PER_VERTEX});
    source = reroute(m.compile(), sh); source = rename(source, kind == "vs" ? sh.out : sh.in); if (kind == "vs") swap_all(source, "[[position]]", "[[position, invariant]]");
    note = "{\"EntryPoint\":\"main0\",\"state\":{\"tg_size\":[" + to_string(tg[0]) + "," + to_string(tg[1]) + "," + to_string(tg[2]) + "],\"vertex_inputs\":["; for (size_t i = 0; i < sh.attributes.size(); i++) note += (i ? "," : "") + string("{\"index\":") + to_string(i) + ",\"name\":\"" + sh.attributes[i].name + to_string(sh.attributes[i].index) + "\"}";
    note += "]},\"own\":["; for (size_t i = 0; i < sh.places.size(); i++) { auto &p = sh.places[i]; note += (i ? "," : "") + string("[\"") + p.c + "\"," + to_string(p.low) + "," + to_string(p.space) + "," + to_string(p.count) + "]"; } note += "]}"; }
struct Ask { const char *kind; const void *code; size_t n; dxil_metal_result *r; };
void *answer(void *u) {
    Ask *a = (Ask *)u; auto r = a->r; try { Shader sh; string source, note; make(a->kind, a->code, a->n, sh, source, note); r->source = strdup(source.c_str()); r->note = strdup(note.c_str()); }
    catch (const std::exception &e) { r->why = strdup(e.what()); } catch (...) { r->why = strdup("an unknown error"); } return nullptr; }
}

/* On a thread of its own: both projects walk a shader's blocks by recursion, and the threads that make pipelines have small stacks */
int dxil_metal(const char *kind, const void *code, size_t n, dxil_metal_result *r) {
    memset(r, 0, sizeof *r); Ask a = {kind, code, n, r}; pthread_t t; pthread_attr_t at; pthread_attr_init(&at); pthread_attr_setstacksize(&at, 16 << 20); int no = pthread_create(&t, &at, answer, &a); pthread_attr_destroy(&at); if (no) { r->why = strdup("no thread for it"); return 0; }
    pthread_join(t, nullptr); return r->source && r->note; }
void dxil_metal_free(dxil_metal_result *r) { free(r->source); free(r->note); free(r->why); memset(r, 0, sizeof *r); }
