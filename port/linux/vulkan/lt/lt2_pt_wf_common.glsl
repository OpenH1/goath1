// LT2_PT_WF_COMMON.GLSL
//
// Shared definitions, buffer/image contracts, BRDF, fast area-sampled static lamps,
// visibility queries, and packing helpers for the striped wavefront path tracer
// (lt2_pt_wf_*.comp). Included after lt2_common.glsl.

#ifndef LT2_PT_WF_COMMON_GLSL
#define LT2_PT_WF_COMMON_GLSL

// ---------- flags (own.seed.w)
#define WF_FLAG_PLAYABLE         1u
#define WF_FLAG_AUTO_SPP         2u
#define WF_FLAG_RR               4u
#define WF_FLAG_DI_HISTORY       8u
#define WF_FLAG_SECONDARY_GUIDED 16u

// ---------- image slots (unused in PT)
#define WF_IMG_DI_RES_PREV   (LT2_IMAGE_OWN_DIRECT + 0)
#define WF_IMG_DI_RES_CURR   (LT2_IMAGE_OWN_DIRECT + 1)
#define WF_IMG_DI_SURF_PREV  (LT2_IMAGE_OWN_DIRECT + 2)
#define WF_IMG_DI_SURF_CURR  (LT2_IMAGE_OWN_DIRECT + 3)

// ---------- buffer slots (unused in PT)
#define WF_BUF_COUNTS        (LT2_BUFFER_OWN_DIRECT + 0)
#define WF_BUF_PIXEL_MAP     (LT2_BUFFER_OWN_DIRECT + 1)
#define WF_BUF_RAYS          (LT2_BUFFER_OWN_DIRECT + 2)
#define WF_BUF_HITS_BSP      (LT2_BUFFER_OWN_MOVERS + 1)
#define WF_BUF_HITS_MODEL    (LT2_BUFFER_OWN_REFLECT + 0)
#define WF_BUF_RESULTS       (LT2_BUFFER_OWN_EFFECTS + 3)

// ---------- shared constants (matching lt2_bake.glsl / lt2_path_hit.glsl / material.glsl)
#ifndef LT2_LIGHT_FLAG_STILL_COPY
#define LT2_LIGHT_FLAG_STILL_COPY 4096u
#endif
#ifndef LT2_BAKE_HEADER
#define LT2_BAKE_HEADER 0u
#endif
#ifndef LT2_BAKE_LAMPS_BUFFER
#define LT2_BAKE_LAMPS_BUFFER (LT2_BUFFER_OWN_STILL + 1)
#endif
#ifndef LT2_BAKE_SUNS
#define LT2_BAKE_SUNS 8u
#endif
#ifndef LT2_BAKE_SKY_AT
#define LT2_BAKE_SKY_AT (4u + LT2_BAKE_SUNS * 16u)
#endif
#ifndef LT2_BAKE_SKY_MOST
#define LT2_BAKE_SKY_MOST 8u
#endif
#ifndef LT2_BAKE_LAMPS_AT
#define LT2_BAKE_LAMPS_AT (LT2_BAKE_SKY_AT + LT2_BAKE_SKY_MOST * 8u)
#endif
#ifndef LT2_BAKE_LAMP_TRIANGLE
#define LT2_BAKE_LAMP_TRIANGLE 0u
#endif
#ifndef LT2_BAKE_LAMP_FIXTURE
#define LT2_BAKE_LAMP_FIXTURE 1u
#endif
#ifndef LT2_BAKE_LAMP_STILL
#define LT2_BAKE_LAMP_STILL 3u
#endif
#ifndef LT2_BAKE_LAMP_KIND_BITS
#define LT2_BAKE_LAMP_KIND_BITS 8u
#endif
#ifndef LT2_BAKE_LAMP_LIFT_UNIT
#define LT2_BAKE_LAMP_LIFT_UNIT 1.0e-4
#endif
#ifndef LT2_BAKE_GLOW_FIXTURE_FRONT
#define LT2_BAKE_GLOW_FIXTURE_FRONT 1.0e-3
#endif
#ifndef LT2_BAKE_NEAR
#define LT2_BAKE_NEAR 32u
#endif
#ifndef LT2_BAKE_NO_TRIANGLE
#define LT2_BAKE_NO_TRIANGLE 0xFFFFFFFFu
#endif
#ifndef LT2_BAKE_NO_LAMP
#define LT2_BAKE_NO_LAMP 0xFFFFFFFFu
#endif
#ifndef LT2_BAKE_REACH
#define LT2_BAKE_REACH 4096.0
#endif
#ifndef LT2_BAKE_PI
#define LT2_BAKE_PI 3.14159265358979323846
#endif
#ifndef HIT_EVALS
#define HIT_EVALS (4096u * 4u + 4096u * 16u)
#endif
#ifndef EVAL_CLASS_ENVIRONMENT
#define EVAL_CLASS_ENVIRONMENT 1u
#endif
#ifndef EVAL_CLASS_MODEL
#define EVAL_CLASS_MODEL 2u
#endif
#ifndef LT2_PATH_MASK_PHYSICAL
#define LT2_PATH_MASK_PHYSICAL 0x1fu
#define LT2_PATH_MASK_FIRST_PERSON 0x04u
#define LT2_PATH_MASK_PLAYER 0x08u
#define LT2_PATH_MASK_GLOW 0x20u
#endif
#ifndef LT2_MATERIAL_TRANSPARENT
#define LT2_MATERIAL_TRANSPARENT 4u
#define LT2_TRANSMISSION_ALPHA 2u
#define LT2_TRANSMISSION_SHAPE 3u
#define LT2_TRANSMISSION_MODE_SHIFT 24
#define LT2_TRANSMISSION_SCALE 127.0
#endif

// ---------- basic math & RNG
float wf_luminance(vec3 c)
{
    return dot(c, vec3(0.2126, 0.7152, 0.0722));
}

