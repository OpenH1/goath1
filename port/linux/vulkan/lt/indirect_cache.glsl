// The radiance cache (v2; ~/dev/rt2-unified-design.md section 2B, plan step 4; xgpu_vulkan_lt_indirect.c): the one
// source of the indirect light (the light from everything but the lights themselves) at every traced hit: the
// bounce's hits, the reflections' hits, the first-person weapon's (its bounce), the light grid's (the transparents).
//
// Storage: a hash table of entries in a storage buffer (set 4, binding 2: xgpu_vulkan_rt.c's
// xgpu_vulkan_rt_radiance_cache), CACHE_BUCKETS buckets of CACHE_BUCKET entries. An entry is a cell of the world and a
// face: the cell a cube of side 2^level (world units) at its place, the face the axis its surfaces' geometric normal
// leans toward most, with its sign (so the two sides of a wall never share an entry: no light through it). Its level
// follows its distance from the eye (cache_level): CACHE_PATHS update paths a frame cover the whole sphere about the
// eye (the cells behind it too), so a cell subtends 4 pi / CACHE_PATHS steradians, never finer than the rays' own lift
// off a surface (ray_lift: below it two points are one). A cell's side then never depends on the screen's resolution.
//
// What an entry holds: the radiance arriving at its surfaces from the scene, as its first moments over the sphere of
// directions (SH L1: m0 = integral of L, m1 = integral of L w), per colour channel, in two layers: the static (the
// level's own light: the suns, the sky's dome, the level's light sources) and the dynamic (the dynamic lights, the
// flashlight, the objects' lamps). A surface of normal n there has the irradiance (over pi, the pass's units)
// E(n) / pi = m0 / (4 pi) + m1 . n / (2 pi) (the clamped cosine's SH L1 projection, Ramamoorthi and Hanrahan 2001), never
// less than 0 (light is never negative): evaluated with each hit's own normal, so a floor and a wall in one cell, or a
// bump's tilt, each see their own light.
//
// The lit layers: the direct irradiance over pi its surfaces receive from the lights themselves, every source but
// the narrow suns (indirect.glsl's SUNS_NARROW: their sharp shadows are each reader's own ray), static (the level's
// light sources, the wide suns and fills) and dynamic (the dynamic lights, the flashlight, the objects' lamps) apart
// as the indirect's. Kept per face as a mean (no direction: the hit's direct sample sums several lights), from the
// next-event samples the update already takes at each path's first hit (v1). So with the hit's own albedo and
// emission an entry gives a point's whole outgoing light, emission + albedo x (narrow suns + lit + indirect), as
// SHaRC's and Lumen's surface caches do, the texture's detail left to the reader's own material. The lit layers and
// the indirect ones never hold the same light: the indirect samples are what a ray meets (a surface's reflected
// light, the dome), never a light's own emission or a sun's disk.
//
// Updates (UPDATE, xgpu_vulkan_lt.c's frame, one draw of CACHE_PATHS texels): a path from a pixel of a stratum of
// the view; at each of its vertices one ray (uniform over the vertex's hemisphere: each sample's moments are 2 pi L
// and 2 pi L w, unbiased) and, at the hit, its direct light (next-event estimation, the unified light's) and the cache
// there (one lookup): one trace and one lookup a bounce, so the cache converges to the light of every bounce, a bounce
// a frame. Each vertex on the structure adds its sample into its entries (its level and the next: the lookups blend
// the two) with atomics.
// A path whose first entry is settled (known, no dynamic light in its reach, no movable object met:
// lt/indirect.glsl's cache_entry_settled) is drawn in its turn only, once in DYNAMIC_FRAMES frames (lt/indirect.glsl's
// rotation); every other path every frame.
//
// Resolve (RESOLVE, a texel a bucket): each entry's samples this frame merged into its means, counted:
// - static layer: an exact mean up to STATIC_COUNT samples (the level's light does not change), but where the entry's
//   samples met a movable object (an object instance: a door, a vehicle, a biped) within the dynamic layer's
//   history, its history is the dynamic layer's: what moves updates as fast as the dynamic light does;
// - dynamic layer: DYNAMIC_FRAMES frames' worth of samples (a moving light's bounce trails its direct light by no more
//   than the direct light's own history; a frame's worth the samples over the entry's age, the frames since its last),
//   started again where the dynamic lights about the entry change (a light came or went: its light-id hash), and let
//   go of where no sample came for as long after the rotation's turn it was owed (its light is of the past);
// - an entry is let go of only where its bucket overflowed this frame (no room for a new cell): the one longest unwritten.
//
// The lit layers are merged as the indirect ones, by the same rules (STATIC_COUNT, DYNAMIC_FRAMES, the same keys
// and the movable objects' mark), with their own sample counts (only v1 carries a direct sample).
//
// Lookups (cache_query): the 8 cells about the point at its level and at the next (blended by the level's fraction),
// trilinear over the cells' middles, each face by the share of the normal along its axis (n_a^2: they sum to 1), each
// entry weighted by how near its samples' centroid is to the point's plane (a tent of the cell's side: a table top
// and the floor below it are not mixed), entries with no samples left out and the weights normalized over the rest;
// coverage the share known (the cell holding the point has samples, by the levels' weights). Where a path ends (the
// update's last vertex) the estimate is taken whole: an entry not yet known is unknown, not dark. The readers that sum
// it into a Monte Carlo estimate (the bounce's, the reflections' and the light grid's hits) read one entry instead,
// drawn by its weight in that interpolation (cache_sample_all, cache_volume: the same mean, one probe where the
// interpolation makes up to 48; the one-probe lookups, below); the update and the glass's mirror hit (drawn after
// the denoiser) read it whole.
//
// Open-air entries (CACHE_VOLUME, the face no surface has: the light grid's cells, the fog's and the transparents'
// light, read with no ray of their own, as SHaRC's volume does): a cell of the air in view. What a point in the air
// receives is the radiance arriving from every direction, the whole sphere (no surface hides half of it), so the
// entry holds the same moments as a face's, m0 = integral of L and m1 = integral of L w, over the sphere: each
// update sample uniform over it, of weight 4 pi. Its e0 (the mean over every normal of E / pi, the grid's quantity,
// the fluence over 4 pi) is m0 / (4 pi), and its e1 (3 x the mean of lum(E / pi) n) is lum(m1) / (2 pi): exact, no
// face sampled. Its lit layers hold, in its place (no surface: no direct irradiance of its own), the dome's share of
// e0, the sky's light its samples met unblocked (the fog's reference light's part, lt/fog.glsl's fog_cell_light):
// the same words, the same merges. The samples come from the update's paths: each path one point on its pixel's
// eye ray in front of what the pixel shows (the air the grid reads), at a view distance uniform in its log from the
// near clip, one ray from it ending at its hit's light as a surface's samples do (the hit's direct light and the
// cache there), the dome where it leaves. The cells' side: one sample a cell a frame, as the faces' (above). The
// CACHE_PATHS points a frame fill the view's solid angle Omega times the log of its depth range ln(far / near); a
// cell of side a d at distance d takes a^2 of the one and a of the other, so a^3 = Omega ln(far / near) /
// CACHE_PATHS (cache_volume_level). Coverage as a face's: the cell holding the point has samples.
//
// No warm-up passes: the cache converges over frames, one update and one resolve a frame each, sized like a normal
// frame (no single submission carries unbounded work).

