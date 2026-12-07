// LT2_BAKE.GLSL
//
// lt2, lane C: the bake's own kernels' parts (lt/lt2_bake*.comp; xgpu_vulkan_lt2_bake.c), after lt2_common.glsl and
// lt2_still.glsl (the texels' layout). Not an interface: only the bake's kernels include it (it defines unfold and
// cone_footprint for lt/material.glsl, which it includes).
//
// A sample of a texel (lt/lt2_bake.comp) takes, at a point of the texel's hat support (lt/store_bake.glsl's
// placement: a sub-triangle about the lattice point, the hat's density in it, moved onto the surface the vertex
// normals describe, Hanika 2021), at the triangle's interpolated normal:
//   - the still lamps' direct light: RIS over LT2_BAKE_CANDIDATES lamps drawn half by their power, half from the
//     texel's triangle's near lamps (lt2_bake_near_*: the lamps that can light it most, lt/lt2_bake_near.comp) (the
//     level's emissive triangles, each drawn by the solid angle it fills where that is well defined; lane D's still
//     point, spot and panel lights, by lane D's own functions), one shadow ray through the still world (LT2_BAKE_MASK_STILL: the
//     structure and the scenery that never moves), alpha-tested, tinted by the transparent surfaces it passes; its
//     direction for the dominant direction;
//   - each sun's visibility (lane D's first LT2_BAKE_SUNS_HELD suns: one ray a sun, along its axis where its disk is
//     sharp, else a point of its disk, as lane F's lt2_suns draws them), for the bounce and the bake's readers; and
//     whether it saw any of each of the first LT2_BAKE_SUNS_SEEN suns' (the texel's suns seen, a bit each: lane F
//     traces no ray to a sun the still world hides from every sample about a point);
//   - the gather: the sky's light, the glowing surfaces' (their emission as drawn, where no lamp of the bake's is
//     theirs) and every bounce, two techniques by the balance heuristic: one cosine ray (at its hit the still world's
//     light there, albedo times the bake's light at its texels, or at a hit of no texels its
//     suns' and lamps' direct light and one cosine ray's light more, the sky's or the next surface's: lt2_bake.comp's
//     lt2_bake_hit_light; the sky's where it leaves the scene) and one ray drawn from the sky's wide fills
//     (lt2_sky_tag_sample). The sky is the sky tag's, as the lightmap tool lit the level (lt2_sky_tag.glsl: its dome, the
//     outdoor ambient, and its wide fills, in the tool's units; their light is the gather's alone, as no sun of lane
//     D's or F's is theirs), not the sky map of the sky as drawn, which the tool never saw. The two directions are the sample's R4 point (Roberts' generalized golden
//     ratio, a start of the texel's own): the texel's samples are a low-discrepancy set over its hemisphere, so its
//     error falls faster than a random set's.
// Every sample adds to the texel's sums (lt/lt2_still.glsl); the bake's rounds and its smoothing are
// xgpu_vulkan_lt2_bake.c's.

#ifndef LT2_BAKE_GLSL
#define LT2_BAKE_GLSL

#include "lt2_lamps.glsl"
#define LT2_BAKE_CANDIDATES 8
// (each structure triangle's near lamps: LT2_BAKE_NEAR words a triangle after the lamps' alias table, each a lamp's
// index (low 16 bits, LT2_BAKE_NEAR_NONE none) and the list's cumulative chance to it in 65535ths (high 16 bits),
// the last 65535 where the list holds any; lt/lt2_bake_near.comp makes them, xgpu_vulkan_lt2_bake.c sizes them)
#define LT2_BAKE_NEAR 32u
#define LT2_BAKE_NEAR_NONE 0xFFFFu
// (a triangle of none: a hit's, the reference's)
#define LT2_BAKE_NO_TRIANGLE 0xFFFFFFFFu
// (a dispatch's threads a row: its groups of 64 in x at most 16384, rows in y)
#define LT2_BAKE_ROW (16384u * 64u)
// the own words' flags: the work's texels are the list's (LT2_BAKE_LIST_BUFFER), not a run
#define LT2_BAKE_FROM_LIST 1u
// how far a sample's rays reach (past any BSP: lt/e1.frag's SUN_REACH)
#define LT2_BAKE_REACH 4096.0
#define LT2_BAKE_PI 3.14159265358979323846

