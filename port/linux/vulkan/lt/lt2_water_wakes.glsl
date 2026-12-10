// LT2_WATER_WAKES.GLSL
//
// Shared dispersive wave-packet evaluator for interactive water ripples and wakes
// (bipeds wading/splashing, vehicle twin V-wakes, grenade/projectile splashes).
//
// Reads the 1040-byte buffer transiently bound at LT2_BUFFER_OWN_REFLECT during
// water reflection (lt2_reflect_water.comp) and underwater transport
// (lt2_pt_water_under.comp):
//   words[0..3]               uvec4(count, 0, 0, 0)
//   words[4 + i*8 .. +7]      struct xgpu_world_rt_water_wake (32 bytes, std430):
//                               pos.xyz, age, radius_scale, strength, wave_speed, foam_bias
//
// Included after lt2_common.glsl.

#ifndef LT2_WATER_WAKES_GLSL
#define LT2_WATER_WAKES_GLSL

#define LT2_WATER_WAKES_MAX 32u

uint lt2_water_wakes_count()
{
    return min(lt2_buffers[LT2_BUFFER_OWN_REFLECT].words[0], LT2_WATER_WAKES_MAX);
}

void lt2_water_wakes_eval(vec3 p_water, out vec2 grad_xy, out float foam)
{
    grad_xy = vec2(0.0);
    foam = 0.0;
    uint n = lt2_water_wakes_count();
    if (n == 0u)
        return;

    for (uint i = 0u; i < n; ++i)
    {
        uint base = 4u + i * 8u;
        vec3 w_pos = vec3(
            uintBitsToFloat(lt2_buffers[LT2_BUFFER_OWN_REFLECT].words[base + 0u]),
            uintBitsToFloat(lt2_buffers[LT2_BUFFER_OWN_REFLECT].words[base + 1u]),
            uintBitsToFloat(lt2_buffers[LT2_BUFFER_OWN_REFLECT].words[base + 2u]));
        if (abs(p_water.z - w_pos.z) > 0.75)
            continue;

        float age = uintBitsToFloat(lt2_buffers[LT2_BUFFER_OWN_REFLECT].words[base + 3u]);
        float radius_scale = uintBitsToFloat(lt2_buffers[LT2_BUFFER_OWN_REFLECT].words[base + 4u]);
        float strength = uintBitsToFloat(lt2_buffers[LT2_BUFFER_OWN_REFLECT].words[base + 5u]);
        float wave_speed = uintBitsToFloat(lt2_buffers[LT2_BUFFER_OWN_REFLECT].words[base + 6u]);
        float foam_bias = uintBitsToFloat(lt2_buffers[LT2_BUFFER_OWN_REFLECT].words[base + 7u]);

        if (!(age >= 0.0 && age <= 3.5 && strength > 1.0e-4 && radius_scale > 1.0e-3))
            continue;

        vec2 dxy = p_water.xy - w_pos.xy;
        float r2 = dot(dxy, dxy);
        float r_front = age * wave_speed;
        float r_max = r_front + 2.5 * radius_scale;
        if (r2 > r_max * r_max || r2 < 1.0e-6)
            continue;

        float r = sqrt(r2);
        vec2 r_dir = dxy / r;
        float dr = r - r_front;

        // Asymmetric dispersive wave packet: crisp leading crest with trailing capillary ripples.
        float w_half = dr > 0.0 ? (0.48 * radius_scale) : ((0.95 + 0.35 * age) * radius_scale);
        float env_packet = exp(-(dr * dr) / max(w_half * w_half, 1.0e-4));
        float fade_t = exp(-age * 0.85) * smoothstep(3.5, 2.5, age);
        float spread = inversesqrt(1.0 + r / max(radius_scale * 0.75, 0.25));
        float inner_fade = smoothstep(0.02, 0.14 * radius_scale, r);
        float amp = strength * env_packet * fade_t * spread * inner_fade;
        if (amp < 1.0e-4)
            continue;

        // Dual harmonic radial slope (primary gravity ripple + trailing capillary harmonic).
        float k1 = 6.8 / max(radius_scale, 0.35);
        float phi1 = k1 * dr;
        float phi2 = phi1 * 1.85 + 0.85;
        float trail_w = smoothstep(0.35 * radius_scale, -0.45 * radius_scale, dr);
        float slope = -(sin(phi1) + 0.65 * sin(phi2) * trail_w);
        grad_xy += r_dir * (amp * slope);

        // Fresh whitewater foam crest focused along the leading ring and primary crests.
        float crest = pow(max(0.5 * (cos(phi1) + 1.0), 0.0), 3.0);
        float lead_focus = exp(-(dr * dr) / max(0.32 * radius_scale * radius_scale, 1.0e-4));
        float fresh_foam = exp(-age * 1.55);
        foam += foam_bias * strength * fresh_foam * spread * inner_fade *
            (0.65 * env_packet * crest + 0.45 * lead_focus);
    }

    // Soft-clamp combined slope so dense overlapping wakes never flip the surface normal.
    float g_len = length(grad_xy);
    if (g_len > 1.8)
        grad_xy *= 1.8 / g_len;
    foam = min(foam, 2.5);
}

#endif