uint wf_next(inout uint h)
{
    h = h * 747796405u + 2891336453u;
    uint w = ((h >> ((h >> 28u) + 4u)) ^ h) * 277803737u;
    return (w >> 22u) ^ w;
}

float wf_random(inout uint h)
{
    return float(wf_next(h) >> 8) * (1.0 / 16777216.0);
}

vec2 wf_random_pair(inout uint h)
{
    float x = wf_random(h);
    return vec2(x, wf_random(h));
}

void wf_frame(vec3 n, out vec3 t, out vec3 b)
{
    float s = n.z >= 0.0 ? 1.0 : -1.0, a = -1.0 / (s + n.z), c = n.x * n.y * a;
    t = vec3(1.0 + s * n.x * n.x * a, s * c, -s * n.x);
    b = vec3(c, s + n.y * n.y * a, -n.y);
}

vec3 wf_cosine(vec3 n, vec2 xi)
{
    vec3 t, b;
    wf_frame(n, t, b);
    float r = sqrt(xi.x), phi = 2.0 * LT2_BAKE_PI * xi.y;
    return normalize(t * (r * cos(phi)) + b * (r * sin(phi)) + n * sqrt(max(1.0 - xi.x, 0.0)));
}

vec3 wf_offset(vec3 p, vec3 n)
{
    const float origin = 1.0 / 32.0, float_scale = 1.0 / 65536.0, int_scale = 256.0;
    ivec3 of_i = ivec3(int_scale * n);
    vec3 p_i = intBitsToFloat(floatBitsToInt(p) + ivec3(mix(vec3(of_i), vec3(-of_i), lessThan(p, vec3(0.0)))));
    return vec3(abs(p.x) < origin ? p.x + float_scale * n.x : p_i.x,
                abs(p.y) < origin ? p.y + float_scale * n.y : p_i.y,
                abs(p.z) < origin ? p.z + float_scale * n.z : p_i.z);
}

float wf_lift(vec3 p)
{
    return 0.004 + 2.0e-6 * max(max(abs(p.x), abs(p.y)), abs(p.z));
}

float wf_cone_spread(float omega)
{
    return 2.0 * sqrt(max(omega, 0.0) / 3.14159265);
}

uint wf_path_mask(uint owner)
{
    return LT2_PATH_MASK_PHYSICAL & ~(lt2_first_person(owner) ? LT2_PATH_MASK_PLAYER : LT2_PATH_MASK_FIRST_PERSON);
}

// Monotonic 1D/2D VkDispatchIndirectCommand update for 64-wide workgroups.
void wf_indirect_update(uint base_word, uint total_items)
{
    if (total_items == 0u)
        return;
    uint groups = (total_items + 63u) >> 6u;
    uint gx = min(groups, 65535u);
    uint gy = (groups + 65534u) / 65535u;
    atomicMax(lt2_buffers[WF_BUF_COUNTS].words[base_word + 0u], gx);
    atomicMax(lt2_buffers[WF_BUF_COUNTS].words[base_word + 1u], gy);
    atomicMax(lt2_buffers[WF_BUF_COUNTS].words[base_word + 2u], 1u);
}

// ---------- vertex & BRDF (matching lt2_pt.comp)
struct PtVertex
{
    vec3 p, n, face, v, diffuse, f0, f90;
    vec2 cone;
    float roughness;
    uint triangle, owner, instance;
};

vec3 pt_fresnel(PtVertex v, float cosine)
{
    return v.f0 + (v.f90 - v.f0) * pow(1.0 - clamp(cosine, 0.0, 1.0), 5.0);
}

vec3 pt_visible_normal(vec3 v, vec3 n, float alpha, vec2 u)
{
    vec3 t, b;
    wf_frame(n, t, b);
    vec3 ve = vec3(dot(v, t), dot(v, b), dot(v, n));
    vec3 vh = normalize(vec3(alpha * ve.xy, ve.z));
    float len2 = dot(vh.xy, vh.xy);
    vec3 t1 = len2 > 0.0 ? vec3(-vh.y, vh.x, 0.0) * inversesqrt(len2) : vec3(1.0, 0.0, 0.0);
    vec3 t2 = cross(vh, t1);
    float r = sqrt(u.x), phi = 2.0 * LT2_BAKE_PI * u.y;
    float a = r * cos(phi), c = mix(sqrt(max(1.0 - a * a, 0.0)), r * sin(phi), 0.5 * (1.0 + vh.z));
    vec3 nh = a * t1 + c * t2 + sqrt(max(1.0 - a * a - c * c, 0.0)) * vh;
    vec3 ne = normalize(vec3(alpha * nh.xy, max(nh.z, 0.0)));
    return normalize(t * ne.x + b * ne.y + n * ne.z);
}

float pt_smith(float cosine, float alpha2)
{
    return sqrt(alpha2 + (1.0 - alpha2) * cosine * cosine);
}

vec3 pt_specular(PtVertex v, vec3 l)
{
    float nv = max(dot(v.n, v.v), 0.0), nl = max(dot(v.n, l), 0.0);
    if (nl <= 0.0 || nv <= 0.0 || all(equal(max(v.f0, v.f90), vec3(0.0))))
        return vec3(0.0);
    vec3 h = normalize(v.v + l);
    float nh = max(dot(v.n, h), 0.0), alpha = max(v.roughness * v.roughness, 0.001);
    float alpha2 = alpha * alpha, den = (1.0 - nh * nh) + nh * nh * alpha2;
    float vis = 0.5 / max(nl * pt_smith(nv, alpha2) + nv * pt_smith(nl, alpha2), 1.0e-8);
    return pt_fresnel(v, dot(v.v, h)) * (alpha2 * vis / max(den * den, 1.0e-14));
}

vec3 pt_diffuse_share(PtVertex v, vec3 l)
{
    if (all(equal(max(v.f0, v.f90), vec3(0.0))))
        return vec3(1.0);
    return (vec3(1.0) - pt_fresnel(v, dot(v.n, v.v))) * (vec3(1.0) - pt_fresnel(v, dot(v.n, l)));
}