// the still world the bake's rays meet: the structure (xgpu_stream.h's XGPU_WORLD_AO_INSTANCE_STRUCTURE, the static
// placements it holds with it) and the objects classed still (XGPU_VULKAN_INSTANCE_STILL: scenery that can never
// move, xgpu_vulkan_rt.c's rt_instance_of)
#define RT_MASK_STRUCTURE 0x01u
#define LT2_BAKE_MASK_STILL 0x41u
// (the instances the walks below meet: the still world's, but where an includer names others first: lt2's reference,
// lt/lt2_reference.comp, the whole scene's)
#ifndef LT2_BAKE_MASK_TRACED
#define LT2_BAKE_MASK_TRACED LT2_BAKE_MASK_STILL
#endif

// ---------- the work's texel

// the dispatch's k-th texel: its index, false past the work
bool lt2_bake_texel(uint first, uint count, uint flags, out uint t)
{
    uint k = gl_GlobalInvocationID.x + gl_GlobalInvocationID.y * LT2_BAKE_ROW;
    t = 0u;
    if (k >= count)
        return false;
    t = (flags & LT2_BAKE_FROM_LIST) != 0u ? lt2_buffers[LT2_BAKE_LIST_BUFFER].words[first + k] : first + k;
    return t < table.words[LT2_BAKE_HEADER + 3u] && table.words[LT2_BAKE_HEADER] != 0u;
}

void lt2_bake_put(uint t, uint q, vec4 v)
{
    uint at = t * LT2_BAKE_TEXEL_WORDS + q * 4u;
    uvec4 w = floatBitsToUint(v);
    lt2_buffers[LT2_BUFFER_OWN_STILL].words[at] = w.x;
    lt2_buffers[LT2_BUFFER_OWN_STILL].words[at + 1u] = w.y;
    lt2_buffers[LT2_BUFFER_OWN_STILL].words[at + 2u] = w.z;
    lt2_buffers[LT2_BUFFER_OWN_STILL].words[at + 3u] = w.w;
}

// the texel's triangle (the last whose first texel is at most t: the table's words are in order), its R and its
// lattice point (i, j); false where the triangle has none
bool lt2_bake_point(uint t, out uint triangle, out uint r, out uint i, out uint j)
{
    uint table_at = table.words[LT2_BAKE_HEADER], triangles = table.words[LT2_BAKE_HEADER + 2u];
    uint lo = 0u, hi = triangles - 1u;
    while (lo < hi)
    {
        uint mid = (lo + hi + 1u) >> 1;
        if ((table.words[table_at + mid] >> 10) <= t)
            lo = mid;
        else
            hi = mid - 1u;
    }
    uint word = table.words[table_at + lo], local = t - (word >> 10);
    triangle = lo;
    r = word & LT2_BAKE_MOST_R;
    i = j = 0u;
    if (r == 0u)
        return false;
    float a2 = float(2u * r + 3u);
    j = uint(max(floor(0.5 * (a2 - sqrt(max(a2 * a2 - 8.0 * float(local), 0.0)))), 0.0));
    while (j > 0u && lt2_bake_index(0u, j, r) > local)
        j--;
    while (j < r && lt2_bake_index(0u, j + 1u, r) <= local)
        j++;
    i = local - lt2_bake_index(0u, j, r);
    return i + j <= r;
}

// ---------- numbers

float lt2_luminance(vec3 c)
{
    return dot(c, vec3(0.2126, 0.7152, 0.0722));
}

uint lt2_bake_next(inout uint h)
{
    h = h * 747796405u + 2891336453u;
    uint w = ((h >> ((h >> 28u) + 4u)) ^ h) * 277803737u;
    return (w >> 22u) ^ w;
}

float lt2_bake_random(inout uint h)
{
    return float(lt2_bake_next(h) >> 8) * (1.0 / 16777216.0);
}