#define CACHE_BUCKET 8u
#define CACHE_BUCKETS 32768u
#define CACHE_ENTRIES (CACHE_BUCKETS * CACHE_BUCKET)
// (the update paths a frame: CACHE_PATH_SIDE^2, the update's draw)
#define CACHE_PATH_SIDE 256
#define CACHE_PATHS (CACHE_PATH_SIDE * CACHE_PATH_SIDE)
// the buffer's words: the buckets' overflow marks, the entries' keys, then the entries
#define CACHE_KEYS CACHE_BUCKETS
#define CACHE_DATA (CACHE_KEYS + CACHE_ENTRIES)
#define CACHE_ENTRY_WORDS 72u
// (the cache's words; the buffer is twice that: the second half the workbench's checkpoint's copy)
#define CACHE_WORDS (CACHE_DATA + CACHE_ENTRIES * CACHE_ENTRY_WORDS)
// an entry's words, laid out for the lookups' reads. An entry is 72 words (9 sectors of 32 bytes, the memory's
// smallest transfer; CACHE_DATA a whole number of sectors in), so each entry starts a sector and what a lookup reads
// of it (cache_query_all, cache_volume) is its first three sectors alone: the counts and the centroid (sector 0, all
// a rejected entry costs), the resolved layers (each channel's m0, m1 as 4 halves in 2 words) and the lit layers
// (each channel's mean as halves: r g, b). At 65 words an entry began anywhere in a sector and those reads were two
// runs, words 0-15 and 52-56, about 4.4 sectors an entry on average. Then the resolve's own words (the counts it
// alone reads, the frame it was last written (+1), the light-id hashes (static low 16, dynamic high 16), the frame
// its samples last met a movable object (+1), the cell's middle) in sector 3, and this frame's sums (floats, added
// by compare-and-swap) after them; the last 7 words unused. Every word holds what it held: no format changed
#define E_STATIC_COUNT 0u
#define E_LIT_STATIC_COUNT 1u
#define E_CENTROID 2u
#define E_STATIC 5u
#define E_DYNAMIC 11u
#define E_LIT_STATIC 17u
#define E_LIT_DYNAMIC 19u
#define E_DYNAMIC_COUNT 21u
#define E_LIT_DYNAMIC_COUNT 22u
#define E_STAMP 23u
#define E_HASHES 24u
#define E_MOVED 25u
#define E_MIDDLE 26u
#define E_SUM_COUNT 29u
#define E_SUM_MOVED 30u
#define E_SUM_LIT_COUNT 31u
#define E_SUM_STATIC 32u
#define E_SUM_DYNAMIC 44u
#define E_SUM_OFFSET 56u
#define E_SUM_LIT_STATIC 59u
#define E_SUM_LIT_DYNAMIC 62u
// the static layer's count: the resolved half's significand (11 bits) tells no more samples apart
#define STATIC_COUNT 2048.0

// The kernels that only read the cache (the grid's, the bounce's, the reflections': lt/indirect.glsl's parts but the
// cache's own) bind it readonly, not coherent: the update and the resolve that write it are other draws, whose writes
// the barriers between the draws make visible, so the readers' loads may go through the caches (coherent bypasses
// them: every lookup's eight bucket keys and its entries read from L2). Only the kernels that write it (the update,
// whose paths read entries other paths are adding to, and e1_indirect.frag's resolve, clear and copy) keep it coherent
#if defined(LT_PART_GRID) || defined(LT_PART_BOUNCE) || defined(LT_PART_SPECULAR)
#define CACHE_READ_ONLY
layout(set = 4, binding = 2, std430) restrict readonly buffer RadianceCache
#else
layout(set = 4, binding = 2, std430) coherent buffer RadianceCache
#endif
{
    uint words[];
} rcache;
// (the same buffer as 16-byte quads, for the keys' wide reads: cache_match. A bucket's CACHE_BUCKET keys are 8 words
// at CACHE_KEYS + 8 bucket, 32 bytes from a 32-byte boundary (the buffer bound at offset 0, CACHE_KEYS a multiple of
// 8 words: tools/test_rt2_cache_layout.py), so the two quads of a bucket are one sector)
#if defined(LT_PART_GRID) || defined(LT_PART_BOUNCE) || defined(LT_PART_SPECULAR)
layout(set = 4, binding = 2, std430) readonly buffer RadianceCacheKeys
#else
layout(set = 4, binding = 2, std430) coherent buffer RadianceCacheKeys
#endif
{
    uvec4 quads[];
} rcache_keys;
#ifdef CACHE_FLOAT_ATOMICS
// (the same buffer as floats, for the hardware's atomic add: cache_add)
layout(set = 4, binding = 2, std430) coherent buffer RadianceCacheFloats
{
    float words[];
} rcache_floats;
#endif

