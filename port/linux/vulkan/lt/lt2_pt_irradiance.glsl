// The raw incident diffuse integral and its Schlick grazing moment, both RGB.
// Their difference reconstructs the incoming interface transmission for any F0/F90.
struct PtIrradiance
{
    vec3 energy, grazing;
};

void pt_incident(inout PtIrradiance e, vec3 light, float cosine)
{
    e.energy += light;
    e.grazing += light * pow(1.0 - clamp(cosine, 0.0, 1.0), 5.0);
}

vec3 pt_transmitted(PtIrradiance e, PtVertex v)
{
    return (vec3(1.0) - pt_fresnel(v, dot(v.n, v.v))) *
        max(e.energy * (vec3(1.0) - v.f0) - e.grazing * (v.f90 - v.f0), vec3(0.0));
}

#define PT_IRR_READ lt2_buffers[LT2_BUFFER_OWN_DIRECT + 1].words
#define PT_IRR_WRITE lt2_buffers[LT2_BUFFER_OWN_DIRECT + 2].words

uint pt_irr_hash(uint key)
{
    uint h = (key ^ (key >> 16u)) * 0x7feb352du;
    h = (h ^ (h >> 15u)) * 0x846ca68bu;
    return h ^ (h >> 16u);
}

// Each entry covers one world-space cell on one BSP triangle. The table's hash controls
// its address only. The previous buffer must match the full cell and primitive.
bool pt_irr_lookup(PtVertex v, inout uint h, out uint address, out bool writer,
    out uint history)
{
    address = history = 0u;
    writer = false;
    uvec3 cell = uvec3(ivec3(floor(v.p * 8.0)));
    uint key = v.triangle + 1u;
    uint hash = pt_irr_hash(key ^ cell.x * 73856093u ^ cell.y * 19349663u ^ cell.z * 83492791u);
    address = (hash & own.cache.y) * 12u;
    // The election is independent of lighting and visibility, including a completely dark result.
    if ((lt2_bake_next(h) & 7u) == 0u)
    {
        writer = atomicCompSwap(PT_IRR_WRITE[address], 0u, key) == 0u;
        if (writer)
            for (uint i = 0u; i < 3u; ++i)
                PT_IRR_WRITE[address + 8u + i] = cell[i];
    }
    // Stagger cells' 32-frame epochs. Even a constantly visible point forgets a visibility change.
    if ((own.cache.x & 2u) == 0u || ((own.seed.x + hash) & 31u) == 0u || PT_IRR_READ[address] != key ||
        any(notEqual(uvec3(PT_IRR_READ[address + 8u], PT_IRR_READ[address + 9u], PT_IRR_READ[address + 10u]), cell)))
        return false;
    uint meta = PT_IRR_READ[address + 1u];
    vec3 normal = unpackUnorm4x8(meta).xyz * 2.0 - 1.0;
    if (dot(normal, v.n) < 0.99)
        return false;
    history = meta >> 24u;
    return history >= 6u;
}

PtIrradiance pt_irr_read(uint address)
{
    return PtIrradiance(uintBitsToFloat(uvec3(PT_IRR_READ[address + 2u], PT_IRR_READ[address + 3u], PT_IRR_READ[address + 4u])),
        uintBitsToFloat(uvec3(PT_IRR_READ[address + 5u], PT_IRR_READ[address + 6u], PT_IRR_READ[address + 7u])));
}

void pt_irr_store(uint address, vec3 normal, uint history, PtIrradiance fresh)
{
    if (any(isnan(fresh.energy)) || any(isinf(fresh.energy)) ||
        any(isnan(fresh.grazing)) || any(isinf(fresh.grazing)))
        return;
    uint count = min(history + 1u, 12u);
    PtIrradiance old = history > 0u ? pt_irr_read(address) : fresh;
    vec3 e = mix(old.energy, fresh.energy, 1.0 / float(count));
    vec3 g = mix(old.grazing, fresh.grazing, 1.0 / float(count));
    PT_IRR_WRITE[address + 1u] = (packUnorm4x8(vec4(normal * 0.5 + 0.5, 0.0)) & 0xffffffu) | (count << 24u);
    for (uint i = 0u; i < 3u; ++i)
    {
        PT_IRR_WRITE[address + 2u + i] = floatBitsToUint(e[i]);
        PT_IRR_WRITE[address + 5u + i] = floatBitsToUint(g[i]);
    }
}
