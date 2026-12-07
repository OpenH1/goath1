// LT2_LAMPS.GLSL
//
// lt2, lane C's interface (xgpu_vulkan_lt2.h, docs/lt2.md): the bake's lamps (the still lamps: the level's emissive
// triangles and lane D's still point, spot and panel lights) as the bake's buffer holds them, and a lamp's light at a
// point, for the bake's kernels (lt/lt2_bake.glsl) and lane D's air (lt/lt2_lights_air.comp, which lights its cells
// near the eye from them). Lane C owns it; others include it read-only, after lt2_common.glsl and lt2_lights.glsl.

#ifndef LT2_LAMPS_GLSL
#define LT2_LAMPS_GLSL

#include "lt2_lights.glsl"
// the lamps' buffer (xgpu_vulkan_lt2_bake.c's): its header (the lamps' count, the suns', the lamps' total power, the
// sky's lights'), LT2_BAKE_SUNS suns of 16 words (the light list's, for the disk cache's key alone: the kernels read
// lane D's suns, lt2_sun, so their visibilities are of lane F's suns in lane F's order), LT2_BAKE_SKY_MOST sky lights
// of 8 words (lt2_sky_tag.glsl), then the lamps (16
// words each: lt2_bake_lamp), then their alias table (2 words each: the chance a bucket keeps its own lamp, its alias)
#define LT2_BAKE_LAMPS_BUFFER (LT2_BUFFER_OWN_STILL + 1)
#define LT2_BAKE_LIST_BUFFER (LT2_BUFFER_OWN_STILL + 2)
// (LT2_BAKE_SUNS, LT2_BAKE_SKY_AT, LT2_BAKE_SKY_MOST and the sky's lights: lt2_sky_tag.glsl)
#include "lt2_sky_tag.glsl"
#define LT2_BAKE_LAMPS_AT (LT2_BAKE_SKY_AT + LT2_BAKE_SKY_MOST * 8u)
#define LT2_BAKE_LAMP_TRIANGLE 0u
// (a glow's fixture, xgpu_vulkan_lt2_bake.c's lt2_bake_glow_fixture: a triangle lamp that lights its mount about the
// glow, never the glow's own face: no point straight behind it, where the glow is drawn)
#define LT2_BAKE_LAMP_FIXTURE 1u
// (lane D's still light: its index in lane D's still list, word 4; lt/lt2_lights.glsl evaluates it)
#define LT2_BAKE_LAMP_STILL 3u
#ifndef LT2_BAKE_PI
#define LT2_BAKE_PI 3.14159265358979323846
#endif
// (lane D's still light's profile's floor where its emitter has no radius: 1 / d^2 no nearer than this, world units^2)
#define LT2_BAKE_LAMP_NEAREST2 0.0025

float lt2_lamps_luminance(vec3 c)
{
    return dot(c, vec3(0.2126, 0.7152, 0.0722));
}

// a point moved off a surface of normal n by its position's floating-point error alone (lt/e1.frag's offset_ray,
// Wachter and Binder 2019)
vec3 lt2_bake_offset(vec3 p, vec3 n)
{
    const float origin = 1.0 / 32.0, float_scale = 1.0 / 65536.0, int_scale = 256.0;
    ivec3 of_i = ivec3(int_scale * n);
    vec3 p_i = intBitsToFloat(floatBitsToInt(p) + ivec3(mix(vec3(of_i), vec3(-of_i), lessThan(p, vec3(0.0)))));
    return vec3(abs(p.x) < origin ? p.x + float_scale * n.x : p_i.x, abs(p.y) < origin ? p.y + float_scale * n.y : p_i.y,
        abs(p.z) < origin ? p.z + float_scale * n.z : p_i.z);
}

uint lt2_bake_word(uint at)
{
    return lt2_buffers[LT2_BAKE_LAMPS_BUFFER].words[at];
}