bool pt_mirror(PtVertex v)
{
    return v.roughness == 0.0;
}

#ifdef LT2_MATERIAL_GLSL
float pt_roughness(uint material, float roughness, bool authored)
{
    if (!authored && roughness == 0.0 && material < LT2_MATERIALS_MOST)
    {
        uint at = HIT_EVALS + material * 32u;
        uint cube = table.words[at + 8u];
        if ((table.words[at + 1u] & 15u) == EVAL_CLASS_MODEL && cube > 0u && cube < HIT_TEXTURES)
            roughness = uintBitsToFloat(lt2_buffers[LT2_BUFFER_OWN_REFLECT + 1].words[cube]);
    }
    return clamp(lt2_material_roughness(material, roughness), 0.0, 1.0);
}

// Decode primary camera surface vertex and raw G-buffer words (used identically by DI, DI shade, raygen).
bool wf_primary_vertex(ivec2 pixel, out PtVertex v, out uvec4 words, out uvec4 guide)
{
    words = lt2_fetch_uint(LT2_IMAGE_INPUTS, pixel);
    guide = lt2_fetch_uint(LT2_IMAGE_GUIDES, pixel);
    v.face = lt2_unfold(unpackSnorm2x16(words.x));
    v.n = lt2_unfold(unpackSnorm2x16(guide.x));
    if (dot(v.n, v.n) < 0.5 || dot(v.n, v.face) < 0.0)
        v.n = v.face;
    v.owner = words.w;
    float depth = uintBitsToFloat(words.z);
    v.p = pass.camera[0].xyz + lt2_pixel_ray(pixel, v.owner) * depth;
    bool present = (words.y & LT2_INPUT_PRESENT) != 0u &&
        all(greaterThanEqual(pixel, pass.corners.xy)) &&
        all(lessThan(pixel, pass.corners.zw));
    if (!present)
        return false;
    v.v = normalize(pass.camera[0].xyz - v.p);
    if (dot(v.face, v.v) < 0.0) v.face = -v.face;
    if (dot(v.n, v.v) <= 0.0 || dot(v.n, v.face) <= 0.0) v.n = v.face;
    Lt2Vis vis = lt2_vis_read(pixel);
    v.instance = vis.kind != LT2_VIS_KIND_NONE ? vis.instance : 0xffffffffu;
    v.triangle = vis.kind == LT2_VIS_KIND_STRUCTURE ? vis.triangle : LT2_BAKE_NO_TRIANGLE;
    uint material = lt2_surface_material(guide.z, vis);
    lt2_pt_guide_reflectance(material, guide, lt2_fetch(LT2_IMAGE_SPECULAR_ALBEDO, pixel).rgb, v.f0, v.f90);
    v.roughness = pt_roughness(material, float((guide.z >> 16) & 255u) / 255.0, (guide.z & 0xc000u) == 0xc000u);
    v.diffuse = vec3(1.0);
    v.cone = vec2(max(length(pass.camera[0].xyz - v.p) * 2.0 / max(float(pass.size.y), 1.0), 1.0e-4), 0.0);
    return true;
}
#endif

// ---------- WF_IMG_DI_SURF validation
// Surface texel layout: uvec4(words.x, words.z, words.w, guide.z)
bool wf_di_surf_match(uvec4 curr, uvec4 other, float expected_depth)
{
    float other_depth = uintBitsToFloat(other.y);
    if (!(other_depth > 0.0) || isinf(other_depth) || isnan(other_depth))
        return false;
    if (curr.z != other.z || (curr.w & 0x3fffu) != (other.w & 0x3fffu))
        return false;
    if (abs(other_depth - expected_depth) > 0.05 * max(expected_depth, 0.001))
        return false;
    vec3 n0 = lt2_unfold(unpackSnorm2x16(curr.x));
    vec3 n1 = lt2_unfold(unpackSnorm2x16(other.x));
    return dot(n0, n1) > 0.9;
}

// ---------- WF_BUF_RAYS (12 uints = 48 B per ray)
void wf_ray_write(uint ray_idx, vec3 origin, uint packed_flags, vec3 dir, uint seed_h,
    vec3 weight, vec2 cone, uint owner)
{
    uint at = ray_idx * 12u;
    vec3 w = clamp(weight, vec3(0.0), vec3(65504.0));
    float cx = clamp(cone.x, 0.0, 65504.0);
    lt2_buffers[WF_BUF_RAYS].words[at + 0u] = floatBitsToUint(origin.x);
    lt2_buffers[WF_BUF_RAYS].words[at + 1u] = floatBitsToUint(origin.y);
    lt2_buffers[WF_BUF_RAYS].words[at + 2u] = floatBitsToUint(origin.z);
    lt2_buffers[WF_BUF_RAYS].words[at + 3u] = packed_flags;
    lt2_buffers[WF_BUF_RAYS].words[at + 4u] = floatBitsToUint(dir.x);
    lt2_buffers[WF_BUF_RAYS].words[at + 5u] = floatBitsToUint(dir.y);
    lt2_buffers[WF_BUF_RAYS].words[at + 6u] = floatBitsToUint(dir.z);
    lt2_buffers[WF_BUF_RAYS].words[at + 7u] = seed_h;
    lt2_buffers[WF_BUF_RAYS].words[at + 8u] = packHalf2x16(w.rg);
    lt2_buffers[WF_BUF_RAYS].words[at + 9u] = packHalf2x16(vec2(w.b, cx));
    lt2_buffers[WF_BUF_RAYS].words[at + 10u] = floatBitsToUint(cone.y);
    lt2_buffers[WF_BUF_RAYS].words[at + 11u] = owner;
}

