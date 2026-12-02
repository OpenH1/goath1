// The still world's light store ("the live bake", ~/dev/rt2-live-bake-design.md; xgpu_vulkan_rt.c's
// xgpu_vulkan_rt_store, xgpu_vulkan_lt_indirect.c's indirect_store_frame): the static light on the level's structure
// (its BSP's render mesh), lit by the pass's own tracer as the map loads and refined a little every frame, stored on
// the structure's own triangles. Never Bungie's lightmap texels: only its layout's geometry is read (which triangles
// its makers lit, and how finely: each one's lightmap texel's side).
//
// Where the light lives: each triangle of the structure a lattice of R + 1 points a side (R its subdivisions, its
// longest side over a scale of its lightmap texel's side: xgpu_vulkan_rt.c's xgpu_vulkan_rt_store), its points at
// barycentrics (i / R, j / R), i + j <= R, its corners and edges among them (mesh colours, Yuksel et al. 2010), so the two
// triangles of an edge hold points at the same places
// and the light read across it is continuous to the texels' own error. A point (a texel) holds the mean of its samples
// over its hat function's support (the sub-triangles about it within its triangle, each sample's place drawn with the
// hat's own density): the light reconstructed by linear interpolation over a sub-triangle (store_read) is then the
// texels' basis's own, and no sample sits on the very line where a wall meets the floor.
//
// What a texel holds: the static light's irradiance over pi (the pass's units) at its surface, for the triangle's
// interpolated normal (what a traced hit's normal is: lt/indirect.glsl's trace), the same light the radiance cache's
// static layers hold (lt/indirect_cache.glsl: the level's light sources, the suns and fills, the narrow suns, the
// sky's dome and every bounce of them), the still world's alone: its rays stop at the structure and the scenery that
// never moves (RT_MASK_STRUCTURE), never at an object that may move, and no dynamic light is in it. Kept as sums:
// the light's (r, g, b), the samples' count, the sum of the luminance's squares (the texel's variance), and the
// samples whose gather ray met a back face of the structure (a point outside the level's sealed space: inside a wall).
// And its direct layer: the level's light sources' direct light alone (lt/di.glsl's kind 0, the pixels' level
// reservoirs' light; not the suns, whose rays the pixels keep), its irradiance over pi at the interpolated normal and
// its dominant direction, the sum of each sample's light's luminance times its unit direction toward the light (a
// directional lightmap's: store_direct reads it back exact at the interpolated normal, and for one light at any
// normal). And its gather layer: the light its gather rays bring alone (lt/store_bake.glsl's: the still world's light
// at their hits and the sky's where they leave, the sky's by the cosine rays' share of it, lt/sky.glsl's
// sky_cosine_share: the pixel's own sky sample takes the rest), the pixels' bounce (indirect) light from the still
// world (store_indirect): its irradiance over pi at the interpolated normal and its first moment (the sum of each
// sample's luminance times its unit direction: the radiance's SH L1 part, for a bump's tilt). Six vec4s a texel, the
// live texels first, then the kept half (the workbench's checkpoint: STORE_KEEP, STORE_PUT): 0 the light's sums and
// the count, 1 the luminance's squares and the back faces, 2 the direct layer's sums, 3 its direction's, 4 the gather
// layer's sums and its own count, 5 its moment's. The gather layer starts again half way through the map's load
// (STORE_GATHER_CLEAR, xgpu_vulkan_lt_indirect.c's indirect_store_frame): a sample's gather reads the store's light at
// its hit, which the first samples took while the store was still empty and filling (a progressive estimate's
// start-up bias: every bounce but the sky's read low); the layer keeps the samples taken from a store of at least
// half its load's samples, the samples before them dropped as the doubling scheme's burn-in.
//
// Its header in the hit table's record of mesh 0 (no mesh has id 0: xgpu_vulkan_rt_mesh_indexed): the triangles'
// table's word (0: no store), the structure's mesh, its triangle count, its texels. The table a word a triangle:
// its first texel << 10 | R (0: none, a triangle with no lightmap layout: never held).
//
// A sample (store_main, STORE_REFINE: one a texel a draw's texel, the texels in turn): its place in the hat's support,
// moved off the flat triangle onto the surface its vertex normals describe (Hanika 2021, "Hacking the shadow
// terminator", Ray Tracing Gems II ch. 4: rays from a coarse smooth-shaded mesh's flat triangles shadow themselves);
// its direct light, one shadow ray for every static light (lt/indirect.glsl's hit_layers, HIT_STATIC and HIT_NARROW,
// the cache's own next-event estimator), and one cosine ray whose hit gives back its albedo times the store's light
// there (the cache's static layers where the store holds none: the scenery, a triangle not yet sampled), the sky's
// where it leaves the scene: a bounce a sample, every bounce as the store converges, the progressive way the cache
// gathers its own. A hit's emission is not added: the level's emitters are the direct light's (the cache's rule).