uint cache_hash(uint x)
{
    x ^= x >> 16;
    x *= 0x7feb352du;
    x ^= x >> 15;
    x *= 0x846ca68bu;
    x ^= x >> 16;
    return x;
}


// a point's level, continuous (the log2 of its cell's side)
float cache_level(vec3 p)
{
    float angle = sqrt(4.0 * 3.14159265 / float(CACHE_PATHS));
    return log2(max(distance(p, pass.camera[0].xyz) * angle, ray_lift(p)));
}

// the open-air entries' face (the key's three bits: the six faces 0 to 5, this the seventh)
#define CACHE_VOLUME 6u

// a triangle's solid angle seen from the origin, its corners' unit directions (Van Oosterom and Strackee 1983)
float triangle_solid_angle(vec3 a, vec3 b, vec3 c)
{
    float numerator = abs(dot(a, cross(b, c))), denominator = 1.0 + dot(a, b) + dot(a, c) + dot(b, c);
    return 2.0 * atan(numerator, denominator);
}

// the open-air cells' angle (a cell's side over its distance): a^3 = Omega ln(far / near) / CACHE_PATHS, Omega the
// view's solid angle (its window's four corner rays), near and far its clips (the light grid's: pass.camera's w)
float cache_volume_angle()
{
    vec3 c[4];
    for (int k = 0; k < 4; k++)
        c[k] = normalize(pass.camera[1].xyz + pass.camera[2].xyz * ((k & 1) != 0 ? 1.0 : -1.0) +
            pass.camera[3].xyz * ((k & 2) != 0 ? 1.0 : -1.0));
    float omega = triangle_solid_angle(c[0], c[1], c[3]) + triangle_solid_angle(c[0], c[3], c[2]);
    float near = max(pass.camera[0].w, 1.0e-4), far = max(pass.camera[1].w, 2.0 * near);
    return pow(omega * log(far / near) / float(CACHE_PATHS), 1.0 / 3.0);
}

// an open-air point's level, continuous (cache_level's, by the open-air cells' angle)
float cache_volume_level(vec3 p)
{
    return log2(max(distance(p, pass.camera[0].xyz) * cache_volume_angle(), ray_lift(p)));
}

// a normal's face along axis a (0 to 2): 2a, +1 where it points down that axis
uint cache_face(vec3 n, int a)
{
    return uint(2 * a) + (n[a] < 0.0 ? 1u : 0u);
}

// a normal's dominant axis
int cache_axis_of(vec3 n)
{
    vec3 m = abs(n);
    return m.x >= m.y && m.x >= m.z ? 0 : m.y >= m.z ? 1 : 2;
}

// a normal's dominant face
uint cache_face_of(vec3 n)
{
    return cache_face(n, cache_axis_of(n));
}

// a cell's part of its entries' keys (the same for its every level's face: cache_key_of)
uint cache_cell_hash(ivec3 c)
{
    uint h = cache_hash(uint(c.x) + 0x9e3779b9u);
    h = cache_hash(h ^ uint(c.y));
    return cache_hash(h ^ uint(c.z));
}

// an entry's key (never 0) and bucket, from its cell's hash (cache_cell_hash)
uint cache_key_of(uint cell, int level, uint face, out uint bucket)
{
    uint h = cache_hash(cell ^ ((uint(level + 512) << 3) | face));
    bucket = h & (CACHE_BUCKETS - 1u);
    uint check = cache_hash(h ^ 0x68e31da4u);
    return check == 0u ? 1u : check;
}

// an entry's key (never 0) and bucket
uint cache_key(ivec3 c, int level, uint face, out uint bucket)
{
    return cache_key_of(cache_cell_hash(c), level, face, bucket);
}

// a bucket's keys (its 8 words, one sector: two 16-byte reads issued together, where a word at a time was eight
// loads each waited on in turn, the frame's hottest line)
void cache_bucket_keys(uint bucket, out uvec4 lo, out uvec4 hi)
{
    uint quad = (CACHE_KEYS + bucket * CACHE_BUCKET) >> 2;
    lo = rcache_keys.quads[quad];
    hi = rcache_keys.quads[quad + 1u];
}

// the entry of key in its bucket, from the bucket's keys (cache_bucket_keys): the first slot holding it, as the
// word-at-a-time search's first match (the lowest set bit of the slots' matches), -1 none
int cache_match(uint bucket, uint key, uvec4 lo, uvec4 hi)
{
    uvec4 one = uvec4(1u), none = uvec4(0u);
    uvec4 bits = mix(none, one << uvec4(0u, 1u, 2u, 3u), equal(lo, uvec4(key))) |
        mix(none, one << uvec4(4u, 5u, 6u, 7u), equal(hi, uvec4(key)));
    uint matches = bits.x | bits.y | bits.z | bits.w;
    return matches == 0u ? -1 : int(bucket * CACHE_BUCKET + uint(findLSB(matches)));
}

