// SKY_PLANET.FRAG
//
// 4K procedural atmospheric planets, moons & Halo ring across all levels (F8 #8):
// Replaces Halo CE's low-resolution 2001 DXT planet/moon billboards & spheres
// with analytic sub-pixel AA spheres, 5-octave domain-warped gas-giant zonal
// cloud bands + Rayleigh atmospheric Fresnel rim & outer limb halo (Threshold),
// 3-octave 3D Worley impact craters + FBM regolith + Lommel-Seeliger lunar
// shading (Basis), and seamless periodic 3D-cylinder procedural Halo ring detail
// (continents, ridged mountains, alpine snowcaps, ocean bathymetry & glint,
// multi-octave wispy cloud decks, and Forerunner alloy rim plating), anchored
// faithfully to a smooth 4-tap cubic reconstruction of stage0's original color
// palette, daytime atmospheric veil, and alpha.
// Compiled offline by tools/vulkan_lt_shaders.py; bound by xgpu_vulkan_stream.c.
#version 460

layout(set = 0, binding = 1, std140) uniform Draw
{
    layout(offset = 40) float alpha_reference;
    layout(offset = 48) vec4 ps_c0[8];
    vec4 ps_c1[8];
    vec4 ps_final_c0;
    vec4 ps_final_c1;
    vec4 fog_color;
    vec4 fog_parameters;
    layout(offset = 496) vec4 texture_scale[4];
    layout(offset = 1520) vec4 material;
    vec4 material_view;
} draw;

layout(set = 1, binding = 0) uniform sampler2D stage0;
layout(set = 1, binding = 1) uniform sampler2D stage1;

layout(location = 0) in vec4 d0;
layout(location = 1) in vec4 d1;
layout(location = 2) in vec4 t0;
layout(location = 3) in vec4 t1;
layout(location = 4) in vec4 t2;
layout(location = 5) in vec4 t3;
layout(location = 6) in float fog_in;

layout(location = 0) out vec4 frag_color;

vec2 projected(vec4 t)
{
    return t.xy / (t.w != 0.0 ? t.w : 1.0);
}

bool alpha_passes(uint function, float alpha, float reference)
{
    float value = floor(clamp(alpha, 0.0, 1.0) * 255.0 + 0.5);
    if (function == 1u)
        return false;
    if (function == 2u)
        return value < reference;
    if (function == 3u)
        return value == reference;
    if (function == 4u)
        return value <= reference;
    if (function == 5u)
        return value > reference;
    if (function == 6u)
        return value != reference;
    if (function == 7u)
        return value >= reference;
    return true;
}

// 4-tap bilinear-hardware cubic B-spline reconstruction of stage0:
// erases 2001 4x4 DXT blocks and bilinear diamonds while anchoring faithfully
// to Halo CE's original palette, daytime atmospheric veil, and alpha.
vec4 sample_cubic(sampler2D tex, vec2 uv)
{
    vec2 tex_size = vec2(max(textureSize(tex, 0), ivec2(1)));
    vec2 inv_size = 1.0 / tex_size;
    vec2 tc = uv * tex_size - 0.5;
    vec2 f = fract(tc);
    vec2 f2 = f * f;
    vec2 f3 = f2 * f;

    vec2 w0 = (1.0 / 6.0) * (-f3 + 3.0 * f2 - 3.0 * f + 1.0);
    vec2 w1 = (1.0 / 6.0) * (3.0 * f3 - 6.0 * f2 + 4.0);
    vec2 w2 = (1.0 / 6.0) * (-3.0 * f3 + 3.0 * f2 + 3.0 * f + 1.0);
    vec2 w3 = (1.0 / 6.0) * f3;

    vec2 g0 = w0 + w1;
    vec2 g1 = w2 + w3;
    vec2 h0 = (w1 / max(g0, vec2(1.0e-5))) - 1.0;
    vec2 h1 = (w3 / max(g1, vec2(1.0e-5))) + 1.0;

    vec2 base = floor(tc) + 0.5;
    vec2 uv00 = (base + vec2(h0.x, h0.y)) * inv_size;
    vec2 uv10 = (base + vec2(h1.x, h0.y)) * inv_size;
    vec2 uv01 = (base + vec2(h0.x, h1.y)) * inv_size;
    vec2 uv11 = (base + vec2(h1.x, h1.y)) * inv_size;

    vec4 c00 = texture(tex, uv00);
    vec4 c10 = texture(tex, uv10);
    vec4 c01 = texture(tex, uv01);
    vec4 c11 = texture(tex, uv11);
    return mix(mix(c00, c10, g1.x), mix(c01, c11, g1.x), g1.y);
}

// ---------- seam-free 3D hash, value noise, FBM & Worley craters

vec3 hash33(vec3 p)
{
    p = fract(p * vec3(0.1031, 0.1030, 0.0973));
    p += dot(p, p.yxz + 33.33);
    return fract((p.xxy + p.yxx) * p.zyx);
}