void wf_ray_read(uint ray_idx, out vec3 origin, out uint packed_flags, out vec3 dir, out uint seed_h,
    out vec3 weight, out vec2 cone, out uint owner)
{
    uint at = ray_idx * 12u;
    origin = uintBitsToFloat(uvec3(
        lt2_buffers[WF_BUF_RAYS].words[at + 0u],
        lt2_buffers[WF_BUF_RAYS].words[at + 1u],
        lt2_buffers[WF_BUF_RAYS].words[at + 2u]));
    packed_flags = lt2_buffers[WF_BUF_RAYS].words[at + 3u];
    dir = uintBitsToFloat(uvec3(
        lt2_buffers[WF_BUF_RAYS].words[at + 4u],
        lt2_buffers[WF_BUF_RAYS].words[at + 5u],
        lt2_buffers[WF_BUF_RAYS].words[at + 6u]));
    seed_h = lt2_buffers[WF_BUF_RAYS].words[at + 7u];
    vec2 w_rg = unpackHalf2x16(lt2_buffers[WF_BUF_RAYS].words[at + 8u]);
    vec2 w_bc = unpackHalf2x16(lt2_buffers[WF_BUF_RAYS].words[at + 9u]);
    weight = vec3(w_rg, w_bc.x);
    cone = vec2(w_bc.y, uintBitsToFloat(lt2_buffers[WF_BUF_RAYS].words[at + 10u]));
    owner = lt2_buffers[WF_BUF_RAYS].words[at + 11u];
}

// ---------- WF_BUF_RESULTS (4 uints = 16 B per ray)
void wf_result_write(uint ray_idx, vec3 rgb, uint flags_dist)
{
    uint at = ray_idx * 4u;
    lt2_buffers[WF_BUF_RESULTS].words[at + 0u] = floatBitsToUint(rgb.x);
    lt2_buffers[WF_BUF_RESULTS].words[at + 1u] = floatBitsToUint(rgb.y);
    lt2_buffers[WF_BUF_RESULTS].words[at + 2u] = floatBitsToUint(rgb.z);
    lt2_buffers[WF_BUF_RESULTS].words[at + 3u] = flags_dist;
}

void wf_result_add(uint ray_idx, vec3 rgb)
{
    if (any(isnan(rgb)) || any(isinf(rgb)))
        return;
    uint at = ray_idx * 4u;
    vec3 cur = uintBitsToFloat(uvec3(
        lt2_buffers[WF_BUF_RESULTS].words[at + 0u],
        lt2_buffers[WF_BUF_RESULTS].words[at + 1u],
        lt2_buffers[WF_BUF_RESULTS].words[at + 2u]));
    vec3 sum = cur + rgb;
    lt2_buffers[WF_BUF_RESULTS].words[at + 0u] = floatBitsToUint(sum.x);
    lt2_buffers[WF_BUF_RESULTS].words[at + 1u] = floatBitsToUint(sum.y);
    lt2_buffers[WF_BUF_RESULTS].words[at + 2u] = floatBitsToUint(sum.z);
}

// ---------- ray footprint & alpha/glass visibility queries
#ifdef WF_NEED_RAY_OPS
uint wf_ray_mask;

void wf_cone_footprint(vec3 d, float wide, vec3 e1, vec3 e2, vec2 uv[3], out vec2 dx, out vec2 dy)
{
    dx = dy = vec2(0.0);
    vec3 plane = cross(e1, e2);
    float area = dot(plane, plane), facing = dot(d, plane);
    if (area < 1.0e-24 || abs(facing) < 1.0e-20)
        return;
    float s = d.z >= 0.0 ? 1.0 : -1.0, a = -1.0 / (s + d.z), c = d.x * d.y * a;
    vec3 across[2] = vec3[2](vec3(1.0 + s * d.x * d.x * a, s * c, -s * d.x), vec3(c, s + d.y * d.y * a, -d.y));
    vec2 duv[2];
    for (int k = 0; k < 2; k++)
    {
        vec3 v = across[k] * wide;
        v -= d * (dot(v, plane) / facing);
        float wy = dot(cross(v, e2), plane) / area, wz = dot(cross(e1, v), plane) / area;
        duv[k] = wy * (uv[1] - uv[0]) + wz * (uv[2] - uv[0]);
    }
    dx = duv[0];
    dy = duv[1];
}

uint wf_candidate_material(rayQueryEXT q)
{
    uint mesh = uint(rayQueryGetIntersectionInstanceShaderBindingTableRecordOffsetEXT(q, false)) & (HIT_MESHES - 1u);
    uint record = mesh << 2;
    uint primitive = uint(rayQueryGetIntersectionPrimitiveIndexEXT(q, false)) + table.words[record + 3u];
    uint material_word = table.words[table.words[record + 2u] + (primitive >> 1)];
    return HIT_MATERIALS + (((material_word >> ((primitive & 1u) << 4)) & 0xFFFFu) << 4);
}