#define STORE_HEADER 0u
#define STORE_TEXEL_WORDS 24u
#define STORE_TEXEL_QUADS 6u
// the most subdivisions a triangle's side takes (its table word's low 10 bits)
#define STORE_MOST_R 1023u
// the store's draws' width (xgpu_vulkan_lt_indirect.c's INDIRECT_STORE_SIDE)
#define STORE_SIDE 1024u
// the modes of a store draw (pass.indirect[3].w; xgpu_vulkan_lt_indirect.c's INDIRECT_STORE_*)
#define STORE_REFINE 0u
#define STORE_CLEAR 1u
#define STORE_KEEP 2u
#define STORE_PUT 3u
#define STORE_GATHER_CLEAR 4u

// (the store's words only in the kernels that read it, STORE_TAG, and the direct light's store kernels,
// STORE_DIRECT: with it off, the others are as before it)
#if defined(STORE_TAG) || defined(STORE_DIRECT)
#if defined(LT_PART_STORE) || defined(STORE_REACH_BUILD)
layout(set = 4, binding = 7, std430) restrict buffer LightStore
#else
layout(set = 4, binding = 7, std430) restrict readonly buffer LightStore
#endif
{
    vec4 texels[];
} store;

// a lattice point's index in its triangle's texels (row j's first: j (2R + 3 - j) / 2)
uint store_index(uint i, uint j, uint r)
{
    return j * (2u * r + 3u - j) / 2u + i;
}

// a texel's light (its mean) where it is known and on the level's open side: its samples are some, and at most half
// of them met a back face (a point whose hemisphere is mostly inside the sealed structure is inside it)
bool store_texel(uint at, out vec3 e)
{
    vec4 a = store.texels[STORE_TEXEL_QUADS * at], b = store.texels[STORE_TEXEL_QUADS * at + 1u];
    e = a.w > 0.0 ? a.rgb / a.w : vec3(0.0);
    return a.w > 0.0 && 2.0 * b.y <= a.w;
}

// the three texels about barycentrics bary on a triangle of table word word (its first texel << 10 | R), and their
// linear weights (the sub-triangle's barycentrics: the texels' hat basis); false where the triangle has none
bool store_corners(uint word, vec2 bary, out uint at[3], out vec3 w)
{
    uint r = word & STORE_MOST_R, first = word >> 10;
    at[0] = at[1] = at[2] = 0u;
    w = vec3(0.0);
    if (r == 0u)
        return false;
    vec2 x = bary * float(r);
    ivec2 base = clamp(ivec2(floor(x)), ivec2(0), ivec2(int(r) - 1));
    // (a point past the lattice's last row of sub-triangles, by rounding, in its lower one)
    if (base.x + base.y > int(r) - 1)
        base.x = int(r) - 1 - base.y;
    vec2 f = x - vec2(base);
    bool upper = f.x + f.y > 1.0 && base.x + base.y <= int(r) - 2;
    ivec2 corner[3];
    if (upper)
    {
        corner[0] = base + ivec2(1, 1);
        corner[1] = base + ivec2(1, 0);
        corner[2] = base + ivec2(0, 1);
        w = vec3(f.x + f.y - 1.0, 1.0 - f.y, 1.0 - f.x);
    }
    else
    {
        corner[0] = base;
        corner[1] = base + ivec2(1, 0);
        corner[2] = base + ivec2(0, 1);
        w = vec3(1.0 - f.x - f.y, f.x, f.y);
    }
    w = max(w, vec3(0.0));
    for (int k = 0; k < 3; k++)
        at[k] = first + store_index(uint(corner[k].x), uint(corner[k].y), r);
    return true;
}

