/*
XGPU_VULKAN_RT_BSP.INC

Included by xgpu_vulkan_rt.c (after xgpu_vulkan_rt_clutter.inc):
  - Single-pass pre-BLAS BSP finalization (rt_bsp_finalize_before_build)
  - Layer 1 host BSP terrain subdivision/displacement & post-subdivision rock contact refit
  - Guest stage-0 DXT base texture CPU decoding for ground masks (rt_terrain_decode_base_textures)
*/

static uint32_t rt_terrain_alloc_words_cb(uint32_t count, void *ctx)
{
	(void)ctx;
	return rt_hit_room(count);
}

static void rt_terrain_write_words_cb(uint32_t at, const void *words, uint32_t count, void *ctx)
{
	(void)ctx;
	rt_hit_write(at, words, count);
}

static int rt_terrain_guest_readable(uint32_t address, uint32_t size)
{
	uint64_t page = host_page_size();
	uint64_t first = address & ~(page - 1u);
	uint64_t last = ((uint64_t)address + size + page - 1u) & ~(page - 1u);

	if (!address || !size || last > 0xffffffffu)
		return 0;
#ifdef HALO_GUEST_BASE
	{
		uint32_t start, end;
		return host_memory_readable_extent(address, size, (uint32_t)first, (uint32_t)last, &start, &end) != 0;
	}
#else
	if ((uint64_t)address >= HALO_GUEST_WINDOW_BASE &&
		(uint64_t)address + size <= (uint64_t)HALO_GUEST_WINDOW_BASE + HALO_GUEST_WINDOW_SIZE)
		return 1;
	return host_low_owns(host_address((uint32_t)first), (size_t)(last - first)) != 0;
#endif
}

/* Lazily decode ground materials' stage0 base textures into CPU RGBA once per map so clutter placement
 * reads Halo's exact dirt-vs-grass alpha mask (e.g. bloodgulch_ground) and local ground RGB tint.
 * Deduplicates shared texture slots across ground materials within the current build pass. */