float hash31(vec3 p)
{
    p = fract(p * 0.1031);
    p += dot(p, p.zyx + 31.32);
    return fract((p.x + p.y) * p.z);
}

float vnoise3(vec3 p)
{
    vec3 i = floor(p);
    vec3 f = fract(p);
    vec3 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);

    float n000 = hash31(i + vec3(0.0, 0.0, 0.0));
    float n100 = hash31(i + vec3(1.0, 0.0, 0.0));
    float n010 = hash31(i + vec3(0.0, 1.0, 0.0));
    float n110 = hash31(i + vec3(1.0, 1.0, 0.0));
    float n001 = hash31(i + vec3(0.0, 0.0, 1.0));
    float n101 = hash31(i + vec3(1.0, 0.0, 1.0));
    float n011 = hash31(i + vec3(0.0, 1.0, 1.0));
    float n111 = hash31(i + vec3(1.0, 1.0, 1.0));

    float nx00 = mix(n000, n100, u.x);
    float nx10 = mix(n010, n110, u.x);
    float nx01 = mix(n001, n101, u.x);
    float nx11 = mix(n011, n111, u.x);
    return mix(mix(nx00, nx10, u.y), mix(nx01, nx11, u.y), u.z);
}

float fbm3(vec3 p, int octaves)
{
    float sum = 0.0;
    float amp = 0.5;
    float norm = 0.0;
    for (int k = 0; k < octaves; k++)
    {
        sum += amp * vnoise3(p);
        norm += amp;
        p = p * 2.03 + vec3(17.13, 31.41, 11.79);
        amp *= 0.5;
    }
    return sum / max(norm, 1.0e-5);
}

float ridged_fbm3(vec3 p, int octaves)
{
    float sum = 0.0;
    float amp = 0.5;
    float norm = 0.0;
    for (int k = 0; k < octaves; k++)
    {
        float n = 1.0 - abs(vnoise3(p) * 2.0 - 1.0);
        sum += amp * (n * n);
        norm += amp;
        p = p * 2.07 + vec3(13.71, 27.19, 9.43);
        amp *= 0.5;
    }
    return sum / max(norm, 1.0e-5);
}

// Single-octave 3D Worley crater elevation: sunken bowl + sharp raised rim + subtle ejecta apron
float crater_layer(vec3 p, float scale)
{
    vec3 sp = p * scale;
    vec3 cell = floor(sp);
    vec3 frac_p = fract(sp);
    float min_d2 = 4.0;
    float best_r = 0.35;
    float best_present = 0.0;

    for (int dz = -1; dz <= 1; dz++)
    {
        for (int dy = -1; dy <= 1; dy++)
        {
            for (int dx = -1; dx <= 1; dx++)
            {
                vec3 neighbor = vec3(float(dx), float(dy), float(dz));
                vec3 rnd = hash33(cell + neighbor);
                vec3 offset = neighbor + rnd * 0.78 + 0.11 - frac_p;
                float d2 = dot(offset, offset);
                if (d2 < min_d2)
                {
                    min_d2 = d2;
                    best_r = mix(0.20, 0.44, rnd.z);
                    best_present = step(0.22, rnd.x);
                }
            }
        }
    }

    if (best_present < 0.5)
        return 0.0;

    float d = sqrt(min_d2);
    float x = d / best_r;
    // Parabolic crater bowl inside x < 1
    float bowl = (x < 1.0) ? (x * x - 1.0) : 0.0;
    // Sharp raised rim right around x == 1.0
    float rt = (x - 1.02) / 0.19;
    float rim = exp(-(rt * rt)) * 0.42;
    // Subtle outer ejecta apron
    float ejecta = exp(-max(0.0, x - 1.0) * 3.8) * smoothstep(0.95, 1.08, x) * 0.14;
    return bowl * 0.78 + rim + ejecta;
}

float moon_height(vec3 p)
{
    float h = 0.0;
    h += crater_layer(p + vec3(2.3, 1.7, 0.9), 2.8) * 0.55;
    h += crater_layer(p + vec3(7.1, 4.3, 5.2), 6.2) * 0.30;
    h += crater_layer(p + vec3(13.4, 9.8, 3.1), 13.5) * 0.15;
    float regolith = fbm3(p * 4.5 + vec3(3.1, 1.9, 5.7), 4) - 0.5;
    float micro = fbm3(p * 19.0 + vec3(9.2, 6.4, 2.8), 3) - 0.5;
    return h + regolith * 0.32 + micro * 0.08;
}