// the store's direct layer (the level's light sources' direct light) at barycentrics bary of the structure's triangle
// triangle, for a receiver of interpolated normal n and shaded (bump-mapped) normal shaded: its irradiance over pi E at
// the interpolated normal and its dominant direction D, interpolated over the known texels (store_texel's rule) and
// renormalized, then E dot(shaded, D) / dot(n, D), the directional lightmap's reconstruction ("dominant direction"):
// exact at n itself, and for a single light (D its direction) at every shaded normal, since each of its samples'
// light is its irradiance's cosine at the normal it was taken for. dot(n, D) > 0 wherever the layer holds light: D is a
// positive sum of directions each with a positive cosine to the normal its texel was lit for (the structure's
// interpolated normal, n here). False where the store holds none of the triangle
bool store_direct(uint triangle, vec2 bary, vec3 n, vec3 shaded, out vec3 e)
{
    e = vec3(0.0);
    uint table_at = table.words[STORE_HEADER];
    if (table_at == 0u || triangle >= table.words[STORE_HEADER + 2u])
        return false;
    uint at[3];
    vec3 w;
    if (!store_corners(table.words[table_at + triangle], bary, at, w))
        return false;
    vec3 sum = vec3(0.0), direction = vec3(0.0);
    float weights = 0.0;
    for (int k = 0; k < 3; k++)
    {
        vec3 unused;
        if (w[k] > 0.0 && store_texel(at[k], unused))
        {
            float count = store.texels[STORE_TEXEL_QUADS * at[k]].w;
            sum += w[k] * store.texels[STORE_TEXEL_QUADS * at[k] + 2u].rgb / count;
            direction += w[k] * store.texels[STORE_TEXEL_QUADS * at[k] + 3u].xyz / count;
            weights += w[k];
        }
    }
    if (!(weights > 0.0))
        return false;
    float facing = dot(n, direction);
    e = facing > 0.0 ? sum / weights * (max(dot(shaded, direction), 0.0) / facing) : vec3(0.0);
    return true;
}