// an entry's index (-1 none)
int cache_entry(ivec3 c, int level, uint face)
{
    uint bucket, key = cache_key(c, level, face, bucket);
    uvec4 lo, hi;
    cache_bucket_keys(bucket, lo, hi);
    return cache_match(bucket, key, lo, hi);
}

// a cell's entries of the faces along the axes a normal leans toward (each axis a with wa[a] = n[a]^2 > 0, the
// lookup's own test; the others -2, not looked for): every face's bucket read before any is compared, so the
// cell's up to three probes wait once, not in turn. Each entry the one cache_entry finds
void cache_cell_entries(ivec3 c, int level, vec3 n, vec3 wa, out int entries[3])
{
    uint cell = cache_cell_hash(c), buckets[3], keys[3];
    uvec4 lo[3], hi[3];
    for (int a = 0; a < 3; a++)
    {
        buckets[a] = keys[a] = 0u;
        lo[a] = hi[a] = uvec4(0u);
        if (wa[a] <= 0.0)
            continue;
        keys[a] = cache_key_of(cell, level, cache_face(n, a), buckets[a]);
        cache_bucket_keys(buckets[a], lo[a], hi[a]);
    }
    for (int a = 0; a < 3; a++)
        entries[a] = wa[a] <= 0.0 ? -2 : cache_match(buckets[a], keys[a], lo[a], hi[a]);
}

uint cache_word(int entry, uint word)
{
    return CACHE_DATA + uint(entry) * CACHE_ENTRY_WORDS + word;
}

// a layer's irradiance over pi at normal n (the moments' SH L1 evaluation)
vec3 cache_layer(int entry, uint layer, vec3 n)
{
    vec3 e;
    for (int c = 0; c < 3; c++)
    {
        uint at = cache_word(entry, layer + 2u * uint(c));
        vec2 a = unpackHalf2x16(rcache.words[at]), b = unpackHalf2x16(rcache.words[at + 1u]);
        e[c] = a.x / (4.0 * 3.14159265) + dot(vec3(a.y, b.x, b.y), n) / (2.0 * 3.14159265);
    }
    return max(e, vec3(0.0));
}

// a lit layer's irradiance over pi (its mean)
vec3 cache_lit_layer(int entry, uint layer)
{
    uint at = cache_word(entry, layer);
    return max(vec3(unpackHalf2x16(rcache.words[at]), unpackHalf2x16(rcache.words[at + 1u]).x), vec3(0.0));
}

// THE lookup (every consumer's: a bounce's hit, a reflection's, the light grid's): the indirect irradiance over pi
// at p for normal n, interpolated over the entries about p: the static layer returned, the dynamic in dynamic;
// coverage the share of it that is known: the levels' weights whose cell holding p itself (its dominant face) has
// samples. (Not the share of the interpolation's weight found: a corner cell in the air beside a surface holds no
// entry because no surface is in it, which is no unknown light; counted as missing, a flat floor read about half
// known)
//
// lit: the lit layers' (static + dynamic), interpolated alike over the entries that hold them; lit_coverage their
// share known (the cell holding p has lit samples), lit_held any found
vec3 cache_query_all(vec3 p, vec3 n, out float coverage, out vec3 dynamic, out bool held, out vec3 lit,
    out float lit_coverage, out bool lit_held)
{
    coverage = lit_coverage = 0.0;
    held = lit_held = false;
    dynamic = lit = vec3(0.0);
    vec3 sum_lit = vec3(0.0);
    float lit_weights = 0.0;
    float s = cache_level(p), whole = floor(s), f = s - whole;
    vec3 sum = vec3(0.0), sum_dynamic = vec3(0.0);
    float weights = 0.0;
    for (int l = 0; l < 2; l++)
    {
        float wl = l == 0 ? 1.0 - f : f;
        if (wl <= 0.0)
            continue;
        int level = int(whole) + l;
        float size = exp2(float(level));
        vec3 q = p / size - 0.5, base = floor(q), t = q - base;
        // (the cell holding p, its dominant face's entry: the corner loop's own probe of that cell and face where it
        // makes one (the cell is a corner of p's 8, the axis one with n_a^2 > 0), else its own probe after it; -2
        // not yet looked for)
        ivec3 own_cell = ivec3(floor(p / size));
        int own_axis = cache_axis_of(n), own = -2;
        vec3 wa3 = n * n;
        for (int corner = 0; corner < 8; corner++)
        {
            ivec3 o = ivec3(corner & 1, (corner >> 1) & 1, corner >> 2);
            vec3 tri = mix(1.0 - t, t, vec3(o));
            float wc = wl * tri.x * tri.y * tri.z;
            if (wc <= 0.0)
                continue;
            ivec3 c = ivec3(base) + o;
            int entries[3];
            cache_cell_entries(c, level, n, wa3, entries);
            if (all(equal(c, own_cell)))
                own = entries[own_axis];
            for (int a = 0; a < 3; a++)
            {
                float wa = wa3[a];
                if (wa <= 0.0)
                    continue;
                float w = wc * wa;
                int entry = entries[a];
                if (entry < 0 || uintBitsToFloat(rcache.words[cache_word(entry, E_STATIC_COUNT)]) <= 0.0)
                    continue;
                vec3 middle_of_samples = vec3(uintBitsToFloat(rcache.words[cache_word(entry, E_CENTROID)]),
                    uintBitsToFloat(rcache.words[cache_word(entry, E_CENTROID + 1u)]),
                    uintBitsToFloat(rcache.words[cache_word(entry, E_CENTROID + 2u)]));
                // (its samples on p's plane: a tent of the cell's side, the trilinear weights' own reach)
                w *= max(1.0 - abs(dot(middle_of_samples - p, n)) / size, 0.0);
                if (w <= 0.0)
                    continue;
                sum += w * cache_layer(entry, E_STATIC, n);
                sum_dynamic += w * cache_layer(entry, E_DYNAMIC, n);
                weights += w;
                if (uintBitsToFloat(rcache.words[cache_word(entry, E_LIT_STATIC_COUNT)]) > 0.0)
                {
                    sum_lit += w * (cache_lit_layer(entry, E_LIT_STATIC) + cache_lit_layer(entry, E_LIT_DYNAMIC));
                    lit_weights += w;
                }
            }
        }
        if (own == -2)
            own = cache_entry(own_cell, level, cache_face(n, own_axis));
        if (own >= 0 && uintBitsToFloat(rcache.words[cache_word(own, E_STATIC_COUNT)]) > 0.0)
            coverage += wl;
        if (own >= 0 && uintBitsToFloat(rcache.words[cache_word(own, E_LIT_STATIC_COUNT)]) > 0.0)
            lit_coverage += wl;
    }
    if (lit_weights > 0.0)
    {
        lit_held = true;
        lit = sum_lit / lit_weights;
    }
    else
        lit_coverage = 0.0;
    if (weights <= 0.0)
    {
        coverage = 0.0;
        return vec3(0.0);
    }
    held = true;
    dynamic = sum_dynamic / weights;
    return sum / weights;
}