// the texel's s-th point of the R4 sequence (the generalized golden ratio's, phi the root of x^5 = x + 1) from a
// start of the texel's own
vec4 lt2_bake_r4(uint t, float s)
{
    const vec4 alpha = vec4(0.85667488385450930, 0.73388185658578310, 0.62870011112196190, 0.53859326073829130);
    vec4 start = vec4(pcg4d(uvec4(t, 0x52344c54u, 0x42414b45u, 1u)) >> 8) * (1.0 / 16777216.0);
    // (s exact in floats to 2^24; fract of the product's rounding is the sequence's to ~1e-7 a step)
    return fract(start + fract(s * alpha));
}

// ---------- directions

vec3 unfold(vec2 e)
{
    return lt2_unfold(e);
}

void lt2_bake_frame(vec3 n, out vec3 t, out vec3 b)
{
    float s = n.z >= 0.0 ? 1.0 : -1.0, a = -1.0 / (s + n.z), c = n.x * n.y * a;
    t = vec3(1.0 + s * n.x * n.x * a, s * c, -s * n.x);
    b = vec3(c, s + n.y * n.y * a, -n.y);
}

vec3 lt2_bake_cosine(vec3 n, vec2 xi)
{
    vec3 t, b;
    lt2_bake_frame(n, t, b);
    float r = sqrt(xi.x), phi = 2.0 * LT2_BAKE_PI * xi.y;
    return normalize(t * (r * cos(phi)) + b * (r * sin(phi)) + n * sqrt(max(1.0 - xi.x, 0.0)));
}

vec2 lt2_bake_concentric(vec2 xi)
{
    vec2 o = xi * 2.0 - 1.0;
    if (o.x == 0.0 && o.y == 0.0)
        return vec2(0.0);
    float r, theta;
    if (abs(o.x) > abs(o.y))
    {
        r = o.x;
        theta = 0.78539816 * (o.y / o.x);
    }
    else
    {
        r = o.y;
        theta = 1.57079633 - 0.78539816 * (o.x / o.y);
    }
    return r * vec2(cos(theta), sin(theta));
}

// a ray's lift off a surface at p (lt/store_bake.glsl's store_lift, with the position's own float error far out)
float lt2_bake_lift(vec3 p)
{
    return 0.004 + 2.0e-6 * max(max(abs(p.x), abs(p.y)), abs(p.z));
}

// ---------- the hit table's surfaces (lt/e1.frag's, for the bake's rays)

// a ray cone's footprint on a triangle (lt/e1.frag's cone_footprint, which lt/material.glsl reads)
void cone_footprint(vec3 d, float wide, vec3 e1, vec3 e2, vec2 uv[3], out vec2 dx, out vec2 dy)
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

#include "material.glsl"
#include "lt2_lights.glsl"

// (lt/e1.frag's: a transparent material's flag and transmission)
#define LT2_MATERIAL_TRANSPARENT 4u
#define LT2_TRANSMISSION_ALPHA 2u
#define LT2_TRANSMISSION_MODE_SHIFT 24
#define LT2_TRANSMISSION_SCALE 127.0

uint lt2_bake_candidate_material(rayQueryEXT q)
{
    uint mesh = uint(rayQueryGetIntersectionInstanceShaderBindingTableRecordOffsetEXT(q, false)) & (HIT_MESHES - 1u);
    uint record = mesh << 2;
    uint primitive = uint(rayQueryGetIntersectionPrimitiveIndexEXT(q, false)) + table.words[record + 3u];
    uint material_word = table.words[table.words[record + 2u] + (primitive >> 1)];
    return HIT_MATERIALS + (((material_word >> ((primitive & 1u) << 4)) & 0xFFFFu) << 4);
}