vec4 wf_candidate_texel(rayQueryEXT q, vec3 d, vec2 cone, uint at)
{
    uint mesh = uint(rayQueryGetIntersectionInstanceShaderBindingTableRecordOffsetEXT(q, false)) & (HIT_MESHES - 1u);
    uint record = mesh << 2;
    uint primitive = uint(rayQueryGetIntersectionPrimitiveIndexEXT(q, false)) + table.words[record + 3u];
    uint corners = table.words[record] + primitive * 3u, attributes = table.words[record + 1u];
    uvec3 indices = uvec3(table.words[corners], table.words[corners + 1u], table.words[corners + 2u]);
    vec2 uv[3];
    for (int corner = 0; corner < 3; corner++)
    {
        uint first = attributes + indices[corner] * 6u;
        uv[corner] = vec2(uintBitsToFloat(table.words[first]), uintBitsToFloat(table.words[first + 1u]));
    }
    vec2 scale = vec2(uintBitsToFloat(table.words[at + 5u]), uintBitsToFloat(table.words[at + 6u]));
    vec2 b = rayQueryGetIntersectionBarycentricsEXT(q, false);
    vec2 st = (uv[0] + (uv[1] - uv[0]) * b.x + (uv[2] - uv[0]) * b.y) * scale;
    vec2 dx = vec2(0.0), dy = vec2(0.0);
    if (any(notEqual(cone, vec2(0.0))))
    {
        uint positions = table.words[record + 2u] + ((attributes - table.words[record]) / 3u + 1u) / 2u;
        mat4x3 to_world = rayQueryGetIntersectionObjectToWorldEXT(q, false);
        vec3 position[3];
        for (int corner = 0; corner < 3; corner++)
        {
            uint where = positions + indices[corner] * 3u;
            position[corner] = to_world * vec4(uintBitsToFloat(table.words[where]), uintBitsToFloat(table.words[where + 1u]),
                uintBitsToFloat(table.words[where + 2u]), 1.0);
        }
        wf_cone_footprint(d, cone.x + cone.y * rayQueryGetIntersectionTEXT(q, false), position[1] - position[0],
            position[2] - position[0], uv, dx, dy);
    }
    uint slot = min(table.words[at + 4u], HIT_TEXTURES - 1u);
    return textureGrad(hit_textures[nonuniformEXT(slot)], st, dx * scale, dy * scale);
}

bool wf_blocks(rayQueryEXT q, vec3 d, out uint glass)
{
    glass = 0u;
    if (rayQueryGetIntersectionGeometryIndexEXT(q, false) != 1)
        return true;
    uint at = wf_candidate_material(q);
    if ((table.words[at + 2u] & LT2_MATERIAL_TRANSPARENT) == 0u)
        return wf_candidate_texel(q, d, vec2(0.0), at).a > uintBitsToFloat(table.words[at + 3u]);
    glass = at;
    return false;
}

bool wf_candidate(rayQueryEXT q, vec3 d, vec2 cone, out vec3 through)
{
    through = vec3(1.0);
    uint at;
    if (wf_blocks(q, d, at))
        return true;
    if (at == 0u)
        return false;
    vec4 texel = table.words[at + 4u] != 0u ? wf_candidate_texel(q, d, cone, at) : vec4(1.0);
    uint word = table.words[at + 15u], mode = word >> LT2_TRANSMISSION_MODE_SHIFT;
    if (mode == LT2_TRANSMISSION_SHAPE && !(texel.a > uintBitsToFloat(table.words[at + 3u])))
        return false;
    vec3 let_through = mode == LT2_TRANSMISSION_ALPHA ? vec3(1.0 - texel.a) :
        unpackUnorm4x8(word).rgb * (255.0 / LT2_TRANSMISSION_SCALE) * (mode == LT2_TRANSMISSION_SHAPE ? vec3(1.0) :
        texel.rgb);
    through = pow(max(let_through, vec3(0.0)), vec3(2.2));
    return false;
}

vec3 wf_visible(vec3 origin, vec3 d, float t_max, vec2 cone)
{
    vec3 through = vec3(1.0);
    rayQueryEXT q;
    LT2_RAY_WALK(q, rayQueryInitializeEXT(q, scene, gl_RayFlagsTerminateOnFirstHitEXT, wf_ray_mask, origin, 0.0, d, t_max))
    {
        vec3 let_through;
        if (wf_candidate(q, d, cone, let_through))
            rayQueryConfirmIntersectionEXT(q);
        else
            through *= let_through;
    }
    if (rayQueryGetIntersectionTypeEXT(q, true) != gl_RayQueryCommittedIntersectionNoneEXT)
        return vec3(0.0);
    return through;
}

vec3 wf_transmission(vec3 origin, vec3 d, float t_max, vec2 cone)
{
    vec3 through = vec3(1.0);
    rayQueryEXT again;
    LT2_RAY_WALK(again, rayQueryInitializeEXT(again, scene, gl_RayFlagsCullOpaqueEXT, wf_ray_mask, origin, 0.0, d, t_max))
    {
        vec3 let_through;
        if (!wf_candidate(again, d, cone, let_through))
            through *= let_through;
    }
    return through;
}

bool wf_path_skip(uint custom, uint instance, uvec3 skip, uint emitter)
{
    return lt2_walk_skipped(custom, skip) || instance + 1u == emitter;
}

vec3 wf_path_visible(vec3 origin, vec3 d, float t_max, vec2 cone, uvec3 skip, uint emitter)
{
    vec3 through = vec3(1.0);
    rayQueryEXT q;
    for (uint walk = 0u; walk < 2u; walk++)
    {
        through = vec3(1.0);
        LT2_SKIP_WALK(q, walk, gl_RayFlagsTerminateOnFirstHitEXT, wf_ray_mask, origin, d, t_max)
        {
            if (wf_path_skip(uint(rayQueryGetIntersectionInstanceCustomIndexEXT(q, false)),
                uint(rayQueryGetIntersectionInstanceIdEXT(q, false)), skip, emitter))
                continue;
            vec3 let_through;
            if (wf_candidate(q, d, cone, let_through))
                rayQueryConfirmIntersectionEXT(q);
            else
                through *= let_through;
        }
        if (walk == 1u || rayQueryGetIntersectionTypeEXT(q, true) == gl_RayQueryCommittedIntersectionNoneEXT ||
            !wf_path_skip(uint(rayQueryGetIntersectionInstanceCustomIndexEXT(q, true)),
                uint(rayQueryGetIntersectionInstanceIdEXT(q, true)), skip, emitter))
            break;
    }
    return rayQueryGetIntersectionTypeEXT(q, true) != gl_RayQueryCommittedIntersectionNoneEXT ? vec3(0.0) : through;
}
#endif

// ---------- fast area-sampled static lamps (NO Arvo spherical-triangle trig!)
#ifdef WF_NEED_LAMPS
uint wf_lamp_word(uint at)
{
    return lt2_buffers[LT2_BAKE_LAMPS_BUFFER].words[at];
}