static void rt_terrain_decode_base_textures(void)
{
	struct rt_terrain_decoded_slot
	{
		uint32_t slot;
		uint32_t w;
		uint32_t h;
		const uint8_t *rgba;
		uint8_t *owned;
		int ok;
	};
	uint16_t mats[16];
	struct rt_terrain_decoded_slot cache[16];
	uint32_t count, i, cache_count = 0u;

	if (!rt.hit_words)
		return;
	count = xgpu_vulkan_terrain_missing_base_mats(mats, 16u);
	if (!count)
		return;
	if (count > 16u)
		count = 16u;
	for (i = 0u; i < count; i++)
	{
		uint16_t mat = mats[i];
		uint32_t slot, ev_bits, c;
		const struct xgpu_stream_texture_stage *stage;
		struct rt_terrain_decoded_slot *cached = NULL;
		int has_blend_a;

		if (mat >= XGPU_WORLD_RT_MATERIALS)
			continue;
		slot = rt.eval_slots[mat][XGPU_WORLD_RT_EVAL_MAP_BASE];
		if (!slot || slot >= RT_TEXTURE_SLOTS)
			continue;
		ev_bits = rt.hit_words[RT_HIT_EVAL + (uint32_t)mat * 32u + 1u];
		has_blend_a = (ev_bits & 48u) != 0u ? 1 : 0;

		for (c = 0u; c < cache_count; c++)
		{
			if (cache[c].slot == slot)
			{
				cached = &cache[c];
				break;
			}
		}
		if (cached)
		{
			if (cached->ok)
				xgpu_vulkan_terrain_set_base_tex(mat, cached->rgba, cached->w, cached->h, has_blend_a);
			continue;
		}

		cached = &cache[cache_count++];
		memset(cached, 0, sizeof(*cached));
		cached->slot = slot;

		stage = &rt.textures[slot];
		if (stage->source == XGPU_STREAM_SOURCE_NONE)
			continue;

		if (stage->source == XGPU_STREAM_SOURCE_TEXTURE)
		{
			const uint32_t *header;
			uint32_t data, format_word = stage->resource_format, size_word = stage->resource_size;
			uint32_t address;
			struct xgpu_texture_description desc;
			unsigned long level = 0ul, w, h, level_off, level_sz, px_count, p;
			int palettized;
			const D3DCOLOR *palette = NULL;
			DWORD *bgra;
			uint8_t *rgba;

			if (!stage->resource || !rt_terrain_guest_readable(stage->resource, 5u * sizeof(uint32_t)))
				continue;
			header = (const uint32_t *)host_pointer(stage->resource);
			if (!header)
				continue;
			data = header[1];
			xgpu_texture_describe(format_word, size_word, &desc);
			if (desc.cube_map || desc.depth > 1ul || !xgpu_texture_size_supported(&desc))
				continue;
			while (level + 1ul < desc.levels &&
				(xgpu_texture_level_dimension(desc.width, level) > 512ul ||
				 xgpu_texture_level_dimension(desc.height, level) > 512ul))
				level++;
			w = xgpu_texture_level_dimension(desc.width, level);
			h = xgpu_texture_level_dimension(desc.height, level);
			if (!w || !h || w > 512ul || h > 512ul)
				continue;
			level_off = xgpu_texture_level_offset(&desc, level);
			level_sz = xgpu_texture_level_size(&desc, level);
			address = HALO_GUEST_WINDOW_BASE | data;
			if (!level_sz || (uint64_t)address + level_off + level_sz >
				(uint64_t)HALO_GUEST_WINDOW_BASE + HALO_GUEST_WINDOW_SIZE)
				continue;

			palettized = ((format_word & D3DFORMAT_FORMAT_MASK) >> D3DFORMAT_FORMAT_SHIFT) == 0x0bu;
			if (palettized && stage->palette && rt_terrain_guest_readable(stage->palette, 256u * sizeof(D3DCOLOR)))
				palette = (const D3DCOLOR *)host_pointer(stage->palette);

			px_count = w * h;
			bgra = (DWORD *)malloc(px_count * sizeof(DWORD));
			rgba = (uint8_t *)malloc(px_count * 4u);
			if (bgra && rgba)
			{
				const unsigned char *src = (const unsigned char *)host_pointer(address + (uint32_t)level_off);
				int decoded = 0;

				if (src)
				{
					if (desc.compressed)
					{
						xgpu_texture_decode_dxt(&desc, level, src, bgra);
						decoded = 1;
					}
					else if (xgpu_texture_decode_level(&desc, level, src, palette, bgra))
					{
						decoded = 1;
					}
				}
				if (decoded)
				{
					uint8_t a_min = 255u, a_max = 0u;
					unsigned long grass_px = 0ul;

					for (p = 0ul; p < px_count; p++)
					{
						DWORD v = bgra[p];
						uint8_t a = (uint8_t)((v >> 24) & 0xFFu);
						rgba[p * 4u + 0u] = (uint8_t)((v >> 16) & 0xFFu);
						rgba[p * 4u + 1u] = (uint8_t)((v >> 8) & 0xFFu);
						rgba[p * 4u + 2u] = (uint8_t)(v & 0xFFu);
						rgba[p * 4u + 3u] = a;
						if (a < a_min) a_min = a;
						if (a > a_max) a_max = a;
						if (a < 180u) grass_px++;
					}
					host_logf(HOST_LOG_INFO,
						"vulkan: terrain base tex decoded mat=%u slot=%u %lux%lu blend=%d a=[%u..%u] grass_px=%.1f%%",
						mat, slot, w, h, has_blend_a, a_min, a_max,
						px_count ? (100.0 * (double)grass_px / (double)px_count) : 0.0);
					cached->w = (uint32_t)w;
					cached->h = (uint32_t)h;
					cached->rgba = rgba;
					cached->owned = rgba;
					cached->ok = 1;
					rgba = NULL;
					xgpu_vulkan_terrain_set_base_tex(mat, cached->rgba, cached->w, cached->h, has_blend_a);
				}
			}
			free(bgra);
			free(rgba);
		}
		else if (stage->source == XGPU_STREAM_SOURCE_IMAGE &&
			stage->resource_format != XGPU_STREAM_IMAGE_TEXELS &&
			stage->width > 0u && stage->height > 0u && stage->width <= 1024u && stage->height <= 1024u)
		{
			uint64_t bytes = (uint64_t)stage->width * (uint64_t)stage->height * 4u;
			if (stage->data && bytes <= 0xffffffffu && rt_terrain_guest_readable(stage->data, (uint32_t)bytes))
			{
				const uint8_t *src = (const uint8_t *)host_pointer(stage->data);
				if (src)
				{
					host_logf(HOST_LOG_INFO,
						"vulkan: terrain base img decoded mat=%u slot=%u %ux%u blend=%d",
						mat, slot, stage->width, stage->height, has_blend_a);
					cached->w = stage->width;
					cached->h = stage->height;
					cached->rgba = src;
					cached->ok = 1;
					xgpu_vulkan_terrain_set_base_tex(mat, cached->rgba, cached->w, cached->h, has_blend_a);
				}
			}
		}
	}
	for (i = 0u; i < cache_count; i++)
		free(cache[i].owned);
}