vec3 eval_gas_giant(vec3 N, vec3 sun_dir, float band_angle, float z, float r, vec2 p_disc,
                    bool is_disc, bool is_space, float edge_fade, vec4 orig_smooth, out float out_alpha)
{
    // Rotate sphere normal by -band_angle so zonal bands align with the original bitmap tilt
    float ca = cos(-band_angle);
    float sa = sin(-band_angle);
    vec3 R = vec3(ca * N.x - sa * N.y, sa * N.x + ca * N.y, N.z);

    // 5-octave 3D domain-warped zonal cloud bands stretched 4:1 longitudinally
    vec3 q_base = vec3(R.x * 1.45, R.y * 5.80, R.z * 1.45);
    float jet_shear = (fbm3(q_base * 0.75 + vec3(1.3, 4.7, 2.1), 3) - 0.5) * 0.85;
    vec3 warp1 = vec3(
        fbm3(q_base + vec3(jet_shear, 0.0, 2.4), 4) - 0.5,
        (fbm3(q_base * 1.35 + vec3(5.2, 1.7, 8.3), 4) - 0.5) * 0.42,
        fbm3(q_base + vec3(3.9, 6.1, jet_shear), 4) - 0.5
    );
    vec3 q_warped = q_base + warp1 * vec3(1.15, 0.52, 1.15);
    float bands_macro = fbm3(vec3(q_warped.x * 0.65, q_warped.y * 1.45, q_warped.z * 0.65), 5);
    float bands_wisps = fbm3(vec3(q_warped.x * 2.40, q_warped.y * 4.20, q_warped.z * 2.40) + vec3(4.1, 2.7, 6.3), 4);
    float lat_stripes = 0.5 + 0.5 * sin((R.y * 15.5 + warp1.y * 3.8 + bands_macro * 2.2));
    float cloud_pattern = mix(bands_macro, lat_stripes, 0.34) * 0.72 + bands_wisps * 0.28;

    // Subtle anticyclonic storm oval on the sunlit hemisphere
    vec3 storm_center = normalize(vec3(0.28 * sign(sun_dir.x + 0.01), -0.18, 0.94));
    vec3 storm_delta = R - storm_center;
    float storm_dist = length(vec2(storm_delta.x * 1.7, storm_delta.y * 3.4)) + abs(storm_delta.z) * 1.5;
    float storm_oval = exp(-storm_dist * storm_dist * 14.0);
    float storm_swirl = fbm3(R * 12.0 + vec3(storm_delta.y * 6.0, -storm_delta.x * 6.0, 1.0), 3);
    cloud_pattern = mix(cloud_pattern, 0.68 + (storm_swirl - 0.5) * 0.35, storm_oval * 0.55);

    // Phase lighting & atmospheric limb darkening
    float ndl = dot(N, sun_dir);
    float lit_soft = smoothstep(-0.18, 0.26, ndl);
    float phase_arg = clamp((ndl + 0.14) / 1.14, 0.0, 1.0);
    float phase_diffuse = (phase_arg > 1.0e-5) ? pow(phase_arg, 0.72) : 0.0;
    float limb_dark = is_disc ? mix(0.68, 1.0, pow(max(clamp(z, 0.0, 1.0), 1.0e-5), 0.42)) : 1.0;

    // Anchor faithfully to orig_smooth's palette & daytime sky veil
    float orig_lum = dot(orig_smooth.rgb, vec3(0.2126, 0.7152, 0.0722));
    float detail_mod = mix(0.72, 1.32, clamp(cloud_pattern, 0.0, 1.0));
    // Warm golden-ochre belt vs cool pale-ivory/cyan zone subtle tinting
    vec3 zone_tint = mix(vec3(1.07, 0.98, 0.91), vec3(0.94, 1.02, 1.08), smoothstep(0.30, 0.72, cloud_pattern));
    // Modulate strongly on sunlit hemisphere while preserving daytime sky-veil luminance on shadow side
    float detail_weight = lit_soft * smoothstep(0.02, 0.16, orig_lum + 0.04);
    vec3 surface = orig_smooth.rgb * mix(vec3(1.0), detail_mod * zone_tint, detail_weight * 0.76);
    // Preserve daytime sky-veil lift while sculpting crisp 3D terminator and subtle limb shading
    surface *= mix(1.0, (0.90 + 0.22 * phase_diffuse) * mix(0.84, 1.0, limb_dark), detail_weight * 0.42);
    if (!is_space)
    {
        // Keep the shadowed hemisphere blended naturally into Halo's daytime atmospheric veil
        float shadow_veil = (1.0 - lit_soft) * 0.12;
        surface = mix(surface, max(surface, orig_smooth.rgb * 1.12), shadow_veil);
    }

    if (is_space)
    {
        // Space/night sky: deep crisp night side with subtle ambient floor
        float space_shadow = mix(0.06, 1.0, lit_soft);
        surface *= mix(1.0, space_shadow, 0.55);
    }

    // Crisp Rayleigh atmospheric inner Fresnel rim & outer limb halo weighted toward sunlit limb
    vec3 rayleigh_tint = is_space ?
        mix(vec3(0.45, 0.68, 1.0), normalize(orig_smooth.rgb + vec3(0.15, 0.20, 0.28)), 0.35) :
        mix(vec3(0.54, 0.78, 1.0), normalize(orig_smooth.rgb + vec3(0.18, 0.26, 0.36)), 0.28);

    vec3 col = surface;
    float alpha = orig_smooth.a;

    if (is_disc)
    {
        float aa = clamp(fwidth(r), 0.001, 0.06);
        float disc_mask = 1.0 - smoothstep(1.0 - aa, 1.0 + aa, r);
        float sun_rim_w = smoothstep(-0.22, 0.50, ndl);
        float rim_base = max(1.0 - clamp(z, 0.0, 1.0), 1.0e-5);
        float inner_rim = pow(rim_base, 3.0) * sun_rim_w * (is_space ? 0.56 : 0.42);

        vec2 limb_dir = (r > 1.0e-4) ? (p_disc / r) : vec2(1.0, 0.0);
        float outer_sun_w = smoothstep(-0.28, 0.52, dot(vec3(limb_dir, 0.0), sun_dir));
        float outer_halo = exp(-max(0.0, r - 1.0) * 13.0) * smoothstep(1.18, 0.995, r) *
                           (1.0 - disc_mask) * outer_sun_w * edge_fade * (is_space ? 0.40 : 0.26);

        col = (surface + rayleigh_tint * inner_rim) * disc_mask + rayleigh_tint * outer_halo;
        // Preserve original alpha inside disc with crisp AA edge, plus soft halo alpha outside
        float disc_alpha = mix(orig_smooth.a, 1.0, smoothstep(0.75, 0.92, orig_smooth.a)) * disc_mask;
        alpha = max(disc_alpha, outer_halo * 0.85);
    }

    out_alpha = clamp(alpha, 0.0, 1.0);
    return max(col, vec3(0.0));
}