vec3 cache_query_layers(vec3 p, vec3 n, out float coverage, out vec3 dynamic, out bool held)
{
    vec3 lit;
    float lit_coverage;
    bool lit_held;
    return cache_query_all(p, n, coverage, dynamic, held, lit, lit_coverage, lit_held);
}

vec3 cache_query(vec3 p, vec3 n, out float coverage, out bool held)
{
    vec3 dynamic;
    vec3 e = cache_query_layers(p, n, coverage, dynamic, held);
    return e + dynamic;
}

// ---------- the one-probe lookups (the bounce's, the reflections' and the light grid's hits; the update's own reads
// and the glass's noise-free mirror hit keep the whole interpolation above, cache_query_all)
//
// cache_query_all reads every candidate entry about p (2 levels x 8 corner cells x up to 3 faces: up to 48 probes,
// each a bucket's keys then the entry's words, plus the own cell's) to return one weighted mean, B = sum_i w_i v_i /
// Z over the candidates, w_i = prior_i a_i: prior_i = w_level x w_corner (trilinear) x n_a^2 (the face), a_i the
// samples' tent on p's plane (0 where the entry is missing, empty or off the plane), Z = sum_i w_i. A reader that
// only adds the value into a Monte Carlo sum (a path's vertex, a reflection's hit, the grid's mean) needs B in
// expectation, not B itself: one entry i drawn with probability w_i / Z returns v_i, and its mean is exactly B
// (SHaRC's and similar caches' stochastic lookup: one entry a lookup, the interpolation done by the frames' and
// pixels' own averaging; each sample a cached mean, smooth, not a rare spike).
//
// Drawing i with probability w_i / Z, exactly, with no Z known beforehand: rejection sampling. A candidate k is drawn
// by its prior alone (analytic, no read; with none ruled out, by its factors: the level by f, each axis's corner by
// t, the face by n_a^2, their product the prior), its entry read, and accepted with probability a_k (a fresh
// uniform). Conditioned on acceptance at any step the drawn i has probability prior_i a_i / sum_j prior_j a_j = w_i
// / Z, the target. A candidate read and found with a = 0 (missing, empty, off the plane) is ruled out of later draws
// (its proposal weight set to 0): every candidate's proposal weight times its acceptance stays prior_k a_k (0 x
// anything = prior x 0), so each later step's accepted draw still has w_i / Z, and the mixture over the steps of the
// same distribution is that distribution. A candidate read with 0 < a < 1 and rejected stays drawable (memoryless,
// the same product). So the result is exact for any number of steps, and:
// - held (Z > 0) is exact: the draws end with nothing only when every candidate of non-zero prior has been ruled
//   out, i.e. every one has a = 0, i.e. Z = 0, where cache_query_all finds nothing too;
// - the steps' bound: each step rules a candidate out, accepts (ending its target), or rejects with 0 < a < 1. With
//   no such rejection a lookup ends within its candidates + 2 steps (each candidate ruled out once for each target,
//   the two targets below each accepted once). Past it (a run of partial rejections: p's plane far from its
//   entries' samples) the rest is one pass over the candidates not ruled out, drawing one by weighted reservoir
//   sampling (each read, kept with probability w / the running sum): again exactly w_i / Z. The bound only splits
//   the work; neither part changes the distribution.
// The lit layers have their own mean (B_lit = sum over the candidates that hold lit samples of w_i lit_i / Z_lit):
// their own target, drawn the same way, its candidates those also holding lit samples (ruled out where they hold
// none). The surface's accepted draw i serves it where i holds lit samples: conditioned on that, i has probability
// w_i / Z_lit, so P(lit = j) = w_j / Z + (1 - Z_lit / Z) w_j / Z_lit = w_j / Z_lit, exact. The open-air entries'
// lit (their dome share) is weighted by Z, not Z_lit (cache_volume's sky: 0 from an entry with no lit samples), so
// there the accepted draw's own value is it.
// Each layer is linear in the entry's values, with its max(., 0) per entry as cache_query_all's, so every output's
// mean is cache_query_all's (the open-air e0's max on the mean of non-negative m0 is a no-op either way).