float wf_lamp_float(uint at)
{
    return uintBitsToFloat(lt2_buffers[LT2_BAKE_LAMPS_BUFFER].words[at]);
}

vec4 wf_lamp_vec4(uint at)
{
    return vec4(wf_lamp_float(at), wf_lamp_float(at + 1u), wf_lamp_float(at + 2u), wf_lamp_float(at + 3u));
}

uint wf_near_at(uint count)
{
    return LT2_BAKE_LAMPS_AT + count * 18u;
}

bool wf_near_list(uint triangle, uint count, out uint at)
{
    at = 0u;
    if (triangle == LT2_BAKE_NO_TRIANGLE || triangle >= table.words[LT2_BAKE_HEADER + 2u])
        return false;
    at = wf_near_at(count) + triangle * LT2_BAKE_NEAR;
    return (wf_lamp_word(at + LT2_BAKE_NEAR - 1u) >> 16) == 65535u;
}

float wf_near_chance(uint at, uint k)
{
    uint below = 0u;
    for (uint m = 0u; m < LT2_BAKE_NEAR; m++)
    {
        uint word = wf_lamp_word(at + m), upto = word >> 16;
        if ((word & 0xFFFFu) == k)
            return float(upto - below) * (1.0 / 65535.0);
        below = upto;
    }
    return 0.0;
}

uint wf_near_draw(uint at, float u, out float chance)
{
    uint scaled = min(uint(u * 65535.0), 65534u);
    uint slot = 0u;
    for (uint half_step = LT2_BAKE_NEAR / 2u; half_step > 0u; half_step >>= 1u)
    {
        uint upper = wf_lamp_word(at + slot + half_step - 1u) >> 16;
        if (upper <= scaled)
            slot += half_step;
    }
    uint word = wf_lamp_word(at + slot);
    uint lower = slot > 0u ? wf_lamp_word(at + slot - 1u) >> 16 : 0u;
    chance = float((word >> 16) - lower) * (1.0 / 65535.0);
    return word & 0xFFFFu;
}

// Fast exact uniform area sampling for triangle/fixture lamps, exact still local lights.
// Produces the exact same unshadowed integral E[f / density] as lt2_bake_lamp(), with zero trig.
vec3 pt_wf_lamp_fast(uint k, vec3 p, vec3 n, vec3 flat_n, vec2 xi, out vec3 y, out float density)
{
    uint at = LT2_BAKE_LAMPS_AT + k * 16u;
    vec4 w0 = wf_lamp_vec4(at), w1 = wf_lamp_vec4(at + 4u), w2 = wf_lamp_vec4(at + 8u),
        w3 = wf_lamp_vec4(at + 12u);
    uint kind_word = wf_lamp_word(at + 3u);
    uint kind = kind_word & ((1u << LT2_BAKE_LAMP_KIND_BITS) - 1u);
    float lift = float(kind_word >> LT2_BAKE_LAMP_KIND_BITS) * LT2_BAKE_LAMP_LIFT_UNIT;
    y = w0.xyz;
    density = 1.0;
    if (kind == LT2_BAKE_LAMP_TRIANGLE || kind == LT2_BAKE_LAMP_FIXTURE)
    {
        vec3 e1 = w1.xyz, e2 = w2.xyz;
        float area = w1.w;
        vec3 facing = cross(e1, e2);
        vec3 rel = p - w0.xyz;
        if (dot(facing, rel) < -1.0e-5 * (2.0 * area))
            return vec3(0.0);
        float f2 = dot(facing, facing);
        if (!(f2 > 1.0e-24))
            return vec3(0.0);
        float inv_f = inversesqrt(f2);
        if (kind == LT2_BAKE_LAMP_FIXTURE)
        {
            float b1 = dot(cross(rel, e2), facing) / f2;
            float b2 = dot(cross(e1, rel), facing) / f2;
            if (b1 >= 0.0 && b2 >= 0.0 && b1 + b2 <= 1.0)
                return vec3(0.0);
            if (dot(rel, facing) * inv_f >= lift - LT2_BAKE_GLOW_FIXTURE_FRONT)
                return vec3(0.0);
        }
        float s = sqrt(xi.x);
        y = w0.xyz + e1 * (s * (1.0 - xi.y)) + e2 * (s * xi.y);
        density = 1.0 / max(area, 1.0e-12);
        vec3 to = y - p;
        float d2 = dot(to, to);
        if (!(d2 > 0.0))
            return vec3(0.0);
        vec3 l = to * inversesqrt(d2);
        vec3 normal = facing * inv_f;
        float emitting = dot(normal, -l), lit = dot(n, l);
        if (emitting <= 0.0 || lit <= 0.0 || dot(flat_n, l) <= 0.0)
            return vec3(0.0);
        y = wf_offset(y, normal);
        return w3.rgb * (emitting * lit / (LT2_BAKE_PI * d2));
    }
    uint index = wf_lamp_word(at + 4u);
    if (index >= lt2_still_count())
        return vec3(0.0);
    uint row = lt2_still_row(index);
    Lt2Light light = lt2_light_record(row);
    Lt2LightMore more = lt2_light_more(row);
    y = lt2_light_point(light, more, light.position.xyz, p, xi);
    vec3 to = y - p;
    if (!(dot(to, to) > 1.0e-8) || dot(flat_n, to) <= 0.0)
        return vec3(0.0);
    return lt2_light_unshadowed(light, more, y, p, n, n);
}

float pt_lamp_target(PtVertex v, vec3 f, vec3 y, uint lamp)
{
    vec3 l = normalize(y - v.p);
    vec3 response = v.diffuse * pt_diffuse_share(v, l);
    uint kind = wf_lamp_word(LT2_BAKE_LAMPS_AT + lamp * 16u + 3u) & 255u;
    if (!pt_mirror(v) || kind == LT2_BAKE_LAMP_STILL)
        response += pt_specular(v, l);
    return wf_luminance(f * response);
}
#endif