vec3 eval_rocky_moon(vec3 N, vec3 sun_dir, float seed, float z, float r,
                     bool is_disc, bool is_space, vec4 orig_smooth, out float out_alpha)
{
    // Deterministic 3D orientation from moon seed
    float sa = sin(seed * 0.73), ca = cos(seed * 0.73);
    float sb = sin(seed * 0.41), cb = cos(seed * 0.41);
    vec3 P = vec3(ca * N.x - sa * N.z, N.y, sa * N.x + ca * N.z);
    P = vec3(P.x, cb * P.y - sb * P.z, sb * P.y + cb * P.z);

    // Orthonormal tangent frame on the sphere for finite-difference crater normals
    vec3 up_ref = abs(N.y) < 0.95 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
    vec3 T = normalize(cross(up_ref, N));
    vec3 B = cross(N, T);
    vec3 T_rot = vec3(ca * T.x - sa * T.z, T.y, sa * T.x + ca * T.z);
    T_rot = vec3(T_rot.x, cb * T_rot.y - sb * T_rot.z, sb * T_rot.y + cb * T_rot.z);
    vec3 B_rot = vec3(ca * B.x - sa * B.z, B.y, sa * B.x + ca * B.z);
    B_rot = vec3(B_rot.x, cb * B_rot.y - sb * B_rot.z, sb * B_rot.y + cb * B_rot.z);

    const float eps = 0.0045;
    float h0 = moon_height(P);
    float hx = moon_height(normalize(P + T_rot * eps));
    float hy = moon_height(normalize(P + B_rot * eps));
    float dhdx = (hx - h0) / eps;
    float dhdy = (hy - h0) / eps;

    float bump_strength = 0.11;
    vec3 N_pert = normalize(N - (dhdx * T + dhdy * B) * bump_strength);

    // Basaltic maria (darker plains) vs highland regolith albedo variation
    float maria = smoothstep(0.36, 0.66, fbm3(P * 2.2 + vec3(4.2, 7.9, 1.5), 4));
    float regolith_grain = fbm3(P * 11.0 + vec3(2.1, 8.3, 6.4), 4);
    float albedo_var = mix(0.82, 1.16, maria) * mix(0.90, 1.10, regolith_grain);
    // Subtle brightening on crater rims
    albedo_var *= clamp(1.0 + h0 * 0.14, 0.84, 1.18);

    // Physical Lommel-Seeliger lunar shading: craters pop crisply along the crescent terminator
    float mu0_macro = max(dot(N, sun_dir), 0.0);
    float mu0 = max(dot(N_pert, sun_dir), 0.0);
    float mu = max(N_pert.z, 0.06);
    float ls_pert = (mu0 > 0.0) ? (2.0 * mu0 / (mu0 + mu)) : 0.0;
    float ls_macro = (mu0_macro > 0.0) ? (2.0 * mu0_macro / (mu0_macro + max(N.z, 0.06))) : 0.0;
    float terminator = smoothstep(-0.08, 0.15, dot(N, sun_dir));
    // Relative crater relief ratio around the smooth sphere's Lommel-Seeliger lighting
    float crater_relief = (ls_macro > 0.03) ? clamp(ls_pert / ls_macro, 0.38, 1.68) : (0.55 + 0.45 * ls_pert);

    float orig_lum = dot(orig_smooth.rgb, vec3(0.2126, 0.7152, 0.0722));
    float lit_weight = terminator * smoothstep(0.015, 0.14, orig_lum + 0.03);
    vec3 surface = orig_smooth.rgb * mix(1.0, albedo_var * mix(1.0, crater_relief, 0.72), lit_weight * 0.78);

    if (is_space)
    {
        float space_shadow = mix(0.04, 1.0, terminator);
        surface *= mix(1.0, space_shadow, 0.50);
    }

    vec3 col = surface;
    float alpha = orig_smooth.a;
    if (is_disc)
    {
        float aa = clamp(fwidth(r), 0.001, 0.06);
        float disc_mask = 1.0 - smoothstep(1.0 - aa, 1.0 + aa, r);
        col = surface * disc_mask;
        alpha = mix(orig_smooth.a, 1.0, smoothstep(0.75, 0.92, orig_smooth.a)) * disc_mask;
    }

    out_alpha = clamp(alpha, 0.0, 1.0);
    return max(col, vec3(0.0));
}