// a lookup's candidates (cache_query_all's loops): its two levels' cells about p and the faces' weights
struct CacheStencil
{
    int level;
    // (the second level's weight; the first's 1 - f)
    float f;
    // (p's place among each level's cell middles: the trilinear weights' t; each level's lowest corner cell)
    vec3 t0, t1, base0, base1;
    // (each face's weight: n_a^2; the open-air entries' one face (1, 0, 0))
    vec3 wa;
    int axes;
    bool volume;
};

CacheStencil cache_stencil(vec3 p, vec3 n, bool volume)
{
    CacheStencil st;
    float s = volume ? cache_volume_level(p) : cache_level(p), whole = floor(s);
    st.level = int(whole);
    st.f = s - whole;
    vec3 q0 = p / exp2(float(st.level)) - 0.5, q1 = p / exp2(float(st.level + 1)) - 0.5;
    st.base0 = floor(q0);
    st.base1 = floor(q1);
    st.t0 = q0 - st.base0;
    st.t1 = q1 - st.base1;
    st.wa = volume ? vec3(1.0, 0.0, 0.0) : n * n;
    st.axes = volume ? 1 : 3;
    st.volume = volume;
    return st;
}

// candidate k's prior (k = (8 l + corner) axes + a): cache_query_all's wl x tri x wa
float cache_prior(CacheStencil st, int k)
{
    int a = k % st.axes, c = k / st.axes, corner = c & 7;
    bool second = c >= 8;
    vec3 t = second ? st.t1 : st.t0;
    vec3 tri = mix(1.0 - t, t, vec3(float(corner & 1), float((corner >> 1) & 1), float(corner >> 2)));
    return (second ? st.f : 1.0 - st.f) * tri.x * tri.y * tri.z * st.wa[a];
}

bool cache_ruled_out(uvec2 mask, int k)
{
    return (((k < 32 ? mask.x : mask.y) >> uint(k & 31)) & 1u) != 0u;
}

uvec2 cache_rule_out(uvec2 mask, int k)
{
    return k < 32 ? uvec2(mask.x | (1u << uint(k)), mask.y) : uvec2(mask.x, mask.y | (1u << uint(k - 32)));
}

// one candidate drawn by its prior among those not ruled out (-1: none of non-zero prior left). None ruled out: by
// the prior's factors (each drawn with a factor > 0 only, so never a candidate of prior 0); else a walk over them,
// their sum first (exact: no running difference of sums, whose rounding would skew the draw where the rest is small)
int cache_draw(CacheStencil st, uvec2 out_mask, inout uint h)
{
    if (out_mask == uvec2(0u))
    {
        int l = random(h) < st.f ? 1 : 0;
        vec3 t = l == 0 ? st.t0 : st.t1;
        int corner = (random(h) < t.x ? 1 : 0) | (random(h) < t.y ? 2 : 0) | (random(h) < t.z ? 4 : 0), a = 0;
        if (st.axes > 1)
        {
            float u = random(h) * (st.wa.x + st.wa.y + st.wa.z);
            a = u < st.wa.x || st.wa.y + st.wa.z <= 0.0 ? 0 : u < st.wa.x + st.wa.y || st.wa.z <= 0.0 ? 1 : 2;
        }
        return (8 * l + corner) * st.axes + a;
    }
    int count = 16 * st.axes, last = -1;
    float total = 0.0;
    for (int k = 0; k < count; k++)
        if (!cache_ruled_out(out_mask, k))
            total += cache_prior(st, k);
    float target = random(h) * total, sum = 0.0;
    for (int k = 0; k < count; k++)
    {
        float w = cache_ruled_out(out_mask, k) ? 0.0 : cache_prior(st, k);
        if (w <= 0.0)
            continue;
        last = k;
        sum += w;
        if (sum > target)
            return k;
    }
    // (none past the target: its rounding; the last of non-zero prior)
    return last;
}

// candidate k's entry where it holds samples on p's plane (-1 otherwise), its tent (cache_query_all's a: 1 an
// open-air entry's, which has none) and whether it holds lit samples
int cache_probe(CacheStencil st, vec3 p, vec3 n, int k, out float tent, out bool lit)
{
    tent = 0.0;
    lit = false;
    int a = k % st.axes, c = k / st.axes, corner = c & 7, level = st.level + (c >> 3);
    ivec3 cell = ivec3(c >= 8 ? st.base1 : st.base0) + ivec3(corner & 1, (corner >> 1) & 1, corner >> 2);
    int entry = cache_entry(cell, level, st.volume ? CACHE_VOLUME : cache_face(n, a));
    if (entry < 0 || uintBitsToFloat(rcache.words[cache_word(entry, E_STATIC_COUNT)]) <= 0.0)
        return -1;
    tent = 1.0;
    if (!st.volume)
    {
        vec3 middle_of_samples = vec3(uintBitsToFloat(rcache.words[cache_word(entry, E_CENTROID)]),
            uintBitsToFloat(rcache.words[cache_word(entry, E_CENTROID + 1u)]),
            uintBitsToFloat(rcache.words[cache_word(entry, E_CENTROID + 2u)]));
        tent = max(1.0 - abs(dot(middle_of_samples - p, n)) / exp2(float(level)), 0.0);
    }
    lit = uintBitsToFloat(rcache.words[cache_word(entry, E_LIT_STATIC_COUNT)]) > 0.0;
    return tent > 0.0 ? entry : -1;
}