// a geometry-1 candidate's alpha map's texel at the footprint of the ray's cone there (lt/e1.frag's candidate_texel)
vec4 lt2_bake_candidate_texel(rayQueryEXT q, vec3 d, vec2 cone, uint at)
{
    uint mesh = uint(rayQueryGetIntersectionInstanceShaderBindingTableRecordOffsetEXT(q, false)) & (HIT_MESHES - 1u);
    uint record = mesh << 2;
    uint primitive = uint(rayQueryGetIntersectionPrimitiveIndexEXT(q, false)) + table.words[record + 3u];
    uint corners = table.words[record] + primitive * 3u, attributes = table.words[record + 1u];
    uint positions = table.words[record + 2u] + ((attributes - table.words[record]) / 3u + 1u) / 2u;
    mat4x3 to_world = rayQueryGetIntersectionObjectToWorldEXT(q, false);
    vec2 uv[3];
    vec3 position[3];
    for (int corner = 0; corner < 3; corner++)
    {
        uint index = table.words[corners + uint(corner)], first = attributes + index * 6u, where = positions + index * 3u;
        uv[corner] = vec2(uintBitsToFloat(table.words[first]), uintBitsToFloat(table.words[first + 1u]));
        position[corner] = to_world * vec4(uintBitsToFloat(table.words[where]), uintBitsToFloat(table.words[where + 1u]),
            uintBitsToFloat(table.words[where + 2u]), 1.0);
    }
    vec2 scale = vec2(uintBitsToFloat(table.words[at + 5u]), uintBitsToFloat(table.words[at + 6u]));
    vec2 b = rayQueryGetIntersectionBarycentricsEXT(q, false);
    vec2 st = (uv[0] + (uv[1] - uv[0]) * b.x + (uv[2] - uv[0]) * b.y) * scale;
    vec2 dx, dy;
    cone_footprint(d, cone.x + cone.y * rayQueryGetIntersectionTEXT(q, false), position[1] - position[0],
        position[2] - position[0], uv, dx, dy);
    uint slot = min(table.words[at + 4u], HIT_TEXTURES - 1u);
    return textureGrad(hit_textures[nonuniformEXT(slot)], st, dx * scale, dy * scale);
}

// a candidate: taken (an opaque one, an alpha-tested one whose map passes), or not and through the light it lets
// through (a transparent one's transmission, linear: lt/e1.frag's candidate_taken). An alpha-tested one's map is read
// at its finest level, where the ray meets it: a ray has no footprint, and the texel's hundreds of samples, each through
// its own point of the map, take the share of it that is open. Read at the cone's footprint (the receiving texel's
// side, a tenth of a unit), the test took a mip in which the holes were gone: the Covenant's alpha grate (a P8 bump map
// 38% open, its mips from 8x8 down solid: the palette's clear entries do not survive the averaging) was a wall, and
// the circuits 9 cm behind it, a third of d20's and a50's lamps, lit nothing (the bake 2 to 4 stops under the
// lightmap, its rare leaks the anchor's dark slashes). The near lamps' visibility read it so already (cone 0:
// lt/lt2_bake_near.comp). A transparent one's transmission is a mean, at the footprint
bool lt2_bake_candidate(rayQueryEXT q, vec3 d, vec2 cone, out vec3 through)
{
    through = vec3(1.0);
    if (rayQueryGetIntersectionGeometryIndexEXT(q, false) != 1)
        return true;
    uint at = lt2_bake_candidate_material(q);
    bool transparent = (table.words[at + 2u] & LT2_MATERIAL_TRANSPARENT) != 0u;
    vec4 texel = !transparent ? lt2_bake_candidate_texel(q, d, vec2(0.0), at) :
        table.words[at + 4u] != 0u ? lt2_bake_candidate_texel(q, d, cone, at) : vec4(1.0);
    if (!transparent)
        return texel.a > uintBitsToFloat(table.words[at + 3u]);
    uint word = table.words[at + 15u];
    vec3 let_through = (word >> LT2_TRANSMISSION_MODE_SHIFT) == LT2_TRANSMISSION_ALPHA ? vec3(1.0 - texel.a) :
        unpackUnorm4x8(word).rgb * (255.0 / LT2_TRANSMISSION_SCALE) * texel.rgb;
    through = pow(max(let_through, vec3(0.0)), vec3(2.2));
    return false;
}

// the light the still world (its structure and still objects) lets through the segment from origin along d for
// t_max: 0 where it is blocked, else the product of the transparent surfaces' transmissions on it
vec3 lt2_bake_visible(vec3 origin, vec3 d, float t_max, vec2 cone)
{
    vec3 through = vec3(1.0);
    rayQueryEXT q;
    LT2_RAY_WALK(q, rayQueryInitializeEXT(q, scene, gl_RayFlagsTerminateOnFirstHitEXT, LT2_BAKE_MASK_TRACED, origin, 0.0,
        d, t_max))
    {
        vec3 let_through;
        if (lt2_bake_candidate(q, d, cone, let_through))
            rayQueryConfirmIntersectionEXT(q);
        else
            through *= let_through;
    }
    if (rayQueryGetIntersectionTypeEXT(q, true) != gl_RayQueryCommittedIntersectionNoneEXT)
        return vec3(0.0);
    return through;
}