// ---------- suns + changing lights (exact match to lt2_pt.comp lines 164-232)
#ifdef WF_NEED_LIGHTS_DIRECT
void wf_direct_suns_and_changing(PtVertex v, vec3 origin, inout uint h, bool primary,
    inout vec3 diffuse, inout vec3 specular, inout vec2 weapon_light)
{
    for (int s = 0; s < lt2_sun_count(); ++s)
    {
        Lt2Light sun = lt2_sun(s);
        vec3 l = lt2_sun_direction(s, wf_random_pair(h));
        float nl = dot(v.n, l);
        if (nl <= 0.0 || dot(v.face, l) <= 0.0)
            continue;
        vec3 e = sun.colour.rgb * nl * wf_visible(origin, l, lt2_sun_reach(sun), v.cone);
        diffuse += e * pt_diffuse_share(v, l);
        specular += e * pt_specular(v, l);
    }
    uvec2 range = lt2_lights_at(v.p);
    uint samples = primary ? 2u : 1u;
    bool enumerate = (own.seed.w & WF_FLAG_PLAYABLE) == 0u || range.y <= samples + 1u;
    uint flashlight = enumerate ? 0xffffffffu : lt2_changing_flashlight(range);
    uint evaluations = enumerate ? range.y : samples + uint(flashlight != 0xffffffffu);
    for (uint i = 0u; i < evaluations; ++i)
    {
        uint row;
        float sample_weight = 1.0;
        if (enumerate)
            row = lt2_light_row(range.x + i);
        else if (i == samples)
            row = flashlight;
        else
        {
            uint draw = wf_next(h);
            if (samples == 2u)
                draw = (draw >> 1) | (i << 31);
            float probability;
            row = lt2_sample_changing(range, draw, probability);
            if (row == 0xffffffffu || !(probability > 0.0))
                continue;
            sample_weight = 1.0 / (float(samples) * probability);
        }
        Lt2Light l = lt2_light_record(row);
        Lt2LightMore m = lt2_light_more(row);
        if (int(l.axis.w + 0.5) == LT2_LIGHT_SUN || (m.unlit != 0u && m.unlit == v.owner) ||
            (m.emitter != 0u && m.emitter == v.instance + 1u) || (m.flags & LT2_LIGHT_FLAG_STILL_COPY) != 0u)
            continue;
        vec3 q = lt2_light_point(l, m, l.position.xyz, v.p, wf_random_pair(h));
        vec3 e = lt2_light_unshadowed(l, m, q, v.p, v.face, v.n);
        vec3 to = q - origin;
        float d = length(to);
        if (!(wf_luminance(e) > 0.0) || !(d > 0.0))
            continue;
        float reach = m.emitter == 0u ? d - max(l.extent.x, 0.0) : d;
        if (reach > 0.0)
            e *= wf_path_visible(origin, to / d, reach, v.cone, uvec3(m.owner, m.carrier, 0u), m.emitter);
        e *= sample_weight;
        vec3 dynamic_d = e * pt_diffuse_share(v, to / d);
        vec3 dynamic_s = vec3(0.0);
        diffuse += dynamic_d;
        if ((m.flags & LT2_LIGHT_FLAG_NO_SPECULAR) == 0u && (!pt_mirror(v) || m.emitter == 0u))
        {
            dynamic_s = e * pt_specular(v, to / d);
            specular += dynamic_s;
        }
        if (primary && (own.seed.w & WF_FLAG_RR) == 0u && lt2_first_person(v.owner) &&
            (own.seed.w & WF_FLAG_PLAYABLE) != 0u &&
            row >= LT2_LIGHT_ROW_CHANGING && (m.flags & LT2_LIGHT_FLAG_FLASHLIGHT) == 0u)
            weapon_light += vec2(wf_luminance(dynamic_d), wf_luminance(dynamic_s));
    }
}
#endif