float lt2_bake_float(uint at)
{
    return uintBitsToFloat(lt2_buffers[LT2_BAKE_LAMPS_BUFFER].words[at]);
}

vec4 lt2_bake_vec4(uint at)
{
    return vec4(lt2_bake_float(at), lt2_bake_float(at + 1u), lt2_bake_float(at + 2u), lt2_bake_float(at + 3u));
}

// (lt/light_tree.glsl's triangle_draw: a point of a triangle drawn by the solid angle it fills seen from p where that
// is well defined (Arvo), xi made the point's area coordinates; its density over xi, 1 drawn by area)
#define LT2_SOLID_ANGLE_MIN 1.0e-3
#define LT2_SOLID_ANGLE_MAX 6.22
float lt2_bake_triangle_draw(vec3 c0, vec3 e1, vec3 e2, float area, vec3 p, inout vec2 xi)
{
    vec3 a = c0 - p, b = a + e1, c = a + e2;
    float la = length(a), lb = length(b), lc = length(c);
    if (la < 1.0e-5 || lb < 1.0e-5 || lc < 1.0e-5)
        return 1.0;
    a /= la;
    b /= lb;
    c /= lc;
    float triple = dot(a, cross(b, c));
    float omega = 2.0 * atan(abs(triple), 1.0 + dot(a, b) + dot(b, c) + dot(c, a));
    if (!(omega >= LT2_SOLID_ANGLE_MIN && omega <= LT2_SOLID_ANGLE_MAX))
        return 1.0;
    vec3 n_ab = cross(a, b), n_ac = cross(a, c), n_bc = cross(b, c);
    if (dot(n_ab, n_ab) < 1.0e-12 || dot(n_ac, n_ac) < 1.0e-12 || dot(n_bc, n_bc) < 1.0e-12)
        return 1.0;
    n_ab = normalize(n_ab);
    n_ac = normalize(n_ac);
    float alpha = acos(clamp(dot(n_ab, n_ac), -1.0, 1.0));
    float cos_c = dot(a, b), sin_alpha = sin(alpha);
    float part = xi.x * omega;
    float s = sin(part - alpha), t = cos(part - alpha);
    float u = t - cos(alpha), v = s + sin_alpha * cos_c;
    float q = clamp(((v * t - u * s) * cos(alpha) - v) / max((v * s + u * t) * sin_alpha, 1.0e-12), -1.0, 1.0);
    vec3 c_ortho = c - dot(c, a) * a;
    if (dot(c_ortho, c_ortho) < 1.0e-12)
        return 1.0;
    vec3 c2 = q * a + sqrt(max(1.0 - q * q, 0.0)) * normalize(c_ortho);
    float z = 1.0 - xi.y * (1.0 - dot(c2, b));
    vec3 c2_ortho = c2 - dot(c2, b) * b;
    if (dot(c2_ortho, c2_ortho) < 1.0e-12)
        return 1.0;
    vec3 d = z * b + sqrt(max(1.0 - z * z, 0.0)) * normalize(c2_ortho);
    vec3 normal = cross(e1, e2);
    float along = dot(d, normal);
    if (abs(along) < 1.0e-12)
        return 1.0;
    float hit = dot(c0 - p, normal) / along;
    if (!(hit > 0.0))
        return 1.0;
    vec3 rel = p + d * hit - c0;
    float area2 = dot(normal, normal);
    float b1 = clamp(dot(cross(rel, e2), normal) / area2, 0.0, 1.0);
    float b2 = clamp(dot(cross(e1, rel), normal) / area2, 0.0, 1.0);
    float sum = b1 + b2;
    if (sum > 1.0)
    {
        b1 /= sum;
        b2 /= sum;
        sum = 1.0;
    }
    xi = vec2(sum * sum, sum > 0.0 ? b2 / sum : 0.0);
    vec3 point = c0 + e1 * b1 + e2 * b2, to = point - p;
    float d2 = max(dot(to, to), 1.0e-12);
    float cos_light = abs(dot(normalize(normal), to)) * inversesqrt(d2);
    return area * cos_light / (omega * d2);
}