// a ray's nearest hit in the still world (alpha-tested), and the light the transparent surfaces short of it let
// through (a second walk of the non-opaque geometry alone, to the hit)
struct Lt2BakeHit
{
    bool hit;
    float t;
    vec3 through;
    Committed c;
    uint instance;
};

Lt2BakeHit lt2_bake_trace(vec3 origin, vec3 d, float t_max, vec2 cone)
{
    Lt2BakeHit hit;
    hit.hit = false;
    hit.t = t_max;
    hit.through = vec3(1.0);
    hit.instance = 0u;
    rayQueryEXT q;
    LT2_RAY_WALK(q, rayQueryInitializeEXT(q, scene, 0u, LT2_BAKE_MASK_TRACED, origin, 0.0, d, t_max))
    {
        vec3 unused;
        if (lt2_bake_candidate(q, d, cone, unused))
            rayQueryConfirmIntersectionEXT(q);
    }
    if (rayQueryGetIntersectionTypeEXT(q, true) != gl_RayQueryCommittedIntersectionNoneEXT)
    {
        hit.hit = true;
        hit.c = hit_committed(q);
        hit.t = hit.c.t;
        hit.instance = uint(rayQueryGetIntersectionInstanceIdEXT(q, true));
    }
    rayQueryEXT again;
    LT2_RAY_WALK(again, rayQueryInitializeEXT(again, scene, gl_RayFlagsCullOpaqueEXT, LT2_BAKE_MASK_TRACED, origin, 0.0,
        d, hit.t))
    {
        vec3 let_through;
        if (!lt2_bake_candidate(again, d, cone, let_through))
            hit.through *= let_through;
    }
    return hit;
}

// ---------- the lamps (the sky's lights: lt2_sky_tag.glsl)

// ---------- the near lamps: each structure triangle's list of the lamps that can light it most
//
// Drawn by power alone, a lamp a texel sits beside was among a sample's candidates only as often as its share of the
// BSP's power (a10's cryo bay: a halogen's few triangles among hundreds of lamps), so a texel's lamps' light came from
// a handful of its 640 samples, and the anchor's ratio drew that noise on the walls as streaks along the lattice's
// cells (a10's bay wall between the halogens, b40's lamp-lit corridors). Half the candidates now come from the texel's
// triangle's own list, each lamp by the most light it can give the triangle (lt2_bake_near_bound), half by power as
// before: every lamp still has a chance, and each candidate's density is the mixture's, so the estimate stays unbiased.

// the near lamps' words' first in the lamps' buffer (past the alias table)
uint lt2_bake_near_at(uint count)
{
    return LT2_BAKE_LAMPS_AT + count * 18u;
}

// a triangle's near lamps' first word, false where it has none (no triangle, or its list empty)
bool lt2_bake_near_list(uint triangle, uint count, out uint at)
{
    at = 0u;
    if (triangle == LT2_BAKE_NO_TRIANGLE || triangle >= table.words[LT2_BAKE_HEADER + 2u])
        return false;
    at = lt2_bake_near_at(count) + triangle * LT2_BAKE_NEAR;
    return (lt2_bake_word(at + LT2_BAKE_NEAR - 1u) >> 16) == 65535u;
}

// lamp k's chance in a triangle's list (0 not in it)
float lt2_bake_near_chance(uint at, uint k)
{
    uint below = 0u;
    for (uint m = 0u; m < LT2_BAKE_NEAR; m++)
    {
        uint word = lt2_bake_word(at + m), upto = word >> 16;
        if ((word & 0xFFFFu) == k)
            return float(upto - below) * (1.0 / 65535.0);
        below = upto;
    }
    return 0.0;
}