// ---------- secondary hit shading (shared by shade_bsp & shade_model)
#ifdef WF_NEED_SECONDARY_SHADE
void wf_secondary_static_lamps(PtVertex v, vec3 origin, inout uint h, int candidates,
    out vec3 diffuse, out vec3 specular, out uint winner)
{
    diffuse = vec3(0.0);
    specular = vec3(0.0);
    winner = LT2_BAKE_NO_LAMP;
    uint count = wf_lamp_word(0u);
    float total = wf_lamp_float(2u);
    if (count == 0u || !(total > 0.0))
        return;
    uint alias_at = LT2_BAKE_LAMPS_AT + count * 16u, near_at;
    bool near = wf_near_list(v.triangle, count, near_at);
#ifdef WF_USE_PT_SECONDARY
    bool secondary = pt_secondary_key != 0u;
    uvec3 ids = secondary ? pt_secondary_ids(count) : uvec3(0u);
    bool use_ids = (own.read.w & 1) != 0 && any(notEqual(ids, uvec3(0u)));
    float original_share = 1.0 - dot(vec3(notEqual(ids, uvec3(0u))), vec3(1.0 / 6.0));
#endif
    float sum = 0.0, chosen_target = 0.0;
    vec3 chosen_f = vec3(0.0), chosen_y = vec3(0.0);
    uint chosen_k = LT2_BAKE_NO_LAMP;
    for (int m = 0; m < candidates; ++m)
    {
        uint k;
        float listed = 0.0;
        bool lookup = false;
#ifdef WF_USE_PT_SECONDARY
        uint id = 0u;
        if (use_ids)
        {
            uint slot = uint(wf_random(h) * 6.0);
            if (slot < 3u)
                id = ids[slot];
        }
        if (id != 0u)
        {
            k = id - 1u;
            lookup = near;
        }
        else
#endif
        if (near && wf_random(h) < 0.5)
            k = wf_near_draw(near_at, wf_random(h), listed);
        else
        {
            uint bucket = min(uint(wf_random(h) * float(count)), count - 1u);
            k = wf_random(h) < wf_lamp_float(alias_at + 2u * bucket) ? bucket :
                wf_lamp_word(alias_at + 2u * bucket + 1u);
            lookup = near;
        }
        if (k >= count)
            continue;
        vec3 y;
        float density;
        vec3 f = pt_wf_lamp_fast(k, v.p, v.n, v.face, wf_random_pair(h), y, density);
        float target = wf_luminance(f);
        if (target > 0.0)
            target = pt_lamp_target(v, f, y, k);
        if (!(target > 0.0) || !(density > 0.0))
            continue;
        if (lookup)
            listed = wf_near_chance(near_at, k);
        float powered = wf_lamp_float(LT2_BAKE_LAMPS_AT + k * 16u + 15u) / total;
        float chance = near ? 0.5 * (powered + listed) : powered;
#ifdef WF_USE_PT_SECONDARY
        if (use_ids)
            chance = original_share * chance + dot(vec3(equal(ids, uvec3(k + 1u))), vec3(1.0 / 6.0));
#endif
        float q = chance * density;
        float weight = q > 0.0 ? target / q : 0.0;
        if (!(weight > 0.0) || isinf(weight))
            continue;
        sum += weight;
        if (wf_random(h) * sum < weight)
        {
            chosen_target = target;
            chosen_f = f;
            chosen_y = y;
            chosen_k = k;
        }
    }
    if (!(chosen_target > 0.0))
        return;
    vec3 ray = chosen_y - origin;
    float length_to = length(ray);
    if (!(length_to > 0.0))
        return;
    vec3 e = chosen_f * (sum / (float(candidates) * chosen_target)) *
        wf_visible(origin, ray / length_to, length_to, v.cone);
    vec3 to_l = chosen_y - v.p;
    if (dot(to_l, to_l) > 0.0)
    {
        vec3 l = normalize(to_l);
        diffuse = e * pt_diffuse_share(v, l);
        uint kind = wf_lamp_word(LT2_BAKE_LAMPS_AT + chosen_k * 16u + 3u) & 255u;
        if (!pt_mirror(v) || kind == LT2_BAKE_LAMP_STILL)
            specular = e * pt_specular(v, l);
        winner = chosen_k;
    }
}

void wf_shade_secondary_vertex(PtVertex v, vec3 emission_if_delta, vec3 total_weight,
    uint ray_idx, inout uint h, bool delta)
{
    vec3 origin = v.p + v.face * wf_lift(v.p);
    vec3 diffuse, specular;
    uint winner;
    int candidates = max(own.read.z, 1);
#ifdef WF_USE_PT_SECONDARY
    if ((own.seed.w & WF_FLAG_SECONDARY_GUIDED) != 0u)
    {
        pt_secondary_receiver(v.triangle, v.v);
        candidates = pt_secondary_key != 0u ? max(own.read.z, 1) : 4;
    }
    else
    {
        pt_secondary_key = 0u;
        candidates = 4;
    }
#else
    candidates = 4;
#endif
    wf_secondary_static_lamps(v, origin, h, candidates, diffuse, specular, winner);
#ifdef WF_USE_PT_SECONDARY
    if (pt_secondary_key != 0u && winner != LT2_BAKE_NO_LAMP)
        pt_secondary_record(winner, wf_luminance(v.diffuse * diffuse + specular));
#endif
    vec2 unused_wl = vec2(0.0);
    wf_direct_suns_and_changing(v, origin, h, false, diffuse, specular, unused_wl);

    vec3 rad = (delta ? max(emission_if_delta, vec3(0.0)) : vec3(0.0)) + v.diffuse * diffuse + specular;

    // Terminal sky visibility sample (matching lt2_pt.comp depth == own.seed.y).
    if (lt2_sky_tag_count() > 0u)
    {
        float f = max(v.f0.r, max(v.f0.g, v.f0.b));
        bool glossy_surface = any(greaterThan(max(v.f0, v.f90), vec3(0.0)));
        float chance = !glossy_surface ? 0.0 : all(equal(min(v.f0, v.f90), vec3(1.0))) ? 1.0 : clamp(f, 0.15, 0.85);
        bool glossy = wf_random(h) < chance;
        bool term_delta = glossy && pt_mirror(v);
        vec3 sky_ray, sky_w = vec3(1.0);
        bool valid = true;
        if (glossy)
        {
            float alpha = max(v.roughness * v.roughness, 0.001);
            vec3 hv = term_delta ? v.n : pt_visible_normal(v.v, v.n, alpha, wf_random_pair(h));
            sky_ray = reflect(-v.v, hv);
            float nv = max(dot(v.n, v.v), 0.0), nl = dot(v.n, sky_ray);
            if (!(nl > 0.0))
                valid = false;
            else
            {
                float sv = pt_smith(nv, alpha * alpha), sl = pt_smith(nl, alpha * alpha);
                float ratio = nl * (nv + sv) / max(nl * sv + nv * sl, 1.0e-9);
                sky_w = pt_fresnel(v, dot(v.v, hv)) * (ratio / chance);
            }
        }
        else
        {
            sky_ray = wf_cosine(v.n, wf_random_pair(h));
            sky_w = v.diffuse * pt_diffuse_share(v, sky_ray) / (1.0 - chance);
        }
        if (valid && dot(v.face, sky_ray) > 0.0 && any(greaterThan(sky_w, vec3(0.0))))
        {
            vec3 sky = lt2_sky_tag(sky_ray);
            if (wf_luminance(sky) > 0.0)
            {
                vec2 sky_cone = vec2(v.cone.x, glossy ? v.roughness * v.roughness : wf_cone_spread(1.0 / LT2_BAKE_PI));
                rad += sky_w * sky * wf_visible(origin, sky_ray, LT2_BAKE_REACH, sky_cone);
            }
        }
    }
    wf_result_add(ray_idx, total_weight * rad);
}
#endif

#endif