// a structure pixel's triangle of the store, its barycentrics there and its interpolated normal (the one its texels
// were lit for), from its inputs' words (words.w 0: the pre-pass's receiver of the structure); false where the store
// holds none of it. One ray along the eye's ray over the segment about the pixel's distance (lt/indirect.glsl's
// reflection_strength's segment, its tolerance either side), the structure alone (RT_MASK_STRUCTURE), its front (the
// side the store's texels are of: the interpolated normal toward the eye, as lt/indirect.glsl's trace has it). The
// pre-pass gives no triangle of the BSP: Halo draws the structure from each frame's list of visible surfaces in a
// dynamic index buffer (structure_render.c's structure_render_build_dynamic_triangles), so gl_PrimitiveID indexes
// that list; hence the ray
#if defined(STORE_DIRECT) || defined(STORE_BOUNCE)
bool store_pixel(ivec2 pixel, uvec4 words, out uint triangle, out vec2 bary, out vec3 normal)
{
    triangle = 0u;
    bary = vec2(0.0);
    normal = vec3(0.0);
    uint store_mesh = table.words[STORE_HEADER + 1u];
    if (words.w != 0u || table.words[STORE_HEADER] == 0u || store_mesh == 0u)
        return false;
    vec3 eye = pass.camera[0].xyz, d = pixel_ray(pixel, words.w);
    float distance = uintBitsToFloat(words.z), tolerance = 0.02 * distance + 0.02;
    float start = max(distance - tolerance, 0.0);
    rayQueryEXT q;
    RAY_WALK(q, rayQueryInitializeEXT(q, scene, 0u, RT_MASK_STRUCTURE, eye + d * start, 0.0, d,
        distance + tolerance - start))
        if (alpha_passes(q, d, vec2(pixel_angle() * start, pixel_angle())))
            rayQueryConfirmIntersectionEXT(q);
    if (rayQueryGetIntersectionTypeEXT(q, true) == gl_RayQueryCommittedIntersectionNoneEXT)
        return false;
    uint mesh = uint(rayQueryGetIntersectionInstanceShaderBindingTableRecordOffsetEXT(q, true)) & (HIT_MESHES - 1u);
    if (mesh != store_mesh)
        return false;
    uint record = mesh << 2, attributes = table.words[record + 1u];
    triangle = uint(rayQueryGetIntersectionPrimitiveIndexEXT(q, true)) +
        (rayQueryGetIntersectionGeometryIndexEXT(q, true) == 1 ? table.words[record + 3u] : 0u);
    bary = rayQueryGetIntersectionBarycentricsEXT(q, true);
    vec3 w = vec3(1.0 - bary.x - bary.y, bary.x, bary.y);
    for (int corner = 0; corner < 3; corner++)
        normal += w[corner] * unfold(unpackSnorm2x16(table.words[attributes +
            table.words[table.words[record] + triangle * 3u + uint(corner)] * 6u + 2u]));
    // (the structure's instance is at the world's own place, xgpu_vulkan_rt.c's rt_store_structure: its normals the
    // world's)
    if (!(dot(normal, d) < 0.0))
        return false;
    normal = normalize(normal);
    return true;
}
#endif

#ifdef STORE_BOUNCE
// the store's gather layer (the still world's bounce light) at barycentrics bary of the structure's triangle
// triangle, for a receiver of interpolated normal n and shaded (bump-mapped) normal s: its irradiance over pi e at n
// and its first moment m (the samples' luminance times their direction, their mean), interpolated over the known
// texels (store_texel's rule) and renormalized; then the radiance's SH L1 fit to them, L(w) = L0 + l.w over n's
// hemisphere. A cosine sample's estimators are e = L0 + 2/3 l.n and, across n, m_t = l_t / 4 (the integral of
// w_x^2 cos over the hemisphere is pi / 4), so the irradiance over pi at s (the integral of L s.w over the
// hemisphere, over pi; that of w_x^2 is 2 pi / 3) is e (s.n) + 2/3 l_t.s = e (s.n) + 8/3 m_t.s: exact to first order
// in the bump's tilt, never negative (light is not). The moment is the luminance's, the colour e's. Not the direct
// layer's dominant direction (exact for one lamp): a bounce is light from all about the point, the case L1 fits.
// False where the store holds none of the triangle
bool store_indirect(uint triangle, vec2 bary, vec3 n, vec3 s, out vec3 e)
{
    e = vec3(0.0);
    uint table_at = table.words[STORE_HEADER];
    if (table_at == 0u || triangle >= table.words[STORE_HEADER + 2u])
        return false;
    uint at[3];
    vec3 w;
    if (!store_corners(table.words[table_at + triangle], bary, at, w))
        return false;
    vec3 sum = vec3(0.0), moment = vec3(0.0);
    float weights = 0.0;
    for (int k = 0; k < 3; k++)
    {
        vec3 unused;
        if (w[k] > 0.0 && store_texel(at[k], unused))
        {
            vec4 gathered = store.texels[STORE_TEXEL_QUADS * at[k] + 4u];
            if (!(gathered.w > 0.0))
                continue;
            sum += w[k] * gathered.rgb / gathered.w;
            moment += w[k] * store.texels[STORE_TEXEL_QUADS * at[k] + 5u].xyz / gathered.w;
            weights += w[k];
        }
    }
    if (!(weights > 0.0))
        return false;
    sum /= weights;
    moment /= weights;
    float lum = luminance_of(sum);
    vec3 across = moment - dot(moment, n) * n;
    e = lum > 0.0 ? sum * max(dot(s, n) + (8.0 / 3.0) * dot(s, across) / lum, 0.0) : vec3(0.0);
    return true;
}
#endif
#endif

