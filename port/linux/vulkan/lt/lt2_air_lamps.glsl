// LT2_AIR_LAMPS.GLSL
//
// lt2, lane D: the still lamps' direct light in the air near the eye (lt/lt2_lights_air.comp), and each box cell's
// near lamps it sums (lt/lt2_lights_air_near.comp). Included after lt2_common.glsl, lt2_lights.glsl and
// lt2_lamps.glsl.
//
// A small lamp's light in the air falls as 1 / d^2 from it: within a pace of a lit panel the air takes many times the
// room's light, and in a hazy room the fog about each fixture glows. The probes (lane G) hold the still light at
// points half a unit apart, filled by 64 rays a probe, and the air took the lamps' light from them alone: a strip a
// few centimetres wide is met by none of a probe's rays, a lamp's near light was spread over the cells between the
// probes, and the probes inside the walls the fixtures sit on are not read at all. c10's lamp-lit facility: the fog's
// light even across the room, no glow at any fixture. So near the eye (the box below) the air sums the lamps' direct
// light itself: at a few points spread through each cell, each lamp of the point's box cell's list, its light there
// (air_lamp_light: a triangle's radiance over the solid angle it fills, lane D's light by its own profile, as the bake's) times the
// share of it the box cell sees through the still world (its list's, measured once, when the cell is made); the probes
// give the rest, their light less the lamps' direct light they hold apart (lt2_probes.glsl's texels 8 and 9). No
// random draw, no ray a frame: the same light every frame for a still view, and no grain. A box cell's list holds the
// AIR_NEAR_LAMPS lamps that light it most, seen; the ones past them each give it less than the least of those. Past
// the box, the probes' whole light as before (a lamp's near light there is under a cell's size: a cell 60 units out
// is two deep).
//
// The box: AIR_NEAR_SIDE cells of AIR_NEAR_CELL world units about the eye's cell, a torus in the image (a world
// cell's slot its cell modulo the sides), so the lists stay where they are while the eye moves and only the cells it
// brings into the box are made. The image (AIR_NEAR_IMAGE, RGBA32_UINT, AIR_NEAR_TEXELS x SIDE.x wide, SIDE.y x SIDE.z
// high): a slot's texel 0 its key (x the cell, y the lamps' generation, z 1 made, w the list's length), texels 1 to 8
// the list (AIR_NEAR_LAMPS words: a lamp's index in the bake's lamps in the low 16 bits, the share of it the cell sees
// in 65535ths in the high 16), the lamps that light it most first; texels 9 and 10 the rest, every other lamp's light
// at the cell's middle (a ray to it each) as one, its power (E / pi head on: rgb) and its luminance's direction (xyz),
// floats' bits: (r, g, b, x), (y, z, 0, 0).

#ifndef LT2_AIR_LAMPS_GLSL
#define LT2_AIR_LAMPS_GLSL

#define AIR_NEAR_IMAGE (LT2_IMAGE_OWN_LIGHTS + 6)
#define AIR_NEAR_SIDE ivec3(32, 32, 16)
#define AIR_NEAR_CELL 2.0
#define AIR_NEAR_LAMPS 32
#define AIR_NEAR_TEXELS 11
#define AIR_NEAR_REST 9
#define AIR_NEAR_NONE 0xFFFFu

// the box's first cell: the eye's cell less half the sides
ivec3 air_near_origin()
{
    return ivec3(floor(pass.camera[0].xyz / AIR_NEAR_CELL)) - AIR_NEAR_SIDE / 2;
}

ivec2 air_near_texel(ivec3 cell, int k)
{
    ivec3 m = cell & (AIR_NEAR_SIDE - 1);
    return ivec2(m.x * AIR_NEAR_TEXELS + k, m.z * AIR_NEAR_SIDE.y + m.y);
}

uint air_near_cell_key(ivec3 c)
{
    c = clamp(c + ivec3(1024, 1024, 512), ivec3(0), ivec3(2047, 2047, 1023));
    return uint(c.x) | uint(c.y) << 11 | uint(c.z) << 22;
}

// the lamps' set as the bake's buffer holds it now (their count and total power): a list made for another is none
uint air_near_generation()
{
    return lt2_bake_word(0u) * 0x9E3779B9u ^ lt2_bake_word(2u);
}

// how far inside the box p is: 1 from two cells in, 0 at its faces and outside, linearly between
float air_near_inside(vec3 p)
{
    vec3 q = p / AIR_NEAR_CELL - vec3(air_near_origin());
    vec3 inside = min(q, vec3(AIR_NEAR_SIDE) - q);
    return clamp(min(inside.x, min(inside.y, inside.z)) * 0.5, 0.0, 1.0);
}

// the near list of the box cell about p: its slot's cell where the list there is made for it and the lamps now
bool air_near_list(vec3 p, out ivec3 cell, out uint listed_count)
{
    cell = ivec3(floor(p / AIR_NEAR_CELL));
    listed_count = 0u;
    ivec3 origin = air_near_origin();
    if (any(lessThan(cell, origin)) || any(greaterThanEqual(cell, origin + AIR_NEAR_SIDE)))
        return false;
    uvec4 key = texelFetch(lt2_uint[AIR_NEAR_IMAGE], air_near_texel(cell, 0), 0);
    if (key.z != 1u || key.x != air_near_cell_key(cell) || key.y != air_near_generation() || key.w == 0u)
        return false;
    listed_count = key.w;
    return true;
}

