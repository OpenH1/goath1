// Each invocation samples one pixel of an 8x8 tile. A cell elects one writer
// before tracing, so all four cosine paths are shared by its primary receivers.
void pt_irr_write3(uint at, vec3 value)
{
    for (uint i = 0u; i < 3u; ++i)
        PT_IRR_WORD[at + i] = floatBitsToUint(value[i]);
}

void main()
{
    uvec2 tile = gl_GlobalInvocationID.xy;
    uvec4 seed = pcg4d(uvec4(tile, own.seed.x, 0xe93d3a5bu));
    ivec2 pixel = pass.rectangle.xy + ivec2(tile * 8u + (seed.xy & 7u));
    if (any(greaterThanEqual(pixel, pass.rectangle.zw)))
        return;
    Lt2Vis vis = lt2_vis_read(pixel);
    PtVertex v;
    if (vis.kind != LT2_VIS_KIND_STRUCTURE || !lt2_surface(pixel, v.p, v.face, v.n, v.owner) || lt2_first_person(v.owner))
        return;
    v.v = normalize(pass.camera[0].xyz - v.p);
    if (dot(v.face, v.v) < 0.0) v.face = -v.face;
    if (dot(v.n, v.v) <= 0.0 || dot(v.n, v.face) <= 0.0) v.n = v.face;
    v.diffuse = vec3(1.0);
    v.f0 = v.f90 = vec3(0.0);
    v.roughness = 1.0;
    v.instance = vis.instance;
    v.triangle = vis.triangle;
    v.cone = vec2(max(length(pass.camera[0].xyz - v.p) * 2.0 / max(float(pass.size.y), 1.0), 1.0e-4), 0.0);
    pt_mask = lt2_path_mask(v.owner);
    float side;
    uvec3 cell = pt_irr_cell(v, vec2(0.0), side);
    uint hash = pt_irr_hash_cell(cell, v.triangle), address = (hash & own.cache.y) * 20u;
    uint stamp = own.seed.x + 1u;
    uint last = atomicExchange(PT_IRR_WORD[address + 11u], stamp);
    if (last == stamp)
        return;
    // Contact classification must be independent of the rays whose energy we
    // average. Rejecting a lot for containing a short ray would bias the mean.
    uint probe_seed = seed.w;
    vec3 probe = lt2_bake_cosine(v.n, pt_random_pair(probe_seed));
    if (dot(v.face, probe) <= 0.0 || any(lessThan(lt2_bake_visible(v.p + v.face * lt2_reference_lift(v.p),
        probe, 2.0 * side, vec2(v.cone.x, cone_spread(1.0 / LT2_BAKE_PI))), vec3(0.999))))
    {
        PT_IRR_WORD[address + 1u] = 0u;
        return;
    }
    uint meta = PT_IRR_WORD[address + 1u];
    // Full temporal reset across epochs, including cells visited intermittently.
    bool prior = last != 0u && stamp - last <= 4u && ((stamp + hash) >> 5u) == ((last + hash) >> 5u) &&
        pt_irr_match(v, cell, address, meta);
    uint count = prior ? (meta >> 24u) & 15u : 0u;
    PtIrradiance fixed_light = PtIrradiance(vec3(0.0), vec3(0.0));
    PtIrradiance changing = PtIrradiance(vec3(0.0), vec3(0.0));
    uint h = seed.z;
    for (uint i = 0u; i < 4u; ++i)
    {
        pt_update_direction = (vec2(i & 1u, i >> 1u) + pt_random_pair(h)) * 0.5;
        pt_update_dynamic = vec3(0.0);
        pt_update_grazing = 0.0;
        pt_update_moving = false;
        vec3 incoming = vec3(0.0), specular = vec3(0.0);
        pt_path(v, 1u, i, h, incoming, specular);
        if (pt_update_moving)
        {
            pt_update_dynamic += incoming;
            incoming = vec3(0.0);
        }
        fixed_light.energy += 0.25 * incoming;
        fixed_light.grazing += 0.25 * pt_update_grazing * incoming;
        changing.energy += 0.25 * pt_update_dynamic;
        changing.grazing += 0.25 * pt_update_grazing * pt_update_dynamic;
    }
    if (any(isnan(fixed_light.energy)) || any(isinf(fixed_light.energy)) ||
        any(isnan(changing.energy)) || any(isinf(changing.energy)))
    {
        PT_IRR_WORD[address + 1u] = 0u;
        return;
    }
    // Stable incident light averages up to eight batches. Moving receivers and
    // combat illumination get a fresh batch; the current frame carries most weight.
    count = min(count + 1u, 8u);
    if (count > 1u)
    {
        float blend = 1.0 / float(count);
        fixed_light.energy = mix(pt_irr_read3(address + 2u), fixed_light.energy, blend);
        fixed_light.grazing = mix(pt_irr_read3(address + 5u), fixed_light.grazing, blend);
        if (stamp - last == 1u && (meta & PT_IRR_MOVING) != 0u && ((stamp + hash) & 3u) != 0u)
        {
            changing.energy = mix(changing.energy, pt_irr_read3(address + 12u), 0.25);
            changing.grazing = mix(changing.grazing, pt_irr_read3(address + 15u), 0.25);
        }
    }
    bool moving = any(greaterThan(changing.energy, vec3(0.0)));
    PT_IRR_WORD[address] = v.triangle + 1u;
    PT_IRR_WORD[address + 1u] = (packUnorm4x8(vec4(v.n * 0.5 + 0.5, 0.0)) & 0xffffffu) | (count << 24u) |
        (moving ? PT_IRR_MOVING : 0u);
    for (uint j = 0u; j < 3u; ++j)
        PT_IRR_WORD[address + 8u + j] = cell[j];
    pt_irr_write3(address + 2u, fixed_light.energy);
    pt_irr_write3(address + 5u, fixed_light.grazing);
    if (moving)
    {
        pt_irr_write3(address + 12u, changing.energy);
        pt_irr_write3(address + 15u, changing.grazing);
    }
}