/* Scan grounded scenery rocks against the given BSP triangle set. Called once
 * before terrain subdivision (for sand-collar footprints) and once immediately
 * after subdivision (so rock contact planes sit flush on displaced terrain
 * before surface_synth runs and before Frame 1). */
static void rt_bsp_scan_scenery(uint32_t bsp_id, uint32_t tri_count, uint32_t mat_gen)
{
	uint32_t i;

	if (!rt.given_count || !rt.facts_known || !rt.facts)
		return;
	xgpu_vulkan_scenery_scene_begin(rt.hit_words, rt.hit_used, RT_HIT_MESH,
		bsp_id, tri_count, mat_gen);
	for (i = 0u; i < rt.given_count && i < rt.facts_capacity &&
		i < XGPU_STREAM_WORLD_AO_INSTANCES_MAXIMUM; i++)
	{
		const struct rt_mesh *im = rt.given[i].mesh < XGPU_STREAM_WORLD_AO_MESHES ?
			rt.meshes[rt.given[i].mesh] : NULL;
		uint32_t obj_key = rt.facts[i][0];

		if (im && im->indexed && !im->skinned &&
			obj_key != 0xFFFFFFFFu && obj_key != 0u)
		{
			xgpu_vulkan_scenery_instance(rt.hit_words, rt.hit_used, RT_HIT_MESH,
				obj_key, rt.given[i].mesh, im->count, rt.given[i].transform);
		}
	}
	xgpu_vulkan_scenery_scene_end();
	rt.terrain_scenery_seen_bsp = bsp_id;
}