uint air_near_word(ivec3 cell, uint m)
{
    return texelFetch(lt2_uint[AIR_NEAR_IMAGE], air_near_texel(cell, 1 + int(m >> 2)), 0)[m & 3u];
}

// the rest's light at p (the lamps past the lists: lt/lt2_lights_air_near.comp), trilinear between the box cells'
// middles made for it, as power (rgb) and its luminance's direction (xyz) into toward; false where none about p is
bool air_near_rest(vec3 p, out vec3 power, out vec3 toward)
{
    power = toward = vec3(0.0);
    vec3 at = p / AIR_NEAR_CELL - 0.5;
    ivec3 base = ivec3(floor(at)), origin = air_near_origin();
    vec3 f = at - vec3(base);
    uint generation = air_near_generation();
    float total = 0.0;
    for (int k = 0; k < 8; k++)
    {
        ivec3 step = ivec3(k & 1, (k >> 1) & 1, k >> 2), cell = base + step;
        if (any(lessThan(cell, origin)) || any(greaterThanEqual(cell, origin + AIR_NEAR_SIDE)))
            continue;
        uvec4 key = texelFetch(lt2_uint[AIR_NEAR_IMAGE], air_near_texel(cell, 0), 0);
        if (key.z != 1u || key.x != air_near_cell_key(cell) || key.y != generation)
            continue;
        vec3 w3 = mix(vec3(1.0) - f, f, vec3(step));
        float w = w3.x * w3.y * w3.z;
        vec4 a = uintBitsToFloat(texelFetch(lt2_uint[AIR_NEAR_IMAGE], air_near_texel(cell, AIR_NEAR_REST), 0));
        vec4 b = uintBitsToFloat(texelFetch(lt2_uint[AIR_NEAR_IMAGE], air_near_texel(cell, AIR_NEAR_REST + 1), 0));
        power += w * a.rgb;
        toward += w * vec3(a.a, b.rg);
        total += w;
    }
    if (!(total > 1.0e-6))
        return false;
    power /= total;
    toward /= total;
    return true;
}

// lamp k's direct light at the point q, unshadowed, E / pi head on (no surface's cosine: a point of the air), and the
// unit toward it into d: a triangle lamp's radiance times the solid angle it fills from q over pi (Van Oosterom and
// Strackee 1983), none behind its lit side; lane D's still light by its own profile from its middle
vec3 air_lamp_light(uint lamp, vec3 q, out vec3 d)
{
    d = vec3(0.0, 0.0, 1.0);
    if (lamp >= lt2_bake_word(0u))
        return vec3(0.0);
    uint word = LT2_BAKE_LAMPS_AT + lamp * 16u;
    if (lt2_bake_word(word + 3u) != LT2_BAKE_LAMP_STILL)
    {
        vec4 w0 = lt2_bake_vec4(word), w1 = lt2_bake_vec4(word + 4u), w2 = lt2_bake_vec4(word + 8u),
            w3 = lt2_bake_vec4(word + 12u);
        vec3 normal = cross(w1.xyz, w2.xyz);
        if (!(dot(normal, q - w0.xyz) > 0.0))
            return vec3(0.0);
        // (a glow's fixture lights its mount about the glow, never straight in front of its face: lt2_lamps.glsl's
        // lt2_bake_lamp)
        if (lt2_bake_word(word + 3u) == LT2_BAKE_LAMP_FIXTURE)
        {
            vec3 rel = q - w0.xyz;
            float f2 = dot(normal, normal);
            float b1 = dot(cross(rel, w2.xyz), normal) / f2, b2 = dot(cross(w1.xyz, rel), normal) / f2;
            if (b1 >= 0.0 && b2 >= 0.0 && b1 + b2 <= 1.0)
                return vec3(0.0);
        }
        vec3 a = w0.xyz - q, b = a + w1.xyz, c = a + w2.xyz;
        float la = length(a), lb = length(b), lc = length(c);
        if (!(la > 1.0e-6 && lb > 1.0e-6 && lc > 1.0e-6))
            return vec3(0.0);
        float omega = 2.0 * atan(abs(dot(a, cross(b, c))), la * lb * lc + dot(a, b) * lc + dot(b, c) * la +
            dot(c, a) * lb);
        d = normalize(a + b + c);
        return max(w3.rgb, vec3(0.0)) * (omega / LT2_BAKE_PI);
    }
    uint which = lt2_bake_word(word + 4u);
    if (which >= lt2_still_count())
        return vec3(0.0);
    uint row = lt2_still_row(which);
    Lt2Light l = lt2_light_record(row);
    vec3 to = l.position.xyz - q;
    if (!(dot(to, to) > 1.0e-8))
        return vec3(0.0);
    d = normalize(to);
    return lt2_light_unshadowed(l, lt2_light_more(row), l.position.xyz, q, d, d);
}

#endif