// a lamp drawn from a triangle's list by u in [0, 1), and its chance there
uint lt2_bake_near_draw(uint at, float u, out float chance)
{
    uint below = 0u, scaled = min(uint(u * 65535.0), 65534u);
    for (uint m = 0u; m < LT2_BAKE_NEAR; m++)
    {
        uint word = lt2_bake_word(at + m), upto = word >> 16;
        if (scaled < upto)
        {
            chance = float(upto - below) * (1.0 / 65535.0);
            return word & 0xFFFFu;
        }
        below = upto;
    }
    chance = 0.0;
    return LT2_BAKE_NEAR_NONE;
}

// the still lamps' direct light at p (RIS: LT2_BAKE_CANDIDATES drawn half by their power, half from the near lamps of
// triangle (LT2_BAKE_NO_TRIANGLE: all by power), one by its unshadowed light's luminance over its density, one shadow
// ray from origin; unbiased), E / pi; its luminance times its unit direction toward the light into toward, and the
// lamp it took into which (LT2_BAKE_NO_LAMP none)
#define LT2_BAKE_NO_LAMP 0xFFFFFFFFu
vec3 lt2_bake_lamps_near_which(uint triangle, vec3 p, vec3 origin, vec3 n, vec3 flat_n, vec2 cone, inout uint h,
    out vec3 toward, out uint which)
{
    toward = vec3(0.0);
    which = LT2_BAKE_NO_LAMP;
    uint count = lt2_bake_word(0u);
    float total = lt2_bake_float(2u);
    if (count == 0u || !(total > 0.0))
        return vec3(0.0);
    uint alias_at = LT2_BAKE_LAMPS_AT + count * 16u, near_at;
    bool near = lt2_bake_near_list(triangle, count, near_at);
    float sum = 0.0, chosen_target = 0.0;
    vec3 chosen_f = vec3(0.0), chosen_y = vec3(0.0);
    uint chosen_k = LT2_BAKE_NO_LAMP;
    for (int m = 0; m < LT2_BAKE_CANDIDATES; m++)
    {
        uint k;
        float listed = 0.0;
        if (near && lt2_bake_random(h) < 0.5)
            k = lt2_bake_near_draw(near_at, lt2_bake_random(h), listed);
        else
        {
            uint bucket = min(uint(lt2_bake_random(h) * float(count)), count - 1u);
            k = lt2_bake_random(h) < lt2_bake_float(alias_at + 2u * bucket) ? bucket :
                lt2_bake_word(alias_at + 2u * bucket + 1u);
            listed = near ? lt2_bake_near_chance(near_at, k) : 0.0;
        }
        if (k >= count)
            continue;
        float powered = lt2_bake_float(LT2_BAKE_LAMPS_AT + k * 16u + 15u) / total;
        float chance = near ? 0.5 * (powered + listed) : powered;
        vec3 y;
        float density, bound;
        vec3 f = lt2_bake_lamp(k, p, n, flat_n, vec2(lt2_bake_random(h), lt2_bake_random(h)), y, density, bound);
        float target = lt2_luminance(f), q = chance * density;
        // (a candidate's estimate of its lamp's light, target / density, never past the most that lamp can give a
        // point (bound): one past it is the sampler's spike, not light (a point beside a lamp drawn by area, its
        // 1 / d^2), which a texel's mean of hundreds keeps for good as a white speck. The light so is a hair low at
        // worst, never bright)
        float weight = q > 0.0 && target > 0.0 ? min(target / q, bound / chance) : 0.0;
        if (!(weight > 0.0) || isinf(weight))
            continue;
        sum += weight;
        if (lt2_bake_random(h) * sum < weight)
        {
            chosen_target = target;
            chosen_f = f;
            chosen_y = y;
            chosen_k = k;
        }
    }
    if (!(chosen_target > 0.0))
        return vec3(0.0);
    vec3 ray = chosen_y - origin;
    float length_to = length(ray);
    if (!(length_to > 0.0))
        return vec3(0.0);
    vec3 d = ray / length_to;
    vec3 e = chosen_f * (sum / (float(LT2_BAKE_CANDIDATES) * chosen_target)) * lt2_bake_visible(origin, d, length_to,
        cone);
    toward = lt2_luminance(e) * normalize(chosen_y - p);
    which = chosen_k;
    return e;
}