// 4K procedural Halo ring detail (base_kind == 5u):
// Uses seamless periodic 3D cylinder coordinates (cos(u*2pi), sin(u*2pi), v) so
// tiling along the ring circumference NEVER produces a UV seam at u = 0/1.
// Drives continents/mountains/forests, ocean bathymetry & wave micro-glint,
// multi-octave wispy cloud decks, and Forerunner metallic rim plating strictly
// from orig_smooth.rgb's local biome cues while preserving exact alpha and
// every level's atmospheric haze and lighting.
vec3 eval_halo_ring(vec2 uv0, vec3 ring_geom, vec4 ring_stats, bool is_space,
                    vec4 orig_smooth, out float out_alpha)
{
    const float TWO_PI = 6.28318530718;

    bool is_vert = (ring_geom.x > 0.5);
    float band_min = clamp(ring_geom.y, 0.0, 0.90);
    float band_max = clamp(ring_geom.z, band_min + 0.08, 1.0);
    float band_span = max(band_max - band_min, 0.08);
    float aspect = clamp(ring_stats.x, 0.5, 16.0);
    float mean_lum = clamp(ring_stats.z, 0.06, 0.95);
    float seed = ring_stats.w;

    float u_along = is_vert ? uv0.y : uv0.x;
    float v_raw   = is_vert ? uv0.x : uv0.y;
    float v_unit  = (v_raw >= -0.02 && v_raw <= 1.02) ? clamp(v_raw, 0.0, 1.0) : fract(v_raw);
    float v_band  = clamp((v_unit - band_min) / band_span, 0.0, 1.0);

    // Continuous unwrapped screen-space derivatives for alias-free distance band-limiting
    float fw_u = fwidth(u_along) * aspect;
    float fw_v = fwidth(v_raw) / band_span;
    float pixel_fp = max(fw_u, fw_v);
    float detail_mid   = 1.0 - smoothstep(0.015, 0.085, pixel_fp);
    float detail_fine  = 1.0 - smoothstep(0.004, 0.026, pixel_fp);
    float detail_micro = 1.0 - smoothstep(0.0014, 0.010, pixel_fp);

    // Seam-free 3D periodic cylinder mapping with isotropic physical ring scale
    float ang = u_along * TWO_PI;
    float ca = cos(ang);
    float sa = sin(ang);
    float cyl_r = aspect / TWO_PI;
    vec3 P_cyl = vec3(ca * cyl_r, sa * cyl_r, v_band);
    vec3 T_u = vec3(-sa, ca, 0.0);
    vec3 T_v = vec3(0.0, 0.0, 1.0);
    vec3 seed_off = vec3(seed * 0.37, seed * 0.61, seed * 0.23);

    // Local biome cues strictly derived from orig_smooth.rgb + band edge proximity
    vec3 base_rgb = orig_smooth.rgb;
    float orig_lum = dot(base_rgb, vec3(0.2126, 0.7152, 0.0722));
    float cmax = max(base_rgb.r, max(base_rgb.g, base_rgb.b));
    float cmin = min(base_rgb.r, min(base_rgb.g, base_rgb.b));
    float sat = (cmax - cmin) / max(cmax, 1.0e-4);

    float edge_dist = min(v_band, 1.0 - v_band);
    float edge_rim = 1.0 - smoothstep(0.04, 0.14, edge_dist);
    float is_achromatic = 1.0 - smoothstep(0.06, 0.24, sat);
    float is_dark_hull = (1.0 - smoothstep(mean_lum * 0.45, mean_lum * 0.95, orig_lum)) *
                         (1.0 - smoothstep(0.10, 0.34, sat));
    float hull_color = clamp(is_achromatic * (1.0 - smoothstep(0.68, 0.88, orig_lum)) +
                             is_dark_hull * 0.65, 0.0, 1.0);
    float metal_w = clamp(max(edge_rim * 0.85, hull_color * (is_space ? 0.92 : 0.72)), 0.0, 1.0);

    float bright_rel = smoothstep(max(mean_lum * 0.95, 0.38), max(mean_lum * 1.45, 0.72), orig_lum);
    float cloud_w = bright_rel * (1.0 - smoothstep(0.14, 0.42, sat)) * (1.0 - edge_rim * 0.85);

    float green_excess = (base_rgb.g - base_rgb.b) / max(cmax, 0.12);
    float warm_excess  = (max(base_rgb.r, base_rgb.g) - base_rgb.b) / max(cmax, 0.12);
    float land_cue = smoothstep(-0.04, 0.14, max(green_excess, warm_excess * 0.85));
    float land_w = land_cue * (1.0 - cloud_w * 0.85) * (1.0 - metal_w * 0.90);

    float blue_excess = (base_rgb.b - base_rgb.r) / max(cmax, 0.12);
    float blue_over_g = (base_rgb.b - base_rgb.g) / max(cmax, 0.12);
    float water_cue = smoothstep(0.04, 0.22, blue_excess) *
                      smoothstep(-0.02, 0.14, blue_over_g + blue_excess * 0.35);
    float water_w = water_cue * (1.0 - cloud_w * 0.85) * (1.0 - metal_w * 0.90) * (1.0 - land_w);

    float vis_gate = smoothstep(0.015, 0.12, orig_lum) * smoothstep(0.04, 0.30, orig_smooth.a);
    float contrast_scale = is_space ? 1.0 : 0.84;

    // 1. Continents: domain-warped ridged mountain spines, slope relief, forest canopy & alpine snowcaps
    vec3 P_land = P_cyl * 4.6 + seed_off;
    vec3 w_land = vec3(
        fbm3(P_land * 0.62, 3),
        fbm3(P_land * 0.62 + vec3(5.3, 2.1, 7.9), 3),
        fbm3(P_land * 0.62 + vec3(11.4, 8.7, 3.2), 3)
    ) - 0.5;
    vec3 P_ridge = P_land * 1.18 + w_land * 0.85;
    float ridge_macro = ridged_fbm3(P_ridge, 4);
    float ridge_fine  = ridged_fbm3(P_land * 3.85 + w_land * 0.45, 3);
    float canopy_micro = fbm3(P_land * 12.5 + vec3(3.1, 7.4, 2.2), 3);

    float slope_u = ridged_fbm3(P_ridge + T_u * 0.035, 3) - ridge_macro;
    float slope_v = ridged_fbm3(P_ridge + T_v * 0.035, 3) - ridge_macro;
    float mtn_shade = clamp(1.0 + (slope_u * 1.65 + slope_v * 1.10) * detail_mid, 0.74, 1.30);

    float elev = mix(ridge_macro, ridge_macro * 0.72 + ridge_fine * 0.28, detail_fine);
    float land_mod = mix(0.84, 1.20, elev) * mix(1.0, mix(0.90, 1.12, canopy_micro), detail_micro) * mtn_shade;
    vec3 land_tint = mix(vec3(0.94, 1.04, 0.94), vec3(1.06, 1.02, 0.96), smoothstep(0.38, 0.76, elev));
    vec3 land_col = base_rgb * mix(vec3(1.0), land_mod * land_tint, 0.68 * detail_mid * contrast_scale);
    // Subtle sunlit alpine snowcaps on sharpest high-elevation mountain crests
    float snow_cap = smoothstep(0.68, 0.90, elev) * detail_fine * vis_gate * (is_space ? 0.20 : 0.14);
    vec3 snow_tint = mix(vec3(0.88, 0.93, 1.0), base_rgb * 1.45 + vec3(0.18), 0.35);
    land_col = mix(land_col, max(land_col, snow_tint * max(orig_lum * 1.45, 0.45)), snow_cap);

    // 2. Oceans: coastal shelf bathymetry & subtle sunlight wave micro-glint
    float bath = fbm3(P_cyl * 3.4 + seed_off + vec3(4.1, 9.2, 1.7), 3);
    float swell = fbm3(P_cyl * 10.5 + seed_off + vec3(8.3, 2.7, 5.1), 3);
    float glint_n = vnoise3(P_cyl * 38.0 + seed_off + vec3(1.9, 6.3, 4.4));
    float glint = pow(max(clamp(glint_n, 0.0, 1.0), 1.0e-5), 6.0) *
                  smoothstep(0.45, 0.85, swell) * detail_micro * vis_gate * (is_space ? 0.18 : 0.12);
    float water_mod = mix(0.88, 1.14, bath * 0.65 + swell * 0.35);
    vec3 shelf_tint = mix(vec3(0.92, 0.97, 1.06), vec3(0.92, 1.06, 1.04), smoothstep(0.42, 0.78, bath));
    vec3 water_col = base_rgb * mix(vec3(1.0), water_mod * shelf_tint, 0.52 * detail_mid * contrast_scale);
    water_col += vec3(0.84, 0.92, 1.0) * glint * max(orig_lum * 1.15, 0.25);

    // 3. Multi-octave wispy cloud decks stretched gently along ring trade winds
    vec3 P_cloud = vec3(P_cyl.x * 2.6, P_cyl.y * 2.6, P_cyl.z * 5.2) + seed_off * 1.3 + vec3(2.9, 6.1, 1.4);
    vec3 cw = vec3(
        fbm3(P_cloud * 0.72, 3),
        fbm3(P_cloud * 0.72 + vec3(4.7, 1.3, 8.1), 3),
        fbm3(P_cloud * 0.72 + vec3(9.2, 5.5, 2.6), 3)
    ) - 0.5;
    float cloud_macro = fbm3(P_cloud + cw * 1.15, 4);
    float cloud_wisp  = fbm3(P_cloud * 3.1 + cw * 0.65 + vec3(3.3, 7.1, 5.2), 3);
    float cloud_shape = mix(cloud_macro, cloud_wisp, 0.36 * detail_fine);
    float cloud_mod = mix(0.84, 1.18, smoothstep(0.22, 0.82, cloud_shape));
    vec3 cloud_col = base_rgb * mix(1.0, cloud_mod, 0.64 * detail_mid * contrast_scale);
    float cloud_crest = smoothstep(0.64, 0.88, cloud_shape) * detail_fine * vis_gate * (is_space ? 0.14 : 0.09);
    cloud_col += vec3(0.94, 0.97, 1.0) * cloud_crest * max(orig_lum, 0.35);

    // 4. Forerunner metallic rim walls & outer alloy hull plating (integer-periodic in u_along!)
    float N_u = max(8.0, floor(aspect * 8.0 + 0.5));
    float N_v = 8.0;
    float pu = u_along * N_u;
    float pv = v_band * N_v;
    float fu = fract(pu);
    float fv = fract(pv);
    float seam_u = min(fu, 1.0 - fu);
    float seam_v = min(fv, 1.0 - fv);
    float w_u = max(0.032, fwidth(u_along * N_u) * 1.35);
    float w_v = max(0.032, (fwidth(v_raw) / band_span) * N_v * 1.35);
    float groove_major = max(1.0 - smoothstep(0.0, w_u, seam_u),
                             1.0 - smoothstep(0.0, w_v, seam_v)) * detail_mid;

    // Secondary finer Forerunner micro-rib grid
    float pu2 = u_along * (N_u * 2.0);
    float pv2 = v_band * (N_v * 2.0);
    float seam_u2 = min(fract(pu2), 1.0 - fract(pu2));
    float seam_v2 = min(fract(pv2), 1.0 - fract(pv2));
    float w_u2 = max(0.040, fwidth(pu2) * 1.35);
    float w_v2 = max(0.040, (fwidth(v_raw) / band_span) * (N_v * 2.0) * 1.35);
    float groove_minor = max(1.0 - smoothstep(0.0, w_u2, seam_u2),
                             1.0 - smoothstep(0.0, w_v2, seam_v2)) * detail_fine * 0.45;

    float cell_u = mod(floor(pu), N_u);
    float cell_v = floor(pv);
    float panel_rnd = hash31(vec3(cell_u, cell_v, floor(seed) + 17.0));
    float titanium_grain = vnoise3(P_cyl * 28.0 + seed_off + vec3(6.7, 2.3, 9.1));
    float panel_var = mix(0.88, 1.12, panel_rnd) * mix(1.0, mix(0.95, 1.05, titanium_grain), detail_micro);
    float groove_dark = 1.0 - clamp(groove_major * 0.34 + groove_minor * 0.18, 0.0, 0.46);

    // Subtle Forerunner containment wall bevel along the inner/outer edges of the ribbon
    float lip_t = (edge_dist - 0.036) / 0.022;
    float drop_t = (edge_dist - 0.088) / 0.024;
    float wall_lip = exp(-(lip_t * lip_t)) * detail_mid;
    float wall_drop = exp(-(drop_t * drop_t)) * detail_mid;
    float metal_mod = panel_var * groove_dark * (1.0 - wall_drop * 0.16);
    vec3 alloy_tint = mix(vec3(0.95, 0.98, 1.04), vec3(1.02, 1.03, 1.05), panel_rnd);
    vec3 metal_col = base_rgb * mix(vec3(1.0), metal_mod * alloy_tint, 0.78 * contrast_scale);

    float panel_spec = (smoothstep(0.62, 0.96, panel_rnd) * (1.0 - groove_major) * 0.09 +
                        wall_lip * 0.16) * detail_mid * vis_gate * (is_space ? 1.25 : 0.85);
    metal_col += vec3(0.82, 0.90, 1.0) * panel_spec * max(orig_lum * 1.15, 0.22);

    // Smoothly blend biome responses without hard transitions
    float bio_grain = fbm3(P_cyl * 7.5 + seed_off + vec3(1.4, 8.9, 4.3), 3);
    vec3 neutral_col = base_rgb * mix(1.0, mix(0.91, 1.09, bio_grain), 0.55 * detail_mid * contrast_scale);

    float w_sum = land_w + water_w + cloud_w + metal_w;
    vec3 col;
    if (w_sum > 1.0)
    {
        float inv_w = 1.0 / w_sum;
        col = (land_col * land_w + water_col * water_w + cloud_col * cloud_w + metal_col * metal_w) * inv_w;
    }
    else
    {
        col = land_col * land_w + water_col * water_w + cloud_col * cloud_w +
              metal_col * metal_w + neutral_col * (1.0 - w_sum);
    }

    // Delicate cirrus wisp feathering across biosphere transitions so DXT cloud edges soften at 4K
    float cirrus_wisp = smoothstep(0.62, 0.90, cloud_wisp) * (1.0 - metal_w) * (1.0 - cloud_w) *
                        detail_fine * vis_gate * (is_space ? 0.08 : 0.06);
    col = mix(col, max(col, mix(base_rgb, vec3(0.92, 0.96, 1.0) * max(orig_lum * 1.35, 0.40), 0.45)), cirrus_wisp);

    out_alpha = clamp(orig_smooth.a, 0.0, 1.0);
    return max(col, vec3(0.0));
}

