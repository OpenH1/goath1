// RGB incident radiance averaged over the cosine hemisphere and its Schlick
// grazing moment. The receiver can then apply both of its own Fresnel endpoints.
struct PtIrradiance
{
    vec3 energy, grazing;
};

#define PT_IRR_WORD lt2_buffers[LT2_BUFFER_OWN_DIRECT + 1].words
#define PT_IRR_MOVING (1u << 28)

uint pt_irr_hash(uint key)
{
    uint h = (key ^ (key >> 16u)) * 0x7feb352du;
    h = (h ^ (h >> 15u)) * 0x846ca68bu;
    return h ^ (h >> 16u);
}

// Use the triangle's dominant plane so interpolation always reaches surface
// cells. The grid is fixed in world space at each power-of-two footprint level.
uvec3 pt_irr_cell(PtVertex v, vec2 offset, out float side)
{
    vec3 a = abs(v.face);
    uint axis = a.z >= a.x && a.z >= a.y ? 2u : a.y >= a.x ? 1u : 0u;
    vec2 p = axis == 2u ? v.p.xy : axis == 1u ? v.p.xz : v.p.yz;
    int exponent = int(clamp(ceil(log2(max(16.0 * v.cone.x, 1.0e-6))), -7.0, -3.0));
    side = exp2(float(exponent));
    return uvec3(uvec2(ivec2(floor(p / side + offset))), uint(exponent + 7) * 3u + axis);
}

uint pt_irr_hash_cell(uvec3 cell, uint triangle)
{
    return pt_irr_hash((triangle + 1u) ^ cell.x * 73856093u ^ cell.y * 19349663u ^ cell.z * 83492791u);
}

bool pt_irr_match(PtVertex v, uvec3 cell, uint address, uint meta)
{
    return PT_IRR_WORD[address] == v.triangle + 1u &&
        all(equal(uvec3(PT_IRR_WORD[address + 8u], PT_IRR_WORD[address + 9u], PT_IRR_WORD[address + 10u]), cell)) &&
        dot(unpackUnorm4x8(meta).xyz * 2.0 - 1.0, v.n) >= 0.99;
}

vec3 pt_irr_read3(uint at)
{
    return uintBitsToFloat(uvec3(PT_IRR_WORD[at], PT_IRR_WORD[at + 1u], PT_IRR_WORD[at + 2u]));
}

#ifndef PT_IRR_UPDATE
bool pt_irr_diffuse(PtVertex v, inout uint h, out vec3 light)
{
    light = vec3(0.0);
    // One bilinear tap in expectation, with independent paths and frames. This
    // avoids a step at every cell boundary without four random-buffer gathers.
    float side;
    uvec3 cell = pt_irr_cell(v, pt_random_pair(h) - 0.5, side);
    uint address = (pt_irr_hash_cell(cell, v.triangle) & own.cache.y) * 20u;
    uint stamp = PT_IRR_WORD[address + 11u], meta = PT_IRR_WORD[address + 1u];
    uint age = own.seed.x + 1u - stamp;
    if (stamp == 0u || age > 2u ||
        ((meta >> 24u) & 15u) < 3u || !pt_irr_match(v, cell, address, meta))
        return false;
    vec3 e = pt_irr_read3(address + 2u), g = pt_irr_read3(address + 5u);
    if ((meta & PT_IRR_MOVING) != 0u)
    {
        if (age > 1u)
            return false;
        e += pt_irr_read3(address + 12u);
        g += pt_irr_read3(address + 15u);
    }
    light = (vec3(1.0) - pt_fresnel(v, dot(v.n, v.v))) *
        max(e * (vec3(1.0) - v.f0) - g * (v.f90 - v.f0), vec3(0.0));
    return true;
}
#endif