// ---------- the objects' reach (the difference terms' cull: lt/di.glsl's di_store_blocked, lt/indirect.glsl's
// store_bounce)
//
// The store's pixels trace one ray through the objects alone each (the difference terms: what an object takes from,
// or adds to, the still world's light the store holds). Where that ray meets no object and passes through none, its
// sample is 0 and nothing more is traced; so where it provably cannot meet one, it is not traced: the same result as
// tracing it, not an estimate of it. The proof is a bound per screen tile and direction. Each instance a ray through
// the objects can meet (its ray mask in RT_MASK_OBJECTS) lies inside a sphere (xgpu_vulkan_rt.c's
// xgpu_vulkan_rt_occluders: its mesh's bounding sphere by its transform, a large mesh's clusters' spheres, a skinned
// one's from its nodes' spheres as it is posed), and each REACH_TILE square of pixels inside a sphere about its points.
// For a ray from a point o of the tile's sphere (centre t, radius tau) along d that meets a point y of an object's
// sphere (centre c, radius r): y - o = (c - t) + delta, |delta| <= r + tau, so the angle between d and c - t is at most
// asin((r + tau) / |c - t|), and |y - o| is at least |c - t| - r - tau. The directions are the cube's faces in
// REACH_CELLS x REACH_CELLS cells each (gnomonic: a cell is bounded by great circles, so it lies in the cap about its
// centre's direction through its farthest corner); a cell holds the least such distance of every object whose cone
// meets the cell's cap (REACH_FAR: no object that way). A ray from the tile's sphere whose cell's distance is past its
// t_max meets no object: it is not traced. The light's own reach needs no list: the ray's t_max (the segment to its
// light point, or the bounce's reach) is its reach. Built each frame before the store's pixels read it (lt/di.glsl's
// STORE_REACH_BUILD draws, xgpu_vulkan_lt.c's lt_reach_build), in the store's buffer past its texels and their kept
// half: a header (the frame's stamp, the tiles across and down), each tile's sphere (w < 0: no point), then each
// tile's faces' cells (a vec4 four cells). A pixel whose header is another frame's, or whose ray starts outside its
// tile's sphere, traces as before
#if defined(STORE_DIRECT) || defined(STORE_BOUNCE)
#define REACH_TILE 16
#define REACH_CELLS 4
#define REACH_TILES_MOST 32768u
#define REACH_FAR 3.0e38

// the reach's first vec4 in the store's buffer (past its texels and their kept half)
uint reach_at()
{
    return STORE_TEXEL_QUADS * table.words[STORE_HEADER + 3u] * 2u;
}

// a direction's face (0 +x, 1 -x, 2 +y, 3 -y, 4 +z, 5 -z) and its cell there
int reach_cell(vec3 d, out int face)
{
    vec3 a = abs(d);
    int axis = a.x >= a.y && a.x >= a.z ? 0 : a.y >= a.z ? 1 : 2;
    face = 2 * axis + (d[axis] < 0.0 ? 1 : 0);
    vec2 uv = (axis == 0 ? d.yz : axis == 1 ? d.xz : d.xy) / a[axis];
    ivec2 cell = clamp(ivec2(floor((uv + 1.0) * (0.5 * float(REACH_CELLS)))), ivec2(0), ivec2(REACH_CELLS - 1));
    return cell.y * REACH_CELLS + cell.x;
}