// the draws (above): pick the entry drawn with probability w_i / Z (-1 where Z = 0), lit_pick (want_lit) the one
// drawn with probability w_i / Z_lit among those holding lit samples (-1 where Z_lit = 0)
void cache_pick(vec3 p, vec3 n, bool volume, bool want_lit, inout uint h, out int pick, out int lit_pick)
{
    CacheStencil st = cache_stencil(p, n, volume);
    pick = lit_pick = -1;
    bool need = true, need_lit = want_lit;
    // (ruled out: for the entry's target (out_mask), for the lit one's (lit_out: out_mask's too))
    uvec2 out_mask = uvec2(0u), lit_out = uvec2(0u);
    int count = 16 * st.axes;
    for (int step = 0; step < count + 2 && (need || need_lit); step++)
    {
        bool for_lit = !need;
        int k = cache_draw(st, for_lit ? lit_out : out_mask, h);
        if (k < 0)
        {
            // (none left: its target's Z is 0, and so Z_lit, never more than Z; the lit target's draws come after
            // the entry's: either way both are done)
            need = need_lit = false;
            continue;
        }
        float tent;
        bool lit;
        int entry = cache_probe(st, p, n, k, tent, lit);
        if (entry < 0)
        {
            out_mask = cache_rule_out(out_mask, k);
            lit_out = cache_rule_out(lit_out, k);
            continue;
        }
        if (!lit)
            lit_out = cache_rule_out(lit_out, k);
        if ((for_lit && !lit) || random(h) >= tent)
            continue;
        if (for_lit)
        {
            lit_pick = entry;
            need_lit = false;
            continue;
        }
        pick = entry;
        need = false;
        if (lit && need_lit)
        {
            lit_pick = entry;
            need_lit = false;
        }
    }
    if (!need && !need_lit)
        return;
    // (past the bound: one weighted reservoir pass over the candidates not ruled out, each target its own)
    float sum = 0.0, lit_sum = 0.0;
    for (int k = 0; k < count; k++)
    {
        float prior = cache_ruled_out(need ? out_mask : lit_out, k) ? 0.0 : cache_prior(st, k);
        if (prior <= 0.0)
            continue;
        float tent;
        bool lit;
        int entry = cache_probe(st, p, n, k, tent, lit);
        if (entry < 0)
            continue;
        float w = prior * tent;
        if (need)
        {
            sum += w;
            if (random(h) * sum < w)
                pick = entry;
        }
        if (need_lit && lit)
        {
            lit_sum += w;
            if (random(h) * lit_sum < w)
                lit_pick = entry;
        }
    }
}

// cache_query_all's indirect (static returned, dynamic) and lit layers at p for normal n, one entry each drawn
// (cache_pick): each output's mean is cache_query_all's, held and lit_held exactly its (Z > 0, Z_lit > 0). No
// coverage: its readers (the bounce's, the reflections' and the grid's hits: hit_cached) use none
vec3 cache_sample_all(vec3 p, vec3 n, inout uint h, out vec3 dynamic, out bool held, out vec3 lit, out bool lit_held)
{
    int pick, lit_pick;
    cache_pick(p, n, false, true, h, pick, lit_pick);
    held = pick >= 0;
    lit_held = lit_pick >= 0;
    dynamic = lit = vec3(0.0);
    if (lit_held)
        lit = cache_lit_layer(lit_pick, E_LIT_STATIC) + cache_lit_layer(lit_pick, E_LIT_DYNAMIC);
    if (!held)
        return vec3(0.0);
    dynamic = cache_layer(pick, E_DYNAMIC, n);
    return cache_layer(pick, E_STATIC, n);
}

// the open-air light at p (the light grid's lookup): the indirect light's e0 (the mean over every normal of its
// irradiance over pi: m0 / (4 pi)) and e1 (lum(m1) / (2 pi)), and the dome's share of e0 (sky), of one open-air
// entry about p drawn by its trilinear weight among those whose samples are known (cache_pick: their means the
// interpolation's, trilinear, the two levels blended); coverage the share known, exact (the cell holding p has
// samples, by the levels' weights: its two reads independent of the draw's); false where no entry about p holds any
bool cache_volume(vec3 p, inout uint h, out vec3 e0, out vec3 e1, out vec3 sky, out float coverage)
{
    e0 = e1 = sky = vec3(0.0);
    coverage = 0.0;
    float s = cache_volume_level(p), whole = floor(s), f = s - whole;
    for (int l = 0; l < 2; l++)
    {
        float wl = l == 0 ? 1.0 - f : f;
        if (wl <= 0.0)
            continue;
        int level = int(whole) + l;
        int own = cache_entry(ivec3(floor(p / exp2(float(level)))), level, CACHE_VOLUME);
        if (own >= 0 && uintBitsToFloat(rcache.words[cache_word(own, E_STATIC_COUNT)]) > 0.0)
            coverage += wl;
    }
    int entry, lit_entry;
    cache_pick(p, vec3(0.0, 0.0, 1.0), true, false, h, entry, lit_entry);
    if (entry < 0)
    {
        coverage = 0.0;
        return false;
    }
    const vec3 lum = vec3(0.2126, 0.7152, 0.0722);
    vec3 m0, m1 = vec3(0.0);
    for (int c = 0; c < 3; c++)
    {
        uint at = cache_word(entry, E_STATIC + 2u * uint(c)), dt = cache_word(entry, E_DYNAMIC + 2u * uint(c));
        vec2 a = unpackHalf2x16(rcache.words[at]) + unpackHalf2x16(rcache.words[dt]);
        vec2 b = unpackHalf2x16(rcache.words[at + 1u]) + unpackHalf2x16(rcache.words[dt + 1u]);
        m0[c] = a.x;
        m1 += lum[c] * vec3(a.y, b.x, b.y);
    }
    e0 = max(m0 / (4.0 * 3.14159265), vec3(0.0));
    e1 = m1 / (2.0 * 3.14159265);
    if (uintBitsToFloat(rcache.words[cache_word(entry, E_LIT_STATIC_COUNT)]) > 0.0)
        sky = cache_lit_layer(entry, E_LIT_STATIC);
    return true;
}