// the same without the lamp it took
vec3 lt2_bake_lamps_near(uint triangle, vec3 p, vec3 origin, vec3 n, vec3 flat_n, vec2 cone, inout uint h,
    out vec3 toward)
{
    uint which;
    return lt2_bake_lamps_near_which(triangle, p, origin, n, flat_n, cone, h, toward, which);
}

// the same with every candidate drawn by power (a point of no texels' triangle: a hit's, the reference's)
vec3 lt2_bake_lamps_which(vec3 p, vec3 origin, vec3 n, vec3 flat_n, vec2 cone, inout uint h, out vec3 toward,
    out uint which)
{
    return lt2_bake_lamps_near_which(LT2_BAKE_NO_TRIANGLE, p, origin, n, flat_n, cone, h, toward, which);
}

vec3 lt2_bake_lamps(vec3 p, vec3 origin, vec3 n, vec3 flat_n, vec2 cone, inout uint h, out vec3 toward)
{
    uint which;
    return lt2_bake_lamps_near_which(LT2_BAKE_NO_TRIANGLE, p, origin, n, flat_n, cone, h, toward, which);
}

// (lane F's lt/lt2_direct.glsl: a sun whose disk is narrower than this is traced along its axis; a sun as wide as the
// dome is no sun of its)
#define LT2_BAKE_SUN_SHARP_COS 0.99939083
#define LT2_BAKE_SUN_DOME_DIAMETER 3.2

// the suns' visibility from origin, one ray a sun: the share of light the still world lets through along its axis (a
// sharp sun) or a point of its disk (lt2_sun_direction), 0 below the surface. Below by the normal n the suns are
// judged by: at a texel the triangle's interpolated normal, lane F's rule (lt/lt2_direct.glsl's lt2_suns_shine: none
// where the whole disk is below n's horizon, a ray only where it is above it), so that the bake's sun and lane F's
// traced sun, which the anchor holds in a ratio, answer one question (with the flat normal the bake left a facet
// facing away from a high sun dark while lane F lit it by its vertex normals, and the ratio lit b40's overhangs under a
// 69 degree moon 6 stops over the lightmap); at a hit of the bake's or the reference's rays, the surface's flat normal.
// A ray that leaves below the plane of the texel's triangle (face, its flat normal) starts lifted onto the smooth
// surface (origin + lift), lane F's rule (lt/lt2_direct.glsl's lt2_receiver_lift); the others from origin (a hit's lift
// none)
// one sun's (s) visibility from origin, a point of its disk (xi) or its axis
float lt2_bake_sun_seen(int s, vec3 origin, vec3 lift, vec3 face, vec3 n, vec2 cone, vec2 xi)
{
    Lt2Light sun = lt2_sun(s);
    if (!(lt2_luminance(sun.colour.rgb) > 0.0) || sun.extent.x > LT2_BAKE_SUN_DOME_DIAMETER)
        return 0.0;
    float half_cos = cos(0.5 * max(sun.extent.x, 0.0)), half_sin = sqrt(max(1.0 - half_cos * half_cos, 0.0));
    vec3 d = half_cos >= LT2_BAKE_SUN_SHARP_COS ? normalize(sun.axis.xyz) : lt2_sun_direction(s, xi);
    if (!(dot(n, normalize(sun.axis.xyz)) > -half_sin && dot(n, d) > 0.0))
        return 0.0;
    return dot(lt2_bake_visible(origin + (dot(face, d) < 0.0 ? lift : vec3(0.0)), d, lt2_sun_reach(sun), cone),
        vec3(1.0 / 3.0));
}

vec4 lt2_bake_suns_seen(vec3 origin, vec3 lift, vec3 face, vec3 n, vec2 cone, inout uint h)
{
    vec4 seen = vec4(0.0);
    int suns = min(lt2_sun_count(), LT2_BAKE_SUNS_HELD);
    for (int s = 0; s < suns; s++)
    {
        vec2 xi = vec2(lt2_bake_random(h), lt2_bake_random(h));
        seen[s] = lt2_bake_sun_seen(s, origin, lift, face, n, cone, xi);
    }
    return seen;
}