// lamp k's light at p (n: the normal the light is taken for; flat: the surface's own, whose side a ray leaves from),
// unshadowed, E / pi, for its point xi; its point (where the shadow ray ends) into y, and the density its point was
// drawn with into density (over area, a triangle's; 1 lane D's light's: its chance alone)
vec3 lt2_bake_lamp(uint k, vec3 p, vec3 n, vec3 flat_n, vec2 xi, out vec3 y, out float density, out float bound)
{
    uint at = LT2_BAKE_LAMPS_AT + k * 16u;
    vec4 w0 = lt2_bake_vec4(at), w1 = lt2_bake_vec4(at + 4u), w2 = lt2_bake_vec4(at + 8u),
        w3 = lt2_bake_vec4(at + 12u);
    uint kind = lt2_bake_word(at + 3u);
    y = w0.xyz;
    density = 1.0;
    // (the most light, E / pi's luminance, the lamp can give a point: a triangle its radiance's, all of a point's
    // hemisphere filled with it; lane D's its colour's by its profile's floor, 1 / max(d^2, r^2))
    bound = lt2_lamps_luminance(w3.rgb);
    if (kind == LT2_BAKE_LAMP_TRIANGLE || kind == LT2_BAKE_LAMP_FIXTURE)
    {
        vec3 e1 = w1.xyz, e2 = w2.xyz;
        float area = w1.w;
        // (a fixture's footprint: a point whose foot on its plane is inside it; lit there, a lit panel's bars and the
        // gaps between them were washed into one blob)
        if (kind == LT2_BAKE_LAMP_FIXTURE)
        {
            vec3 facing = cross(e1, e2), rel = p - w0.xyz;
            float f2 = dot(facing, facing);
            float b1 = dot(cross(rel, e2), facing) / max(f2, 1.0e-24), b2 = dot(cross(e1, rel), facing) / max(f2, 1.0e-24);
            if (f2 > 0.0 && b1 >= 0.0 && b2 >= 0.0 && b1 + b2 <= 1.0)
                return vec3(0.0);
        }
        float drawn = lt2_bake_triangle_draw(w0.xyz, e1, e2, area, p, xi);
        float s = sqrt(xi.x);
        y = w0.xyz + e1 * (s * (1.0 - xi.y)) + e2 * (s * xi.y);
        density = drawn / max(area, 1.0e-12);
        vec3 to = y - p;
        float d2 = dot(to, to);
        if (!(d2 > 0.0))
            return vec3(0.0);
        vec3 l = to * inversesqrt(d2), normal = normalize(cross(e1, e2));
        float emitting = dot(normal, -l), lit = dot(n, l);
        if (emitting <= 0.0 || lit <= 0.0 || dot(flat_n, l) <= 0.0)
            return vec3(0.0);
        y = lt2_bake_offset(y, normal);
        return w3.rgb * (emitting * lit / (LT2_BAKE_PI * d2));
    }
    // (lane D's still light, by its own functions: a point of its emitter, its light there; drawn by its chance alone)
    uint index = lt2_bake_word(at + 4u);
    if (index >= lt2_still_count())
        return vec3(0.0);
    uint row = lt2_still_row(index);
    Lt2Light light = lt2_light_record(row);
    Lt2LightMore more = lt2_light_more(row);
    bound = lt2_lamps_luminance(light.colour.rgb) / max(light.extent.x * light.extent.x, LT2_BAKE_LAMP_NEAREST2);
    y = lt2_light_point(light, more, light.position.xyz, p, xi);
    vec3 to = y - p;
    if (!(dot(to, to) > 1.0e-8) || dot(flat_n, to) <= 0.0)
        return vec3(0.0);
    return lt2_light_unshadowed(light, more, y, p, n, n);
}

#endif