#ifndef CACHE_READ_ONLY
// ---------- the update's writes

// v added to the float at word at, atomically: the device's float add where it has one (CACHE_FLOAT_ATOMICS,
// e1_indirect_cache_atomic.frag: one atomic, where the loop below retries each time another path's add came
// between its read and its swap; on b30 the update 4.1 to 3.4 ms), else a compare-and-swap loop. The same adds
// either way, in the order the paths make them (which no frame fixes)
void cache_add(uint at, float v)
{
    if (v == 0.0)
        return;
#ifdef CACHE_FLOAT_ATOMICS
    atomicAdd(rcache_floats.words[at], v);
#else
    uint old = rcache.words[at];
    for (;;)
    {
        uint was = atomicCompSwap(rcache.words[at], old, floatBitsToUint(uintBitsToFloat(old) + v));
        if (was == old)
            break;
        old = was;
    }
#endif
}

// an entry found or made for a cell (-1: its bucket is full, marked for the resolve to make room)
int cache_claim(ivec3 c, int level, uint face)
{
    uint bucket, key = cache_key(c, level, face, bucket), first = CACHE_KEYS + bucket * CACHE_BUCKET;
    // (found: the bucket's keys in one read (cache_match), where the claims below are each a word's own atomic. A
    // key another path claims meanwhile is the same race the word-at-a-time reads had: the claims' was == key
    // finds it)
    uvec4 lo, hi;
    cache_bucket_keys(bucket, lo, hi);
    int found = cache_match(bucket, key, lo, hi);
    if (found >= 0)
        return found;
    for (uint i = 0u; i < CACHE_BUCKET; i++)
    {
        uint was = atomicCompSwap(rcache.words[first + i], 0u, key);
        if (was == 0u || was == key)
            return int(bucket * CACHE_BUCKET + i);
    }
    atomicOr(rcache.words[bucket], 1u);
    return -1;
}

// one sample of the radiance arriving at p from direction w, its static and dynamic parts, by weight (1 over w's
// density: 2 pi where uniform over a face's hemisphere, 4 pi over an open-air point's sphere); moved: its path met a
// movable object; lit: with it one sample of the lit layers' (static and dynamic: lit_static, lit_dynamic). Into the
// face's entries about p at its level (whole) and the next
void cache_write_cells(vec3 p, int whole, uint face, vec3 w, vec3 static_light, vec3 dynamic_light, bool moved,
    bool lit, vec3 lit_static, vec3 lit_dynamic, float weight)
{
    if (any(isnan(static_light)) || any(isinf(static_light)) || any(isnan(dynamic_light)) || any(isinf(dynamic_light)))
        return;
    lit = lit && !any(isnan(lit_static)) && !any(isinf(lit_static)) && !any(isnan(lit_dynamic)) &&
        !any(isinf(lit_dynamic));
    for (int l = 0; l < 2; l++)
    {
        int level = whole + l;
        float size = exp2(float(level));
        ivec3 c = ivec3(floor(p / size));
        int entry = cache_claim(c, level, face);
        if (entry < 0)
            continue;
        vec3 middle = (vec3(c) + 0.5) * size;
        for (int k = 0; k < 3; k++)
        {
            // (the same value by every writer: the cell's middle)
            rcache.words[cache_word(entry, E_MIDDLE + uint(k))] = floatBitsToUint(middle[k]);
            cache_add(cache_word(entry, E_SUM_OFFSET + uint(k)), p[k] - middle[k]);
        }
        for (int ch = 0; ch < 3; ch++)
        {
            float ls = weight * static_light[ch], ld = weight * dynamic_light[ch];
            uint s = cache_word(entry, E_SUM_STATIC + 4u * uint(ch)), d = cache_word(entry, E_SUM_DYNAMIC + 4u * uint(ch));
            cache_add(s, ls);
            cache_add(d, ld);
            for (int k = 0; k < 3; k++)
            {
                cache_add(s + 1u + uint(k), ls * w[k]);
                cache_add(d + 1u + uint(k), ld * w[k]);
            }
        }
        cache_add(cache_word(entry, E_SUM_COUNT), 1.0);
        if (lit)
        {
            for (int ch = 0; ch < 3; ch++)
            {
                cache_add(cache_word(entry, E_SUM_LIT_STATIC + uint(ch)), lit_static[ch]);
                cache_add(cache_word(entry, E_SUM_LIT_DYNAMIC + uint(ch)), lit_dynamic[ch]);
            }
            cache_add(cache_word(entry, E_SUM_LIT_COUNT), 1.0);
        }
        if (moved)
            atomicAdd(rcache.words[cache_word(entry, E_SUM_MOVED)], 1u);
    }
}

// a surface's sample at p (geometric normal n: its face), its lit layers' p's direct irradiance over pi
void cache_write(vec3 p, vec3 n, vec3 w, vec3 static_light, vec3 dynamic_light, bool moved, bool lit, vec3 lit_static,
    vec3 lit_dynamic, float weight)
{
    cache_write_cells(p, int(floor(cache_level(p))), cache_face_of(n), w, static_light, dynamic_light, moved, lit,
        lit_static, lit_dynamic, weight);
}

// an open-air point's sample (uniform over the sphere: weight 4 pi), its lit layer's the dome's share (sky: the
// sample's light where its ray left the scene, else 0)
void cache_write_volume(vec3 p, vec3 w, vec3 static_light, vec3 dynamic_light, bool moved, vec3 sky)
{
    cache_write_cells(p, int(floor(cache_volume_level(p))), CACHE_VOLUME, w, static_light, dynamic_light, moved, true,
        sky, vec3(0.0), 4.0 * 3.14159265);
}
#endif