void main()
{
    uint code = uint(draw.material.x + 0.5);
    uint base_kind = code & 15u;
    bool is_space = (code & 16u) != 0u;
    bool has_stage1 = (code & 32u) != 0u;
    bool linear_out = (code & 64u) != 0u;
    uint alpha_fn = (code >> 7u) & 15u;

    vec2 sc0 = (abs(draw.texture_scale[0].x) > 1.0e-6 && abs(draw.texture_scale[0].y) > 1.0e-6) ?
        draw.texture_scale[0].xy : vec2(1.0);
    vec2 uv0 = projected(t0) * sc0;
    vec4 orig_smooth = sample_cubic(stage0, uv0);

    vec3 col;
    float alpha;
    if (base_kind == 5u)
    {
        col = eval_halo_ring(uv0, draw.material.yzw, draw.material_view, is_space, orig_smooth, alpha);
    }
    else
    {
        vec2 disc_c = draw.material.yz;
        float disc_r = max(draw.material.w, 0.05);
        vec3 sun_dir = normalize(draw.material_view.xyz + vec3(0.0, 0.0, 1.0e-6));
        float band_or_seed = draw.material_view.w;

        bool is_disc = (base_kind == 1u || base_kind == 2u);
        bool is_gas = (base_kind == 1u || base_kind == 3u);

        vec2 p_disc = vec2(0.0);
        float r = 0.0;
        float z = 1.0;
        float edge_fade = 1.0;
        vec3 N;

        if (is_disc)
        {
            // Halo sky models can use wrapped/negative UVs (e.g. [-1,0] or [1,2]) with REPEAT sampling
            vec2 uv_disc = fract(uv0);
            p_disc = (uv_disc - disc_c) / disc_r;
            float r2 = dot(p_disc, p_disc);
            r = sqrt(max(r2, 1.0e-8));
            z = sqrt(max(0.0, 1.0 - min(r2, 1.0)));
            N = normalize(vec3(p_disc.x, p_disc.y, max(z, 1.0e-4)));
            float quad_edge = min(min(uv_disc.x, 1.0 - uv_disc.x), min(uv_disc.y, 1.0 - uv_disc.y));
            edge_fade = smoothstep(0.0, 0.06, quad_edge);
        }
        else
        {
            float lon = uv0.x * 6.28318530718;
            float lat = (0.5 - uv0.y) * 3.14159265359;
            N = normalize(vec3(cos(lat) * cos(lon), sin(lat), cos(lat) * sin(lon)));
        }

        if (is_gas)
            col = eval_gas_giant(N, sun_dir, band_or_seed, z, r, p_disc, is_disc, is_space, edge_fade, orig_smooth, alpha);
        else
            col = eval_rocky_moon(N, sun_dir, band_or_seed, z, r, is_disc, is_space, orig_smooth, alpha);
    }

    // Apply optional stage1 alpha mask (do NOT multiply by d0: Halo sky shaders leave d0 = 0!)
    if (has_stage1)
    {
        vec2 sc1 = (abs(draw.texture_scale[1].x) > 1.0e-6 && abs(draw.texture_scale[1].y) > 1.0e-6) ?
            draw.texture_scale[1].xy : vec2(1.0);
        vec4 s1 = texture(stage1, projected(t1) * sc1);
        alpha *= s1.a;
    }

    if (alpha_fn != 0u && !alpha_passes(alpha_fn, alpha, draw.alpha_reference))
        discard;

    if (linear_out)
        col = pow(max(col, vec3(1.0e-7)), vec3(2.2)) * step(vec3(1.0e-7), col);
    else
        col = clamp(col, 0.0, 1.0);

    frag_color = vec4(col, clamp(alpha, 0.0, 1.0));
}