static int rt_terrain_apply_if_needed(void)
{
	static struct xgpu_scenery_rock_footprint rocks_tmp[XGPU_TERRAIN_MAX_ROCKS];
	uint32_t bsp_id, rock_count, mat_gen, biome = XGPU_SCENERY_ROCK_BEACH;
	struct rt_mesh *mesh;
	struct xgpu_terrain_mesh_output bsp_out;
	uint32_t corners_at, attrs_at, mats_at, pos_at, face_at, clusters_at = 0u;
	uint32_t mat_words, record[4], scene_mesh[SCENE_MESH_WORDS], i;
	float centre_err, radius_ceil;

	if (!rt.ready || !rt.hit_words || !xgpu_vulkan_terrain_enabled())
		return 0;
	bsp_id = rt_store_structure();
	if (!bsp_id)
		bsp_id = rt.store_mesh;
	if (!bsp_id || bsp_id >= XGPU_STREAM_WORLD_AO_MESHES)
		return 0;
	mesh = rt.meshes[bsp_id];
	if (!mesh || !mesh->indexed || mesh->skinned || !mesh->count)
		return 0;

	mat_gen = xgpu_vulkan_lt2_materials_terrain_gen();
	/* O(1) fast-path when revisiting a BSP already subdivided in this map: restores its
	 * cached ground spatial grid and shader groups with zero double-subdivision or BLAS rebuild. */
	if (xgpu_vulkan_terrain_try_restore_bsp(bsp_id,
		rt.hit_words[RT_HIT_MESH + bsp_id * 4u], mat_gen, &biome))
	{
		if (!rt.clutter_mat_uploaded || rt.clutter_mat_biome != biome)
			rt_terrain_upload_clutter_materials(biome);
		if (xgpu_vulkan_terrain_clutter_enabled())
		{
			if (!rt.clutter_protos_uploaded || rt.clutter_proto_biome != biome)
				(void)rt_terrain_upload_prototypes(biome);
		}
		else
		{
			rt_terrain_release_clutter_meshes();
		}
		rt.terrain_scenery_seen_bsp = bsp_id;
		return 0;
	}

	/* Snapshot pristine BSP once (no-op on subsequent calls for the same BSP) */
	xgpu_vulkan_terrain_capture_bsp(bsp_id,
		rt.hit_words[RT_HIT_MESH + bsp_id * 4u],
		mesh->count, rt.hit_words, rt.hit_used, RT_HIT_MESH,
		rt.hit_words[SCENE_MESH_AT + bsp_id * SCENE_MESH_WORDS + SCENE_MESH_CLUSTERS]);
	/* Ensure grounded rocks have been scanned for this BSP BEFORE initial subdivision,
	 * eliminating the redundant double BSP build (rocks=0 -> rocks=13) hitch on first spawn! */
	if (rt.terrain_scenery_seen_bsp != bsp_id)
	{
		if (!rt.given_count || !rt.facts_known || !rt.facts)
			return 0;
		rt_bsp_scan_scenery(bsp_id, mesh->count, mat_gen);
	}

	rock_count = xgpu_vulkan_scenery_get_rocks(rocks_tmp, XGPU_TERRAIN_MAX_ROCKS);
	if (!xgpu_vulkan_terrain_needs_build(bsp_id, rock_count, mat_gen))
		return 0;

	memset(&bsp_out, 0, sizeof(bsp_out));
	if (!xgpu_vulkan_terrain_build(bsp_id, mat_gen, &bsp_out, NULL, &biome))
	{
		xgpu_terrain_mesh_output_free(&bsp_out);
		return 0;
	}

	mat_words = (bsp_out.tri_count + 1u) / 2u;
	corners_at = rt_hit_room(bsp_out.tri_count * 3u + bsp_out.vertex_count * 6u +
		mat_words + bsp_out.vertex_count * 3u + bsp_out.tri_count);
	if (!corners_at)
	{
		xgpu_terrain_mesh_output_free(&bsp_out);
		return 0;
	}
	attrs_at = corners_at + bsp_out.tri_count * 3u;
	mats_at = attrs_at + bsp_out.vertex_count * 6u;
	pos_at = mats_at + mat_words;
	face_at = pos_at + bsp_out.vertex_count * 3u;

	rt_hit_write(corners_at, bsp_out.indices, bsp_out.tri_count * 3u);
	rt_hit_write(attrs_at, bsp_out.attrs, bsp_out.vertex_count * 6u);
	rt_hit_write(mats_at, bsp_out.tri_materials, bsp_out.tri_count / 2u);
	if (bsp_out.tri_count & 1u)
	{
		uint32_t last = bsp_out.tri_materials[bsp_out.tri_count - 1u];
		rt_hit_write(mats_at + bsp_out.tri_count / 2u, &last, 1u);
	}
	rt_hit_write(pos_at, bsp_out.positions, bsp_out.vertex_count * 3u);
	rt_hit_write(face_at, bsp_out.face_normals, bsp_out.tri_count);

	if (bsp_out.tri_clusters)
	{
		clusters_at = rt_hit_room(mat_words);
		if (clusters_at)
		{
			rt_hit_write(clusters_at, bsp_out.tri_clusters, bsp_out.tri_count / 2u);
			if (bsp_out.tri_count & 1u)
			{
				uint32_t last = bsp_out.tri_clusters[bsp_out.tri_count - 1u];
				rt_hit_write(clusters_at + bsp_out.tri_count / 2u, &last, 1u);
			}
		}
	}

	record[0] = corners_at;
	record[1] = attrs_at;
	record[2] = mats_at;
	record[3] = bsp_out.opaque_count;
	rt_hit_write(RT_HIT_MESH + bsp_id * 4u, record, 4u);

	rt_mesh_bounds(mesh, bsp_out.positions, bsp_out.vertex_count);
	centre_err = (fabsf(mesh->centre[0]) + fabsf(mesh->centre[1]) + fabsf(mesh->centre[2])) * 0.0005f;
	radius_ceil = mesh->radius * 1.02f + 0.05f + centre_err;
	scene_mesh[SCENE_MESH_CLUSTERS] = clusters_at;
	scene_mesh[SCENE_MESH_TRI_COUNT] = bsp_out.tri_count;
	scene_mesh[SCENE_MESH_BOUNDS_XY] = rt_half(mesh->centre[0]) | (rt_half(mesh->centre[1]) << 16);
	scene_mesh[SCENE_MESH_BOUNDS_ZR] = rt_half(mesh->centre[2]) | (rt_half(radius_ceil) << 16);
	rt_hit_write(SCENE_MESH_AT + bsp_id * SCENE_MESH_WORDS, scene_mesh, SCENE_MESH_WORDS);

	/* Retire old BSP BLAS cleanly via garbage collector and trigger rebuild in this frame */
	for (i = 0u; i < rt.compacted_count; i++)
	{
		if (rt.compacted_ids[i] == bsp_id)
			rt.compacted_ids[i] = 0u;
	}
	if (mesh->structure)
	{
		rt_garbage_add_named(mesh->own.buffer ? &mesh->own : NULL, mesh->structure);
		rt_live_bytes(0, mesh->bytes);
		mesh->structure = VK_NULL_HANDLE;
		mesh->address = 0;
		memset(&mesh->own, 0, sizeof(mesh->own));
		mesh->bytes = 0;
		mesh->compaction_asked = 0;
		mesh->compacting = 0;
	}
	mesh->count = bsp_out.tri_count;
	mesh->vertex_count = bsp_out.vertex_count;
	mesh->opaque_count = bsp_out.opaque_count;
	mesh->content_hash_valid = 0;
	/* Refit grounded rock contact planes against the newly subdivided terrain
	 * immediately (still under the loading screen in rt_settle()), so both
	 * surface_synth's beach boulder mask and Frame 1's rt_scene_build() see
	 * final contact planes with zero Frame-1 rescan. */
	rt_bsp_scan_scenery(bsp_id, mesh->count, mat_gen);
	/* Refresh glass/cutout split immediately so mesh->cutout_end is never stale before
	 * rt_omm_make() runs later in this same pass. Also release any stale pristine-BSP
	 * OMM so it is cleanly rebuilt for the subdivided triangle topology. */
	rt_mesh_glass_release(mesh);
	rt_mesh_prepare_glass_split(bsp_id, mesh);
	mesh->has_two_sided = 0u;
	for (i = 0u; i < mesh->opaque_count; i++)
	{
		uint32_t mw = rt.hit_words[mats_at + (i >> 1u)];
		uint32_t mat_id = (mw >> ((i & 1u) << 4u)) & 0xFFFFu;

		if (mat_id < XGPU_WORLD_RT_MATERIALS &&
			(rt.materials_kept[mat_id].flags & XGPU_WORLD_RT_MATERIAL_TWO_SIDED) != 0u)
		{
			mesh->has_two_sided = 1u;
			break;
		}
	}
	if (mesh->omm == RT_OMM_MADE)
	{
		rt_omm_free(mesh);
		if (rt.micromaps && mesh->opaque_count < mesh->cutout_end)
			mesh->omm = RT_OMM_WANTED;
	}
	if (mesh->omm == RT_OMM_WANTED)
	{
		free(mesh->omm_uvs);
		free(mesh->omm_materials);
		mesh->omm_uvs = NULL;
		mesh->omm_materials = NULL;
		if (rt.micromaps && mesh->opaque_count < mesh->cutout_end)
		{
			mesh->omm_uvs = malloc((size_t)bsp_out.vertex_count * 8u);
			mesh->omm_materials = malloc((size_t)(bsp_out.tri_count - mesh->opaque_count) * 2u);
			if (mesh->omm_uvs && mesh->omm_materials)
			{
				for (i = 0u; i < bsp_out.vertex_count; i++)
				{
					mesh->omm_uvs[i * 2u] = bsp_out.attrs[i].uv[0];
					mesh->omm_uvs[i * 2u + 1u] = bsp_out.attrs[i].uv[1];
				}
				for (i = mesh->opaque_count; i < bsp_out.tri_count; i++)
				{
					uint32_t mw = rt.hit_words[mats_at + (i >> 1u)];

					mesh->omm_materials[i - mesh->opaque_count] = (uint16_t)((mw >> ((i & 1u) << 4u)) & 0xFFFFu);
				}
				rt.omm_wanted_any = 1;
			}
			else
			{
				free(mesh->omm_uvs);
				free(mesh->omm_materials);
				mesh->omm_uvs = NULL;
				mesh->omm_materials = NULL;
				mesh->omm = RT_OMM_NONE;
			}
		}
		else
		{
			mesh->omm = RT_OMM_NONE;
		}
	}
	free(mesh->emitter_materials);
	mesh->emitter_materials = NULL;
	mesh->emitter_material_count = 0;
	mesh->emitter_ranks = 0;
	if (mesh->built)
	{
		mesh->built = 0;
		rt.pending++;
	}

	/* Invalidate lt2 bake metadata without wiping scenery's solved rock footprints
	 * or zeroing RT_STORE_HEADER[1] (table.words[1] = bsp_id) before VisBuf runs on
	 * this same frame. */
	if (rt.store_mesh == bsp_id)
	{
		uint32_t updated[4] = { 0u, bsp_id, bsp_out.tri_count, 1u };
		if (rt.hit_words && rt.hit_buffer.mapped && rt.hit_used >= RT_HIT_DATA)
			rt_store_header_write(0u, updated, 4u);
		rt.store_mesh = rt.store_texels = rt.store_most = 0u;
	}

	/* Publish canonical terrain shader groups for Mode 0 vertex-pull draw */
	xgpu_vulkan_terrain_publish_bsp(bsp_id, &bsp_out, corners_at, pos_at, attrs_at,
		rt_terrain_alloc_words_cb, rt_terrain_write_words_cb, NULL);

	/* Build & upload 12 static shared prototypes ONCE per map biome + clutter materials */
	if (!rt.clutter_mat_uploaded || rt.clutter_mat_biome != biome)
		rt_terrain_upload_clutter_materials(biome);
	xgpu_vulkan_terrain_publish_instances(0u, NULL, NULL, 0u, biome);
	if (xgpu_vulkan_terrain_clutter_enabled())
	{
		if (!rt.clutter_protos_uploaded || rt.clutter_proto_biome != biome)
			(void)rt_terrain_upload_prototypes(biome);
	}
	else
		rt_terrain_release_clutter_meshes();

	rt.meshes_serial++;
	rt.hit_table_version++;
	rt.hit_version++;
	rt.given_new = 1;
	rt.refit_scene = 0;
	rt.refit_streak = 0;
	rt_instances_lost();

	xgpu_terrain_mesh_output_free(&bsp_out);
	return 1;
}

/* Canonical single-pass pre-BLAS BSP finalization stage: detect BSP switches,
 * run terrain subdivision/displacement, refit grounded rock contact planes,
 * and decode ground base bitmaps BEFORE solid-alpha promotion, OMM build, BLAS
 * build, compaction, and surface_synth so neither map load (rt_settle) nor a
 * mid-level BSP switch builds and discards a throwaway pristine BSP BLAS/OMM. */
void rt_bsp_finalize_before_build(void)
{
	uint32_t live_bsp;
	int rebuilt;

	if (!rt.ready || !rt.hit_words)
		return;
	live_bsp = rt_store_structure();
	if (live_bsp && rt.store_mesh && live_bsp != rt.store_mesh)
		rt_store_forget_bsp_switch();
	rebuilt = rt_terrain_apply_if_needed();
	if (rebuilt || rt_settling_get())
		rt_terrain_decode_base_textures();
}