// whether a ray through the objects alone from o along d (unit) as far as t_max may meet one (false: provably none),
// at a pixel the store lights
bool reach_may_meet(ivec2 pixel, vec3 o, vec3 d, float t_max)
{
    if (table.words[STORE_HEADER] == 0u)
        return true;
    uint at = reach_at();
    vec4 head = store.texels[at];
    ivec2 tiles = ivec2(head.yz);
    ivec2 tile = (pixel - pass.corners.xy) / REACH_TILE;
    if (floatBitsToUint(head.x) != floatBitsToUint(pass.history.y) || any(lessThan(tile, ivec2(0))) ||
        any(greaterThanEqual(tile, tiles)))
        return true;
    uint index = uint(tile.y * tiles.x + tile.x);
    vec4 sphere = store.texels[at + 1u + index];
    if (!(sphere.w >= 0.0) || distance(o, sphere.xyz) > sphere.w)
        return true;
    int face, cell = reach_cell(d, face);
    float least = store.texels[at + 1u + REACH_TILES_MOST + (index * 6u + uint(face)) * uint(REACH_CELLS) +
        uint(cell / 4)][cell % 4];
    return t_max >= least;
}
#endif

#ifdef STORE_REACH_BUILD
// the reach's draws (pass.control.y 1: the tiles' spheres, a fragment a tile; 2: the cells, a fragment a tile's face,
// x the tile's x * 6 + the face; pass.control.z the occluders' word in the hit table: their count, then each sphere's
// centre and radius as floats). A tile's points are its structure pixels' (the store's pixels are of those), its
// sphere their box's, a little wider (a ray starts off its surface by ray_lift; one that starts outside it anyway
// traces)
void reach_build(ivec2 fragment)
{
    uint at = reach_at();
    ivec2 size = pass.corners.zw - pass.corners.xy;
    ivec2 tiles = (size + REACH_TILE - 1) / REACH_TILE;
    if (table.words[STORE_HEADER] == 0u || tiles.x * tiles.y > int(REACH_TILES_MOST))
        return;
    if (pass.control.y == 1)
    {
        if (any(greaterThanEqual(fragment, tiles)))
            return;
        if (fragment == ivec2(0))
            store.texels[at] = vec4(pass.history.y, float(tiles.x), float(tiles.y), 0.0);
        vec3 low = vec3(REACH_FAR), high = vec3(-REACH_FAR);
        float most = 0.0;
        ivec2 base = pass.corners.xy + fragment * REACH_TILE;
        for (int y = 0; y < REACH_TILE; y++)
        {
            for (int x = 0; x < REACH_TILE; x++)
            {
                ivec2 pixel = base + ivec2(x, y);
                if (any(greaterThanEqual(pixel, pass.corners.zw)))
                    continue;
                uvec4 words = texelFetch(inputs, pixel, 0);
                if ((words.y & INPUT_PRESENT) == 0u || words.w != 0u)
                    continue;
                vec3 p = pixel_point(pixel, words);
                low = min(low, p);
                high = max(high, p);
                most = max(most, uintBitsToFloat(words.z));
            }
        }
        uint index = uint(fragment.y * tiles.x + fragment.x);
        store.texels[at + 1u + index] = all(lessThanEqual(low, high)) ?
            vec4(0.5 * (low + high), 0.5 * distance(low, high) + 0.01 + 0.002 * most) : vec4(0.0, 0.0, 0.0, -1.0);
        return;
    }
    ivec2 tile = ivec2(fragment.x / 6, fragment.y);
    int face = fragment.x - 6 * tile.x;
    if (any(greaterThanEqual(tile, tiles)))
        return;
    uint index = uint(tile.y * tiles.x + tile.x);
    vec4 sphere = store.texels[at + 1u + index];
    float least[REACH_CELLS * REACH_CELLS];
    for (int c = 0; c < REACH_CELLS * REACH_CELLS; c++)
        least[c] = REACH_FAR;
    if (sphere.w >= 0.0)
    {
        // the face's axis and its two others (reach_cell's order); each cell's centre's direction and the cosine and
        // sine of its cap's radius (to its farthest corner), a little wider for rounding
        int axis = face / 2;
        vec3 e = vec3(0.0), u = vec3(0.0), v = vec3(0.0);
        e[axis] = (face & 1) != 0 ? -1.0 : 1.0;
        u[axis == 0 ? 1 : 0] = 1.0;
        v[axis == 2 ? 1 : 2] = 1.0;
        vec3 centres[REACH_CELLS * REACH_CELLS];
        vec2 caps[REACH_CELLS * REACH_CELLS];
        const float step = 2.0 / float(REACH_CELLS);
        for (int c = 0; c < REACH_CELLS * REACH_CELLS; c++)
        {
            vec2 lo = vec2(-1.0) + step * vec2(c % REACH_CELLS, c / REACH_CELLS), mid = lo + 0.5 * step;
            vec3 m = normalize(e + u * mid.x + v * mid.y);
            float least_cos = 1.0;
            for (int k = 0; k < 4; k++)
            {
                vec2 corner = lo + step * vec2(k & 1, k >> 1);
                least_cos = min(least_cos, dot(m, normalize(e + u * corner.x + v * corner.y)));
            }
            least_cos = clamp(least_cos - 1.0e-3, -1.0, 1.0);
            centres[c] = m;
            caps[c] = vec2(least_cos, sqrt(max(1.0 - least_cos * least_cos, 0.0)));
        }
        // (the whole face within the cap about its axis: 54.74 degrees, cos 1 / sqrt(3), a little wider)
        const float face_cos = 0.5767, face_sin = 0.8170;
        uint list = uint(pass.control.z), count = list != 0u ? table.words[list] : 0u;
        for (uint i = 0u; i < count; i++)
        {
            uint w = list + 1u + 4u * i;
            vec4 o = uintBitsToFloat(uvec4(table.words[w], table.words[w + 1u], table.words[w + 2u],
                table.words[w + 3u]));
            vec3 to = o.xyz - sphere.xyz;
            float far = length(to), reach = (o.w + sphere.w) * 1.001 + 1.0e-3;
            if (!(far > reach))
            {
                // (the tile's sphere and the object's meet: every direction, from the start)
                for (int c = 0; c < REACH_CELLS * REACH_CELLS; c++)
                    least[c] = 0.0;
                continue;
            }
            vec3 a = to / far;
            float s = reach / far, cs = sqrt(max(1.0 - s * s, 0.0)), near = far - reach;
            // (the cone meets the face's cap: the angle from a to its axis at most alpha + the cap's)
            if (dot(a, e) < cs * face_cos - s * face_sin - 1.0e-3)
                continue;
            for (int c = 0; c < REACH_CELLS * REACH_CELLS; c++)
            {
                if (dot(a, centres[c]) >= cs * caps[c].x - s * caps[c].y - 1.0e-3)
                    least[c] = min(least[c], near);
            }
        }
    }
    uint first = at + 1u + REACH_TILES_MOST + (index * 6u + uint(face)) * uint(REACH_CELLS);
    for (int q = 0; q < REACH_CELLS; q++)
        store.texels[first + uint(q)] = vec4(least[4 * q], least[4 * q + 1], least[4 * q + 2], least[4 * q + 3]);
}
#endif

#ifdef STORE_TAG

// the store's light at a traced hit (its irradiance over pi from the static light): the texels of the hit's
// sub-triangle interpolated by its barycentrics, the known ones (store_texel) renormalized; false where the hit is
// none of the store's (another mesh, the structure's back, a triangle with no texels) or none of them is known
bool store_read(Hit hit, out vec3 e)
{
    e = vec3(0.0);
    uint table_at = table.words[STORE_HEADER];
    if (hit.stored < 0 || table_at == 0u)
        return false;
    uint at[3];
    vec3 w;
    if (!store_corners(table.words[table_at + uint(hit.stored)], hit.bary, at, w))
        return false;
    vec3 sum = vec3(0.0);
    float weights = 0.0;
    for (int k = 0; k < 3; k++)
    {
        vec3 t;
        if (w[k] > 0.0 && store_texel(at[k], t))
        {
            sum += w[k] * t;
            weights += w[k];
        }
    }
    if (!(weights > 0.0))
        return false;
    e = sum / weights;
    return true;
}
#endif