// whether the level's own structure (the lattice's mesh, the BSP: never another instance, not a placement or an object,
// which a script may move or take away) leaves the segment from origin along d for t_max open, its opaque triangles
// alone (an alpha-tested or transparent one may be open to a ray at another footprint, lane F's). The hardware's opaque
// walk of the structure's instances first; only where it ends on a placement's triangle, a walk of every triangle a
// candidate, the BSP's opaque ones taken
bool lt2_bake_bsp_open(vec3 origin, vec3 d, float t_max)
{
    uint bsp = table.words[LT2_BAKE_HEADER + 1u];
    rayQueryEXT q;
    LT2_RAY_WALK(q, rayQueryInitializeEXT(q, scene, gl_RayFlagsTerminateOnFirstHitEXT | gl_RayFlagsCullNoOpaqueEXT,
        RT_MASK_STRUCTURE, origin, 0.0, d, t_max))
    {
    }
    if (rayQueryGetIntersectionTypeEXT(q, true) == gl_RayQueryCommittedIntersectionNoneEXT)
        return true;
    if ((uint(rayQueryGetIntersectionInstanceShaderBindingTableRecordOffsetEXT(q, true)) & (HIT_MESHES - 1u)) == bsp)
        return false;
    LT2_RAY_WALK(q, rayQueryInitializeEXT(q, scene, gl_RayFlagsTerminateOnFirstHitEXT | gl_RayFlagsNoOpaqueEXT,
        RT_MASK_STRUCTURE, origin, 0.0, d, t_max))
    {
        if (rayQueryGetIntersectionGeometryIndexEXT(q, false) != 1 &&
            (uint(rayQueryGetIntersectionInstanceShaderBindingTableRecordOffsetEXT(q, false)) & (HIT_MESHES - 1u)) == bsp)
            rayQueryConfirmIntersectionEXT(q);
    }
    return rayQueryGetIntersectionTypeEXT(q, true) == gl_RayQueryCommittedIntersectionNoneEXT;
}

// the same at a texel's sample, and its suns seen (bits: lt/lt2_still.glsl's word 24): a sun's bit where the level's
// own structure leaves its ray toward a point of its disk open (lt2_bake_bsp_open: no object, placement, alpha test or
// transparent surface taken as blocking it, so that nothing a level does at run time, a door opened, a placement taken
// away, uncovers what the bits say is hidden), whatever the texel's normal (a ray below the surface meets the surface
// itself, as lane F's would, from the start it lifts as lane F does). The first LT2_BAKE_SUNS_HELD suns' where their
// visibility is above 0 (the still world blocks more than the structure alone), else a ray each more; the rest's (to
// LT2_BAKE_SUNS_SEEN) a ray each. Their disk's points from a hash of their own (more_h), so that h's draws, and with
// them the rest of the sample, are as they were
vec4 lt2_bake_suns_seen_bits(vec3 origin, vec3 lift, vec3 face, vec3 n, vec2 cone, inout uint h, uint more_h,
    out uint bits)
{
    vec4 seen = lt2_bake_suns_seen(origin, lift, face, n, cone, h);
    bits = 0u;
    int suns = min(lt2_sun_count(), LT2_BAKE_SUNS_SEEN);
    for (int s = 0; s < suns; s++)
    {
        vec2 xi = vec2(lt2_bake_random(more_h), lt2_bake_random(more_h));
        if (s < LT2_BAKE_SUNS_HELD && seen[s] > 0.0)
        {
            bits |= 1u << uint(s);
            continue;
        }
        Lt2Light sun = lt2_sun(s);
        if (!(lt2_luminance(sun.colour.rgb) > 0.0) || sun.extent.x > LT2_BAKE_SUN_DOME_DIAMETER)
            continue;
        float half_cos = cos(0.5 * max(sun.extent.x, 0.0));
        vec3 d = half_cos >= LT2_BAKE_SUN_SHARP_COS ? normalize(sun.axis.xyz) : lt2_sun_direction(s, xi);
        if (lt2_bake_bsp_open(origin + (dot(face, d) < 0.0 ? lift : vec3(0.0)), d, lt2_sun_reach(sun)))
            bits |= 1u << uint(s);
    }
    return seen;
}

#endif
