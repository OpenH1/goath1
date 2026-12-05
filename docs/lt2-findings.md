# Findings for later

What the lt2 lanes found in the engine, the renderer and the old light pass while building lt2 (docs/lt2.md): waste,
or things that are wrong from first principles. None of it is fixed here; it is to be tackled after the ray-traced
lighting lands. Each entry says where, what, why, a rough gain and how sure its finder was.

## Ray tracing and the scene

1. **The alpha test's cost per candidate** (lane B). `lt/e1.frag` candidate_texel, via alpha_passes; lt2's copy in
   `lt/lt2_vis.glsl`. Every alpha-tested candidate reads 3 corner indices, 3 uvs and 3 positions, transforms them and
   builds a cone footprint before its one textureGrad: about 20 dependent loads per candidate, on every ray that
   crosses foliage or a grate. A per-triangle LOD constant (Akenine-Möller et al. 2021, ray cones' texel-to-area ratio)
   gives textureLod from the barycentrics and uvs alone; opacity micromaps (`omm.comp` exists) remove most candidates.
   Gain: large on foliage-heavy maps (a10's exterior, b30's trees). Sure: medium on the cost, high that the work is
   redundant.
2. **The front-face flag means different things on the structure and on objects** (lane B). `xgpu_vulkan_rt.c`
   rt_instance_of: the structure gets CULL_DISABLE alone, objects get FLIP_FACING where rt.flip is set, so
   rayQueryGetIntersectionFrontFaceEXT follows one convention on each. A kernel that culls or judges by facing across
   both is wrong on one. Fixing it would let shadow and AO rays cull back faces safely. Sure: high on the
   inconsistency, medium on whether a kernel is hurt today.
3. **A second TLAS only to leave out the pixel's own object** (lane B). `xgpu_vulkan_rt.c`'s rt.candidates (the
   scene's twin, every object triangle a candidate), read by `lt/e1.frag` visible_through and `lt/indirect.glsl`
   trace. A spare mask bit for the receiver's instances (bits 6 and 7 are free), or gl_RayFlagsNoOpaqueEXT on rays
   that start on an object, would do. Gain: one TLAS build a frame (about 0.05-0.2 ms at 1k instances) and a second
   walk on object pixels. Sure: medium; how often the second walk runs is not measured.
4. **The scene records written in full each build** (lane B). `xgpu_vulkan_rt.c` rt_scene_records writes all 16 words
   of every instance's record, moved or not. Copy the unmoved ones on the GPU, or keep one copy plus a moved list.
   Gain: small (about 64 KB uploaded a build at 1k instances). Sure: medium.
5. **Normals by the plain matrix, not its inverse transpose** (lane B). `lt/material.glsl` hit_surface
   (`mat3(to_world)`), and `lt/lt2_vis.glsl` lt2_vis_world. Right only while scale is uniform, which Halo's is. Gain:
   none today. Sure: high that it is wrong in principle.

## The old light pass

6. **The eye's ray traced up to three times** (lane B). `lt/store.glsl` store_pixel, `lt/indirect.glsl`
   reflection_strength (with a full material_hit for a roughness), `lt/e1.frag` guides_write. lt2's visibility image
   replaces it; the old pass could read the same image while it stays as the reference, and a per-material roughness
   constant would replace the material_hit. Gain: about 0.5-0.8 ms on b30. Sure: high.
7. **pixel_angle recomputed per call** (lane B). `lt/e1.frag` pixel_angle: two lengths, camera_axis and a divide per
   candidate inside alpha tests; a per-frame uniform. Gain: tiny. Sure: high.

8. **Two rays for every reflection miss** (lane H). `lt/indirect.glsl` specular_main traces to SPECULAR_REACH (25
   units), then a miss casts a second ray to 4096 to see whether it is open sky (sky_escaped). One ray to 4096, as
   lt2 traces, decides both; traversal grows little with distance. Gain: a third to a half of the old pass's specular
   ray time outdoors. Sure: high.

8a. **Two shadow rays for every sun sample** (lane F). `lt/e1.frag` sun_share walks with RT_MASK_DYNAMIC, then
   RT_MASK_STRUCTURE; one walk that classifies its candidates would halve the rays. Sure: from reading.
8b. **RIS that doesn't scale with the lights** (lane F). `lt/e1.frag` other_light and ris: each candidate rescans the
   cell's mask and computes light_estimate again, about 8 x N light evaluations a pixel (N up to 128). A compact list
   a pixel, built once. Sure: from reading; the old pass only.

## The renderer

9. **A full-window pass for every glass draw** (lane H). `xgpu_vulkan_stream.c` glass_trace (and lt2's glass, which
   keeps its shape): each glass draw clears the window-sized layer, draws it and runs a window-sized kernel, each with
   full barriers. A screen rectangle per draw, or all glass layers gathered and traced in one compacted pass. Gain:
   grows with the glass draws, several 0.1 ms on glass-heavy levels. Sure: of the structure; counts not measured.
10. **No buffer can be freed once the GPU may read it** (lane H). `xgpu_vulkan.c` has no deferred
    xgpu_vulkan_buffer_destroy, so a buffer that must grow (lt2's reflection list at a higher resolution) leaks the
    old one: a few MB each time. Sure: high.

10a. **Rays that leave out an object walk every triangle** (lane F). lt2's set has no scene_candidates (the old pass's
    twin of the scene), so lt2's rays that must skip a light's owner or the receiver's own object walk with
    gl_RayFlagsNoOpaqueEXT. Bind the twin to lt2, or (with finding 3) drop the twin and use a mask bit everywhere.
    Sure: medium on the cost in object-heavy views.

10b. **The world AO block re-uploaded whole each submission** (lane G). `xgpu_vulkan_world_ao.c`
    xgpu_vulkan_world_ao_block: about 11.3 KB, 8 KB of it the proxies' cell masks, sent even when nothing moved. A
    few KB a frame. Sure: high.
10c. **No host getter for the structure's bounds or the world AO block** (lane G). `xgpu_vulkan_rt.c`,
    `xgpu_vulkan_world_ao.c`: why lt2's probe grid follows the camera, not the level, and why its proxies are copied
    on the GPU from the upload ring. A bounds getter allows a coarse whole-level cascade.
10d. **The sky map's colour only at full resolution** (lane G). `lt/sky.glsl`, `xgpu_vulkan_lt_sky.c`: its pyramid is
    luminance alone, so a wide cone's ray (a probe's, a rough reflection's) point-samples the colour and aliases on a
    detailed sky. A small colour mip chain. Quality. Sure: medium.

10e. **A device buffer written mid-frame is renamed: copied whole, its indirect use dropped** (lane C). `xgpu_vulkan.c`
    buffer_rename from xgpu_vulkan_buffer_write: the new buffer has BUFFER_USAGE (no INDIRECT_BUFFER_BIT) and the old
    one's bytes copied (lt2's bake texels: 192 MB). A bug for lt2's indirect dispatches. Given to lane A to fix now.
10f. **The old store's kept half always allocated** (lane C). `xgpu_vulkan_rt.c` RT_STORE_TEXEL_BYTES * 2: the
    workbench checkpoint's copy, 192 of 384 MB at 2M texels; only when the workbench asks. Sure: high.
10g. **The old store's gather reads a store still filling** (lane C). `lt/store_bake.glsl`, STORE_GATHER_CLEAR in
    `xgpu_vulkan_lt_indirect.c` indirect_store_frame: the half-way clear removes only part of the start-up bias; lt2's
    frozen rounds avoid it. May explain part of b30's darker store. Sure: medium.
10h. **The light tree's kernels every frame** (lane C). `xgpu_vulkan_lt_indirect.c` indirect_light_tree: TREE_EMIT,
    MATERIALS, LEAVES and KEEP run when nothing changed; gate them on an animated value changing. 0.05-0.2 ms.
    Sure: medium.
10i. **lt_table rebuilt whole every frame** (lane C). `xgpu_vulkan_lt.c` lt_table: CPU, under 0.1 ms. Sure: high.
10j. **No destroy for device buffers** (lanes C, F, H). lt2's bake is allocated at its most (192 MB texels, 8 MB list)
    once; a deferred destroy sizes it per map and saves up to about 150 MB of video memory on small maps.

10k. **The objects' shapes built for the old pass too** (frame lane). `port/linux/game/world_ao.c` world_ao_window_begin
    builds them whenever the ray-traced lighting is on, for lt2's movers; the old pass never reads them. Gate it on
    lt2 (a capability the host sends) if the old pass stays. The world AO's CPU part a window.

10l. **world_ao_grid built every window with the ray-traced lighting on** (lane G). `port/linux/game/world_ao.c`
    world_ao_window_begin: nothing reads the grid under lt2 (only the shapes); skip it when world_ao_mode() is 0. Its
    CPU time. Sure: medium on the size.

## lt2's own

11. **Two full barriers around every lt2 dispatch** (lane H). `xgpu_vulkan_outside_begin` and `_end` drain the GPU
    around each dispatch, even between independent ones; a dispatch's written slots allow one narrow compute barrier.
    Most of lt2's dispatches depend on the one before, so the waste is between the independent ones: lane A's kernel
    times show it at checkpoint 1, then the frame lane narrows them. Gain: up to 0.1-0.3 ms a frame (unmeasured).
12. **A fresh descriptor set for every dispatch** (lane H). `xgpu_vulkan_lt2.c` lt2_set writes 4 x 80 images, 16
    buffers and the rest each dispatch: CPU time on the render thread. One set kept per slot state, with the uniforms
    a dynamic offset. Pools overflowing was a bug, fixed (9196dd1d8).
13. **A whole outside section for a 16-byte clear** (lane H). `xgpu_vulkan_lt2_fill`: two full barriers for a counter;
    clear it in the kernel before it, or ping-pong two headers. About 10 us. Sure: high.
14. **Mirrors blurred by the upsample** (lane H). `lt/lt2_scale_up.comp` upsamples the reflections' half with the
    diffuse light's surface filter; at scale 2 a mirror's view-dependent image smears. Trace mirror pixels at the
    output's resolution (the FULL slots), or a narrower filter that weighs roughness. Quality; sure it shows on b30's
    mirrors at native 4K.
14a. **Every bound image counted as read** (lane F). `xgpu_vulkan_lt2.c` lt2_begin passes every slot to
    xgpu_vulkan_outside_begin as read; a kernel's own reads would do. Small CPU time. Sure: medium.
14b. **Counter resets as whole outside sections** (lane F). `xgpu_vulkan_lt2_direct.c` resets its indirect words with 3
    fills (6 full barriers); one reset kernel, or the frame before's last kernel clearing them. A few us each.
14c. **One indirect group a tile on x** (lane F). At 8K about 129,600 groups, past AMD's 65,535; fold the count into x
    and y. Irrelevant at 4K. Sure: high.
14d. **The bake without the suns' visibility** (lane G). Every reader of a bake hit (the probes' rays, the
    reflections' hits) traces its own sun shadow ray; the still sun's visibility baked per texel makes a lookup the
    whole still answer. About half the probe fill's rays outdoors, a ray a reflection hit. Asked of lane C.
14e. **The clock set back by every cut** (lane G). `xgpu_vulkan_lt2.c`: fixed (it counts from lt2's first frame).
14f. **Objects not shadowed by other objects** (lane G). The final applied the objects' proxy shadows at structure
    pixels alone (a weapon under a Warthog fully lit). The contract now has the share at object pixels too.
14g. **The movers view mixes two units** (lane G). `lt/lt2_final.comp`'s LT2_VIEW_MOVERS: objects as absolute light
    times albedo, the structure as a 0-to-1 share, so shaded objects read black on white. Show both as light, or the
    objects' over the bake's nearby. Sure: high.
14h. **The bake's still direction is the lamps' alone** (lane G). Lane C's still direction is about 0 outdoors; the
    gather's first moment (the bake's dominant direction) would give the sky's and the bounce's light a direction, so
    objects cast directional soft shadows on it outdoors. The look. Sure: medium.
15. **Two narrow suns share one visibility in the reflections' highlight** (lane H). `lt/lt2_reflect_trace.comp`
    reads the direct image's one a for every sun; per-sun visibility from lane F would separate them. Rare in Halo's
    maps.

## Measured by the frame lane

16. **Pass times attribute a render pass to the owner current at its end** (#1717's ceiling test): the pre-pass and
   about 3 ms of light-pass work were counted under the wrong labels. Lane A fixes it for lt2's kernel times.
17. **The old upsampler's last fallback borrows light from another surface** (`lt/scale.frag` UP: "the nearest drawn"
   of any owner), which leaks light across edges at thin objects. lt2's upsample never does, and counts the pixels
   instead.
18. **DLSS's Auto render scale applied only under Ray Reconstruction** (`d3d8_device.c` render_scale_dlss_auto): with
    Super Resolution it drew native 4K. Fixed on rt2/lt2 for every DLSS upscale of the ray-traced view.

## Lane H, round 3 (the highlight's albedo ratio)

- goat-rig run's private network (`unshare -rn`) hides `debug.telnet_console` from the host, and run.sh can't pass `--no-netns`. Classic's pass globals (`rasterizer_environment_*`) can't be switched in a headless A/B. Fix: a `debug.console_startup = "<commands>"` setting, which every lane's classic comparisons would use. Small.
- lt2 has no counterpart of classic's specular lightmap pass. Outdoor metals get their highlights from it. LT2_IMAGE_STILL_DIRECTION already holds the dominant direction: a lobe toward it × still direct × the same albedo ratio would add it, with no rays. Queued.
- Classic's highlight is the light's brightness × the shader's tint, with no light hue (`specular_light_brightness` is per light). Relayed to lane F.
- The backend has no shader names, so material logs work by index only. Fix: a names record (index, tag path) from the game at load. Small.
- Specular pass with no reflection: the compose's albedo is 0 there. Proposed fix: the material pass puts the specular-pass albedo in the specular-albedo target where the reflection albedo is 0, with one bit to say which it holds. Not built.
- Decided (maintainer): the changing lights' highlight keeps the light's colour. Classic's specular pass uses only the light's brightness, an era limit (the combiner's two constants hold the material's specular colours). lt2 departs from classic here on purpose.

## Lane F, round 3 (the changing lights' highlight)

- **Every stock surface reflects as a mirror** (lane F). `xgpu_spirv.c` lt_e1_guides writes the guides' roughness byte only from an ORM map, so it is 255 ("none known") on every stock map, and `lt/lt2_reflect_trace.comp` takes 255 as a mirror. The reflections are sharper than classic's and alias more. The fix: the material's own roughness (vis triangle, its eval record, environment_roughness), as lane F's highlight does, or the pre-pass writing environment_roughness into the guides. Sure about the 255; the size of the visual difference is not measured. Given to lane H.
- **lt2_direct.comp is most of lane F's cost**: 0.6-0.85 ms at 1080p on b30, up to 7 shadow rays a pixel in light tiles, with NoOpaque walks where a light has an owner. Options: a cap of 4; half-resolution rays for lights whose shadow is soft at the pixel; the scene twin (finding 10a). Measured; the gain depends on the choice.
- The highlight costs +0.014 ms (lane F's A/B, two pairs).

## Checkpoint 2's gates (lane D)

- Passed at 5541a8575: the Android build (its import check included); `tools/scorecard/identity.py --repeat` (6 scenarios bit-identical, twice); `tools/test_render_stream.py`.
- **A b30 demo's playback parts from its recording at tick 1160 ("hud unit interface")**: lt2 on, off and the old pass alike, and master too, so not lt2's. The demo ends at 1186, when goat-rig quits the recording run; perhaps the HUD's state at the quit. Check, or say so in `docs/demos.md`.
- AGENTS.md lists `tools/test_render_replay.py`, which does not exist.
- omarchy's python3 has no pytest.

## Checkpoint 2's reference check (lane C, b30 1814 frame 600)

- **Verdict: lt2 is correct, not darker.** Against a converged one-bounce reference, all structure: lt2 +2.1%, old pass -2.0%. Sunlit ground +1.9% (neutral); the lamp-lit doorway +11.7% (multi-bounce over a one-bounce lower bound).
- **The cool shade (the teal cast):** shaded ground blue +9.3%, red and green about -4%. About half is objects missing from the bake (scenery rocks and trees are object instances; the bake's rays see the structure alone). The other half is objects' warm bounce onto still ground (lt2's sun bounce in shade is 8-24% low), plus about 5% of blue unexplained. Fix: a STILL instance bit for scenery that never moves, which the bake's rays include (given to lane C); objects' bounce in the movers' term (asked of lane G).
- **Scenery boulders black in lt2** (no light at all): the most visible error. Given to lane G.
- **halo_replay doesn't link on rt2/lt2** (host_kernel_times): rt2_bench can't run on the branch. Given to lane A.
- **rt2_bench has no lt2 view**: an lt2 light view and mask views in halo_replay's view_read. Given to lane C.
- **The old pass is 3-6% under the reference in open shade**, 6.5% in the doorway, probably the radiance cache's under-delivery (#1713). Medium sure.

## Round 4 (the new features), lanes A, F, I

- **Auto exposure's key**: derived at first from sunlit ground alone (0.36), 3.3 stops above a b30 outdoor frame's metered light, which is half shade; now the meter's own median on b30's outdoor frames (0.036). The meter itself was right (checked against the picture). Whether dark rooms lift enough is the maintainer's call on the Beta (XGPU_HDR_CAMERA_STRENGTH 0.65; 0.75 if too dark).
- **The stair-step on floors and ceilings** (the maintainer's find): a pixel lit by every light in its tile's merged list (the union of its pixels' 4-unit cells), so a light listed by one cell lit whole tiles. Now each pixel's own cell list, and a smooth trace weight instead of a cap and a drawn light. Fixed (lane F), confirmed by one picture.
- **The door panels' orange, dim highlight**: the highlight reaches the screen through the reflection albedo (ratio x T_refl), small and tinted on those panels; any clamp or precision there tints and dims it. Not a table entry: given to lane H (the specular-pass albedo on its own path).
- **Effects in reflections cost 0.32-0.37 ms** (0.12 the build, 0.19 the trace's candidate tests). Next: a per-ray cap of layers, or the effects' BLAS as one more instance of the scene's TLAS (one walk, one build fewer).
- **The scene's TLAS build is 0.30 ms every frame**, and any AS build here has about 0.05-0.1 ms fixed; full barriers in outside work serialize early AS builds.
- **run.sh's guard** `pgrep -f Applications/OpenH1/...` matched its own ssh command line; now `[A]pplications`.

## Overnight checkpoint (round 5)

- **Findings 10k and 10l withdrawn** (lane D): the world AO grid's centre is the eye, and the pre-pass's distance word is measured from it (xgpu_spirv.c's world_ao_inputs), which lt2's lt2_surface and the old pass rebuild every point from. Zeroing the grid under the ray-traced lighting (40fcaf385) put every point at the world origin's distance: lt2's picture about 3x darker, caught by the checkpoint, bisected and reverted (3b185ac71). The cells and shapes also have readers (world-AO draws that compute their own occlusion). Any change here must keep grid[0].xyz = the camera.
- **The still objects**: the facts reach the backend with every list (counts match), but the live game classes 0 objects still on b30, against the tag survey's ~97%. Lane C to find the run-time difference in world_rt_source_still.
- **The old pass's pictures need longer runs**: the light store's fill (about 28 s) outlasts a 45 s run before frame 300.
- **The boulders' halos are still missing** after the bake waits for the scenery placements and counts them (lane C, f8f1e4439) and with a fresh bake: the placements are structure instances (mask 1), which the bake's rays (0x41) take, so the cause is in the bake's near-field occlusion (its rays' offset or minimum t, the lattice's resolution against a halo's size, how the sky's share is gathered), not in what the scene holds. lt2_reference.py's numbers are unchanged by both fixes. For the next round, with lane C.
- **Validation**: the render-pass errors lane C's world AO upload introduced are fixed (fb62a20f3); the three kinds left (micromaps' pInfos-07515, OpEntryPoint-08743, vkCmdDraw-None-09600) predate this round.
- **The door panels** (lane H, 87604f7ab): its rewrite of lt2_final had dropped lane F's still lamps' highlight; restored. HALO_LT2_HIGHLIGHT_VIEW=1|2|3 shows the panels' specular-pass albedo pale (right) and the light reaching them orange (the level's warm lamps): the highlight is orange-yellow and weaker than classic's white, which takes a light's brightness alone. Keeping the light's colour (the maintainer's decision) versus classic's white for still lamps is the maintainer's call; the strength gap is a separate item.
- **Leads for the day round.** Halos (lane C): the bake's lattice is 1.34x the lightmap's texel, coarse on open sand; a rock's halo (under 1 wu) may fall between texels and be blurred by the hat basis and the gather's smoothing. Check the texel spacing under the rocks (rt_store_r) first; fixes would be a finer lattice near placements or a per-pixel near-field term. Panels' strength (lane H): compare HALO_LT2_HIGHLIGHT_VIEW=3 on the panels with classic's dynamic-light specular pass alone, to tell the lamps' light from the lobe's shape.
- **AMD (RADV) drew a black world** (fixed, lane B, d3f2adee7): XGPU_VULKAN_USAGE_STORAGE only made storage images where ray_reorder (NVIDIA's SER) exists, so on RADV every lt2 image was sampled-only and every write went to the 1x1 stand-in. New XGPU_VULKAN_USAGE_COMPUTE; a dispatch writing a non-storage slot now warns. First AMD numbers (8060S, 2560x1440 lit at 720p, no DLSS): GPU 22.9 ms p50; lt2_direct 1.32 ms and lt2_scale_down 0.90 ms are the largest lt2 kernels there.
- **The map sweep** (23 stock maps): no crash; GPU p50 3.3-5.9 ms at 4K lit at 1080p. Found: indoor maps (putput, ratrace, chillout) never bake ("no samples until the sky map is whole", their sky never drawn), so lt2 is black there (lane C); a barrier on an unbegun command buffer after the probe grid loads a cached bake, bloodgulch (lane G); HALO_NETWORK_TEST_PLAYERS=2 under goat-rig --map does not give split screen, so split screen is untested.
- **Fixed after the sweep**: indoor maps never baked (the sky map never whole; lane C: a 4 s bound, then a skyless bake with its own cache key); a first visit's reflections overbright (lane H's reflection scales measured in the frame a bake became whole, before the GPU saw it; lane C: the bake's ready and serial latched per frame); barriers recorded on submitted command buffers (lane G's movers upload, lane B's lt2 section close: an upload may submit); the micromaps' triangle arrays aligned to 256 (lane B). Validation on bloodgulch now shows only OpEntryPoint-08743 and vkCmdDraw-None-09600, both older.
- **AMD round** (8060S, RADV): the per-tile direct-light split reached 128 VGPRs and 8 waves but was not faster (about 1.6 ms before, 1.7 after), so it was undone (cbcc7a621); the RADV-only register cuts stay (lt2_direct 208 to 176 VGPRs, a third fewer instructions). More waves did not hide the ray latency: AMD's direct cost is likely RADV's shader-code BVH walk, so fewer or shorter rays (the fill's 2 rays, the suns' 4096-unit reach) are the next levers, both picture-affecting. tools/radv_stats.py gives RADV's VGPRs, waves and spills offline on any Linux box with Mesa's drm-shim (~/radv on the 5900x).
- **The upsample is bound by its output, not its arithmetic, on the 4090**: halving its instructions (lane B, 1299b7172: 4231 to 2114 on RADV, 96 to 64 VGPRs) left it at 0.65 ms at native 4K scale 2. It writes the light image, RGBA32F at twice the output's width: about 265 MB a frame at 4K. A narrower light image (RGBA16F, half the bytes) is the lever, but the image is the compose's and Halo's shaders' contract, and lane H's packed highlight uses the left half's 32-bit alpha. Weigh together, with the compose.

## Option B: no light image at the output's resolution (2026-12-03, 08c7fa201)

The compose reads lt2's light at the lighting's resolution and upsamples it at its own pixels
(lt/lt2_light_read.glsl); lt2_scale_up and the 2W x H RGBA32F image at the output's resolution are gone.
- Picture, the replay service at frame 600 of b30 held (exact: the new build twice identical): scale 1 bit for bit
  the old build's; scale 2 within 2 of 255 on 0.85% of the pixels (the upsample's half-float tile gone).
- 4090, 4K, b30 demo (75 s, interleaved): scale 2 p50 9.16 / 9.25 -> 8.88 / 8.88 ms, mean 9.41 -> 9.05; scale 1
  5.86 -> 5.83 (none expected); the old pass 17.67 -> 17.66 and classic 4.08 -> 4.09, unchanged.
- Radeon 8060S, 1440p, one 60 s run: p50 17.22 -> 16.91, mean 17.32 -> 17.09 (p90 18.57 -> 19.03, one run).
  Kernels: scale_up's 1.51 ms gone, the compose's 1.36 -> 1.72 ms (it does the upsample's walk now). The frame
  gains about a quarter of the kernel sum: scale_up overlapped other work.

## Drift from classic (step 0, 2026-12-04)

Step 0 of making lt2 look like Halo: how far lt2 is from the classic look today, per scene and per region, and
what makes it. Measured only; nothing of lt2 changed. The aim (the maintainer's): lt2 is the original's light
terms, times what each light reaches, plus bounce; with shadows and bounce off it is the original. GOAT Classic
(`display.dynamic_lights` not `"enhanced"`), measured against the Xbox at 1.1/255 mean on a30, is the reference.

### What lt2 is today (read from the code)

- **Still light** is baked again physically from the light sources, the sky and bounces. No lt2 kernel reads a
  lightmap's colour (only its texel density). The compose replaces the lightmap passes with lt2's light times the
  albedo plus emission. Nothing calibrates it to the lightmaps.
- **Objects** are lit from probes the bake fills, not by the game's object lighting.
- **Exposure:** `display.rt_auto_exposure` is on by default (-1 to +2 stops, partial adaptation, its key fitted to
  b30's outdoor classic frames, `xgpu_hdr.h`), because lt2's interiors, lit by bounces alone, come out darker than
  their lightmaps. The view is also tone mapped (Khronos PBR Neutral on SDR) whenever the ray-traced lighting is
  on; the original has no tone map.
- **Reflections** are traced and replace the cube map's term, scaled per level to the cube maps' mean brightness.
  The maintainer has decided to keep them.
- **Fog** is Halo's own parameters, modulated by the light.

### How it was measured

`tools/lt2_classic_drift.py` (its docstring has the details). Each level is played three times on omarchy at
1280x720 (its Radeon 8060S, RADV: the 3090 there has no queue that presents), the campaign started, the AI erased,
the script's camera held at each scene, a fixed frame time (1/60 s) and the rig's seed, so every run shoots the
same game moment: **classic** (the menu setting off, rt2_clips.py's true classic settings), **lt2** (the menu
setting on, everything else default: what players see, `HALO_RT_EXPOSURE_DEBUG` logging the exposure) and
**raw** (lt2 with `debug.screenshot_halves`, which skips the tone map and with it the exposure: the light at
exposure 1, as half floats, and `HALO_LT2_VIEW=cycle:16` with eight shots 16 frames apart at each camera: every
lane's view from the same run). lt2 at exposure 1 with the tone map is the raw light through `hdr_neutral`,
computed. The raw shots' views are named by the cycle's one unknown, its phase, chosen so that the none views
match the lt2 run's pictures (to about 0.01 stops, every other naming 0.04 or more). lt2's bakes are shared
through `HALO_LT2_BAKE_CACHE`; a50's bsp 2 (1137 lamps) and c10's bsp 0 (448) take longer than the timeline gives
them (the bake takes at most 8 ms of GPU a frame, `LT2_BAKE_BUDGET_MOST_MS`, whatever `HALO_LT2_BAKE_MS` asks), so
a warm lt2 run (`--warm 75`) baked them first; each lt2 and raw run's log was checked for every BSP's bake whole
(or read whole) before its shots.

Each lt2 variant is compared with classic in linear light (Rec. 709 luminance): the mean log2 ratio in stops
(additive: lt2 = exposure + tone map + bake, exactly, over a region), its per-pixel rms, the contrast (the std of
log2 luminance, lt2's less classic's), Oklab's chroma ratio and the hue shift of the mean colour, and the 0.5th
(black), 5th and 95th percentiles as 8-bit sRGB values; over a 4x3 grid, the whole frame, the pixels lt2 leaves
unlit (every view draws them alike: the sky, and on a50 the ground, below) and the rest. The text overlays (the
PRACTICE mark, tutorial hints) are left out where classic and lt2 draw them alike.

### Scenes

| Scene | Level, BSP | Camera (x y z yaw pitch) | What |
|---|---|---|---|
| b30_door_in | b30, 0 | 6.0 20.2 11.2 180 -4 | inside the underground complex's entrance hall, facing the doorway (bsp 0's portal 174: sky cluster 32, skyless 24); its shut panel in front |
| b30_door_out | b30, 0 | -4.1 20.2 11.2 0 -4 | in the doorway's outer frame looking into the hall, its lift at the far end |
| b30_beach | b30, 0 | -73.0 16.0 3.4 50 -9 | the beach in daylight, a Pelican, the cliff (the outdoor daylight scene) |
| a50_base_in | a50, 2 | 21.73 -16.38 -21.08 90 -4 | inside the Covenant base's red-lit antechamber (portal 35: skyless 72, sky 64), facing its door |
| a50_base_out | a50, 2 | 21.73 -8.38 -21.08 270 -4 | outside it at night, facing the open door |
| a10_cryo | a10, 0 | -62.25 1.2 0.91 15 -9 | the cryo bay, a hangar-sized lit room |
| a10_corridor | a10, 1 | -7.02 -2.9 0.53 180 -4 | a ship corridor, ceiling lamps, a door at its end |
| c10_swamp | c10, 0 | -138.0 -41.5 39.8 305 -6 | the swamp at night in fog and rain, from the player's start |
| c10_facility | c10, 1 | -53.16 -6.05 2.86 0 -9 | the facility's first room below the swamp |
| d40_dark | d40, 4 | -92.43 -5.21 8.11 300 -9 | a dark maintenance room under yellow ceiling lamps |

The thresholds come from `lt2_classic_drift.py doors <level>` (the cluster portals between a sky cluster and a
skyless one) and a classic survey of both sides (`survey`). c10's bsp 0 has none: its facility entrance shares
the swamp's sky clusters, so c10 is the swamp and the facility's first room. a10's window rooms (bsps 4 and 6)
could not be reached by `switch_bsp` after bsp 1, so a10 is the cryo bay and a corridor. a50's game stops drawing
the script's camera from about 62 s, so its cameras come before.

### Numbers

The surfaces (the frame less the unlit pixels and the overlays). lt2 = exposure + tone map + bake, in stops: the
exposure is lt2 over lt2 at exposure 1, the tone map lt2 at exposure 1 over the raw light, the bake the raw light
over classic (lt2's own light, the bake and the direct and reflected light, against the lightmaps). "black",
"p5" and "p95" are classic/lt2. The lanes' column is each view's share of the still, direct and reflect views'
sum (the views do not add up to the picture: the reflect view is brighter alone than its part in it, so these
are indications).

| Scene | Place | lt2 (stops) | exposure | tone map | bake | bake rms | contrast | chroma | hue | black c/l2 | p5 c/l2 | p95 c/l2 | still/direct/reflect |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| a10_cryo | indoor | +0.12 | -0.00 | -0.00 | +0.12 | 1.49 | -0.75 | x0.85 |  | 0/4 | 2/7 | 109/80 | 45/2/53 |
| a10_corridor | indoor | -0.02 | -0.04 | -0.00 | +0.02 | 1.50 | -0.49 | x0.88 | -4 | 1/6 | 10/17 | 104/79 | 41/4/54 |
| a50_base_in | indoor | +0.20 | +0.90 | +0.00 | -0.70 | 1.90 | +0.14 | x1.38 | -49 | 1/4 | 4/8 | 53/112 | 1/0/98 |
| a50_base_out | outdoor | +0.37 | +0.57 | +0.00 | -0.20 | 1.52 | -0.08 | x1.11 | -35 | 0/0 | 0/0 | 52/61 | 2/1/97 |
| b30_door_in | indoor | +1.42 | +0.38 | +0.00 | +1.04 | 2.02 | -0.48 | x0.81 | +61 | 1/1 | 3/5 | 58/71 | 51/6/43 |
| b30_door_out | threshold | +1.22 | +0.60 | +0.00 | +0.61 | 1.07 | +0.62 | x1.30 |  | 2/0 | 5/2 | 36/72 | 63/10/27 |
| b30_beach | outdoor | -0.59 | -0.99 | -0.00 | +0.41 | 0.89 | -0.10 | x1.18 | -18 | 23/21 | 30/29 | 175/145 | 25/56/19 |
| c10_swamp | outdoor | +1.26 | +0.88 | +0.00 | +0.38 | 0.62 | -0.04 | x1.40 | +16 | 6/15 | 8/19 | 52/74 | 35/32/34 |
| c10_facility | indoor | +0.97 | +0.08 | -0.00 | +0.89 | 1.01 | -0.09 | x1.77 | -0 | 6/13 | 14/25 | 44/56 | 40/21/38 |
| d40_dark | indoor | +0.23 | +0.77 | -0.00 | -0.53 | 1.10 | -0.31 | x0.89 |  | 8/8 | 11/19 | 60/52 | 52/20/28 |

The exposure each lt2 run's log gave agrees (b30's beach -1.00 stops, the darker bound; the b30 hall +0.39 to
+0.46). The unlit pixels: b30's beach sky -1.00 stops (the exposure alone), a50_base_out's 27% of the frame +0.68.
Each scene's 4x3 grid (lt2 | raw, stops; rows top to bottom), from `table.md`:

```
a10_cryo           +1.15 +1.34 +0.77 +0.87 | +1.13 +1.34 +0.78 +0.88
                   +0.24 -0.61 -0.14 -0.37 | +0.25 -0.60 -0.13 -0.37
                   -0.54 -1.18 -0.84 +0.72 | -0.53 -1.17 -0.83 +0.72
a10_corridor       -0.55 +0.78 +1.02 -0.35 | -0.49 +0.80 +1.04 -0.31
                   -0.63 -0.12 +0.33 -0.43 | -0.60 -0.08 +0.38 -0.38
                   +0.62 -0.93 -0.66 +0.66 | +0.67 -0.88 -0.61 +0.71
a50_base_in        +1.35 +1.15 +0.24 -1.09 | +0.47 +0.27 -0.65 -2.00
                   +0.84 +0.61 +0.36 -0.10 | -0.07 -0.29 -0.55 -1.00
                   +0.79 +0.21 -0.71 -1.21 | -0.12 -0.70 -1.62 -2.13
a50_base_out       -0.28 +0.24 +0.73 +0.81 | -0.95 -0.41 +0.07 +0.15
                   +0.09 -0.14 +0.83 +0.55 | -0.29 -0.75 +0.21 +0.21
                   +0.65 +0.66 +0.64 +0.65 | -0.01 -0.01 -0.00 -0.00
b30_door_in        -0.28 +2.37 +2.42 -0.20 | -0.66 +1.99 +2.04 -0.58
                   +0.75 +2.57 +2.77 +0.24 | +0.38 +2.19 +2.38 -0.12
                   +0.72 +2.73 +2.86 +0.12 | +0.33 +2.35 +2.47 -0.26
b30_door_out       +1.41 +1.63 +1.42 +1.04 | +0.79 +1.02 +0.81 +0.42
                   +1.50 +0.60 +0.82 +1.08 | +0.88 +0.03 +0.22 +0.46
                   +1.80 +0.45 +1.49 +1.35 | +1.18 -0.08 +0.89 +0.73
b30_beach          -1.00 -0.96 +0.19 -0.03 | +0.01 +0.04 +1.19 +0.96
                   -0.73 -0.49 -1.40 -1.35 | +0.29 +0.50 -0.41 -0.36
                   -0.46 -0.40 -0.43 -0.44 | +0.49 +0.60 +0.57 +0.56
c10_swamp          +1.12 +1.35 +1.85 +1.27 | +0.18 +0.44 +0.85 +0.13
                   +1.35 +1.55 +1.39 +1.10 | +0.61 +0.79 +0.52 +0.17
                   +0.90 +0.96 +1.18 +1.07 | +0.06 +0.17 +0.43 +0.21
c10_facility       +0.97 +0.51 +1.00 +1.35 | +0.90 +0.43 +0.93 +1.27
                   +0.81 +0.69 +1.00 +1.05 | +0.73 +0.61 +0.94 +0.98
                   +1.04 +1.08 +1.02 +1.08 | +0.97 +1.01 +0.95 +1.00
d40_dark           +0.54 -0.36 -0.28 +0.27 | -0.23 -1.12 -1.00 -0.50
                   +0.85 -0.33 -0.76 +0.46 | +0.08 -1.09 -1.51 -0.31
                   +1.00 +0.03 +0.53 +0.86 | +0.23 -0.73 -0.25 +0.09
```

The pictures stay out of git, in `~/dev/lt2-baselines/2026-12-04/` on the maintainer's Mac: `<scene>.png` (classic |
lt2 | lt2 at exposure 1 | lt2 over classic, red brighter and blue darker, 3 stops full), `<scene>_terms.jpg` (the
still, direct, movers and reflect views at exposure 1), `results.json` (every region's numbers) and `table.md`.

### Conclusions

- **Indoors lt2 is 0 to +1.4 stops off classic (the mean over a scene's surfaces), outdoors -0.6 to +1.3.**
  Indoors: a10 +0.1 and 0.0, a50 +0.2, d40 +0.2, c10's facility +1.0, b30's hall +1.4. Outdoors: b30's beach
  -0.6, a50 +0.4, c10's swamp +1.3. The means hide most of it: the raw light's per-pixel rms against classic is
  0.6 to 2.0 stops (1.3 on average), with cells of a 4x3 grid 1 to 2.5 stops apart within one frame (a10's cryo
  bay +1.3 at the ceiling, -1.2 on the floor; a50's antechamber +0.5 to -2.1).
- **What makes it**, averaged over the ten scenes: the exposure moves the surfaces by 0.52 stops (|mean|), the
  tone map by 0.00 (PBR Neutral is the identity below 0.8 and under 2% of any scene's pixels reach it), the bake
  (lt2's own light against the lightmaps) by 0.49, and by 1.3 rms pixel to pixel. As shares of the mean shifts,
  about half exposure, half bake, nothing tone map; of the whole per-pixel difference the bake is most of it.
- **The exposure and the bake often pull against each other, and where they do not they add.** In a50, d40 and
  on the beach the exposure (+0.9, +0.8, -1.0) cancels most of the bake's mean (-0.7, -0.5, +0.4): the exposure
  hides a bake that is too dark (a50, d40) or too bright (the beach) on average, not its shape. In b30's hall and
  doorway and c10's swamp the bake is already brighter than the lightmaps (+1.0, +0.6, +0.4) and the exposure
  lifts it further (+0.4, +0.6, +0.9): those come out 1.2 to 1.4 stops brighter than classic. The exposure's
  stated reason (interiors lit by bounces alone come out darker) holds only for a50 and d40 here; b30's and c10's
  interiors bake brighter than their lightmaps, a10's as bright.
- **The bake flattens and desaturates Halo's interiors.** Contrast is lower indoors (a10 -0.75 and -0.49, b30
  -0.48, d40 -0.31 stops of log std), the black level and the 5th percentile rise (a10 0 to 4 and 2 to 7, c10 6
  to 13) and the 95th falls (a10 109 to 80): the lightmaps' pools of light and dark become an even fill. Colour:
  the lightmaps' tints are lost (a10 x0.85, b30's hall x0.81 and its green turns teal, +61 degrees; d40's yellow
  lamps' pools x0.89 and the lamp faces pink-white), or a cold cast is added (c10 x1.4 and x1.8, blue; a50 red
  toward purple, -35 to -49 degrees). This is the bake (the raw light shows it; the exposure is a gain).
- **Reflections are a large part of lt2's interiors.** The reflect view is about half of the lanes' light in a10,
  27 to 43% in b30 and nearly all of it on a50's Covenant metal, where the still light is 1 to 2% (the views do not add up
  exactly, see above; the stock surfaces' mirror roughness, lane F's finding above, makes them sharp).
- **Objects drop out.** The Covenant crates in b30's hall and the Covenant gear in c10's facility go near-black
  under lt2 where classic lights them (blue in the difference pictures): the probe-lit movers.
- **a50's canyon floor is not lit by lt2.** Every lane's view draws it alike and its raw light equals classic's
  (the bottom row of a50_base_out: 0.00 stops raw, so +0.65 shown: the exposure alone over classic's lightmap).
- **The classic side of c10's swamp lacks the glowing mushrooms and grass tufts lt2's draws** (a drawing
  difference of the true-classic settings, not light): part of c10_swamp's +1.3 is them.
- **Next:** with shadows and bounce off lt2 should reproduce classic, so the bake's departure (its mean and its
  per-pixel shape) is the thing to fix, then whether an exposure is needed at all. The rerun below is the
  regression check.

### Rerunning it

The fast way (the replay mode): each level is recorded once, and lt2 is drawn again from the recording by the
replay of any later build whose game side is the same (lt2 is the host's renderer alone, so a lane's change of it
needs no new recording), with classic's pictures kept from the recording runs:

```sh
python3 tools/lt2_classic_drift.py record --build <ref> [--quick]   # once per game side (below)
python3 tools/lt2_classic_drift.py measure --build <ref> --quick --out DIR   # a50_base_in, b30_door_in, c10_facility
python3 tools/lt2_classic_drift.py measure --build <ref> --out DIR           # all ten scenes
```

The recordings are kept by key, `~/goat-rig/scratch/lt2-drift-replay/rec/<level>@<key>`: the build's game side
hashed as `tools/rt2_bench.py` keys its recordings (`rt2_bench_hosts.game_key`: every file but the replay side's and
the known non-render areas'), and this tool's staging. A build whose game sends the renderer something else (#1743's
vertex flags, say) has another key, and `measure` refuses it until `record --build` has made its recordings; a
stale recording is never replayed (`--recorded <key>` takes another key's, said in the output, for a deliberate
check).

`record` plays each level's classic and lt2 runs on omarchy as `all` does, with `HALO_RENDER_RECORD` and
`HALO_RENDER_MARKS=1`, keeps the game's own pictures of the
shots and finds each shot's frame in the recordings (the replay's `info` names the frames the game read a picture
back in: `target_reads`). `measure --build` builds the ref's replay and draws each scene in one play of the lt2
recording (three at once, goat-rig's picture slots, on omarchy's Radeon): its frame as players see it, every frame
from the BSP's switch played whole so that the exposure adapts as in the game, then that frame held (the world
still) while the raw views (none, vis, still, direct, movers, reflect) are switched in, 16 plays each, as half
floats (`HALO_TONE_MAP_SKIP=1`, the replay's `debug.screenshot_halves`; `rt_frames`' `"switch_env"` and
`"halves"`, docs/replay_protocol.md). It measures them against the kept classic pictures exactly as `measure`
does (results.json, table.md, the pictures), each scene's `views_check` giving the replay's build, frame, whether
the bake was whole and settled there, and the replayed lt2 against the game's own picture of that frame. The bake
is read from a cache per build (`~/goat-rig/scratch/lt2-drift-replay/bake/<key>`, the key a hash of the files that
drive the bake but are not in its own key: `BAKE_SOURCES`); a level whose bakes are not there yet is baked first
by holding each camera's frame until nothing of the bake is under way (`rt_frames`' `"until_baked"`), once per key:
no warm runs. The ref must hold the replay mode's hooks (the replay's and `xgpu_vulkan_stream.c`'s, PR below).

The old way, every variant a game run:

```sh
python3 tools/lt2_classic_drift.py doors b30                    # a level's thresholds (camera sites)
python3 tools/lt2_classic_drift.py survey b30 --build <ref> --out DIR   # classic pictures of both sides of each
GOAT_RIG_ALLOW_LONG="a50's and c10's bakes need a warm run" \
  python3 tools/lt2_classic_drift.py all --build <ref> --out ~/dev/lt2-baselines/<date> --parallel 2 --warm 75
python3 tools/lt2_classic_drift.py measure --out ~/dev/lt2-baselines/<date>   # the numbers again from the shots
```

The numbers above are build 45994c1a6 (`all --parallel 2`, then `shoot --levels a50,c10 --warm 75` as their bakes
were not whole at their shots, then `measure`): about 25 minutes on omarchy. `--warm` only matters where a bake is not in the rig's
cache yet (`~/goat-rig/scratch/lt2-drift/bake`).

## The still light anchored to the lightmaps (lanes C and G, 2026-12-04)

`HALO_LT2_ANCHOR` (on unless `0`). Lane C's still light at a structure pixel is the BSP's own lightmap (its page
sampled as classic's lightmap pass samples it, ^2.2: the compose's units) times the bake's ratio to itself low-passed
over the lightmap's texel, in luminance (`lt/lt2_still.glsl`, "the anchor"); lane F's suns at those pixels come in
the same ratio (the anchor image, lane C's own slot 1), not on top. Lane G's probes take the lightmap at their rays'
structure hits, keep a gain to the lightmap under each probe that an object's own light alone reads, and count a
still object's back face as a back face (probes inside the Covenant crates had read as black).

The 3-scene check (`lt2_classic_drift.py all --scenes a50_base_in,b30_door_in,c10_facility --classic-from <the
first full run>`, about 6 minutes), against the step-0 baseline (bake: the raw light over classic, the surfaces):

| Scene | bake mean before | after | bake rms before | after | chroma before | after | hue before | after |
|---|---|---|---|---|---|---|---|---|
| a50_base_in | -0.70 | +0.37 | 1.90 | 1.29 | x1.38 | x1.15 | -49 | -20 |
| b30_door_in | +1.04 | +1.30 | 2.02 | 1.64 | x0.81 | x0.87 | +61 | -22 |
| c10_facility | +0.89 | +0.51 | 1.01 | 0.67 | x1.77 | x1.44 | -0 | -1 |

Where the still light is what a pixel shows, it now matches classic: on the structure's pixels the still view alone
is -0.13 and -0.07 stops (median) off classic in a10, +0.27 in c10's facility, +0.41 in b30's hall. What is left:

- **Reflections (lane H).** Their hits are lit from the bake (`lt2_still_whole_at`), not anchored, and they add on
  top: a50's antechamber is 4.6 times its still light in reflections; b30's shut door panel is +2 to +3 stops from
  them. Anchoring their hits (`lt2_still_anchored_at`) is lane H's change.
- **The sun on lit ground.** On b30's beach the still view is -0.3 stops and the still and direct views together
  +0.76: the traced sun weighs about as much as the rest of the bake's light while the bake's own sun (its baked
  visibility, in the low-pass) is a fifth of that. Part may be classic's own incident shading, which the anchor does
  not reproduce: the lightmap pass darkens each texel by lerp(1, dot(bump, incident), v0.a) (the lightmap vertices'
  incident vector, not in the hit table), so a flat surface under a directional lightmap shows less than its texel.
- **The fog.** Lane V's lit air reads the probes against the sky's light (L / L_open): holding the probes to the
  lightmaps made c10's fog bright blue, so the air reads them as filled.
- **The Covenant crates** are lit now (they were near black) but darker and browner than classic's purple, whose
  colour is mostly their cube map's reflection (lane H's).

## The sun on lit ground: classic's incident shading (lanes C, D and F, 2026-12-04)

On b30's beach the anchored light was +0.38 stops over classic on the sunlit sand (the lower half of the frame, the
raw light at exposure 1), the traced sun about seven times the still light there. The anchor took the lightmap's texel
as what classic shows. Classic's lightmap pass shows less: it multiplies the texel, in Halo's gamma, by its incident
shading, (1 - v0.a) + v0.a max(dot(bump, incident), 0) (rasterizer_xbox_environment.c's _lightmap_draw,
`lightmap_incident_radiosity_enabled`, on by default), where its vertex shader (program 16) makes the incident
direction the lightmap vertex's incident radiosity vector normalized and v0.a that vector's length squared. The texel
holds the light at the triangle's normal with its cosine in (lt_sun_k.c's fit gives b30 k 0.99 across the cosine's
bounds), so flat ground under a sun that is not overhead is shaded twice by the sun's angle in classic, and lt2, which
took the texel whole and answered the bump again at the shaded normal, came out brighter. The bake's sun was not the
cause: its baked visibility and lane F's traced sun use the same power and cosine (lt2_still_sun_light,
lt2_suns_shine), and the bake was read from the disk cache whole.

The fix: the game puts each structure vertex's incident radiosity in its hit-table vertex's flags (bits 1-30,
xgpu_stream.h's `XGPU_WORLD_RT_VERTEX_INCIDENT_*`; render-only, the bake's key masks them), lane C multiplies the
anchored lightmap by the incident shading at the pixel's bump (^2.2, `lt2_still_incident`) and takes the bake's ratio
at the interpolated normal, and lane F traces the anchored suns at the interpolated normal: the bump's response is
classic's alone. The suns at the output's resolution (`HALO_LT2_SUNS_FULL`, off by default) were not anchored at all;
they are now. The fixtures the lightmap tool baked, lit live (dynamic_lights.c's baked lights) and the glows standing
where the lightmap lights are flagged `LT2_LIGHT_LIGHTMAP` and left out where the still light is anchored.

Measured with `lt2_classic_drift.py all --scenes b30_beach,a50_base_out,d40_dark --classic-from` the step-0 anchor
run, master (4b88b339e) against the fix, the raw light at exposure 1 against classic, mean log2 of the luminance ratio
over the surfaces (the sky and the overlay left out) and over the lower half (b30's sunlit sand):

| Scene | Region | still | direct | still + direct | the picture |
|---|---|---|---|---|---|
| b30_beach | surfaces | -1.01 -> -1.22 | -0.04 -> -0.29 | +0.80 -> +0.55 | +0.42 -> +0.16 |
| b30_beach | lower half | -2.11 -> -2.48 | -0.03 -> -0.49 | +0.47 -> +0.02 | +0.38 -> -0.09 |
| a50_base_out | surfaces | -0.28 -> -0.32 | -1.32 -> -1.49 | +0.37 -> +0.32 | +0.11 -> +0.07 |
| d40_dark | surfaces | -0.73 -> -0.79 | -3.52 -> -3.52 | -0.40 -> -0.45 | -0.51 -> -0.57 |

What is left:

- **d40's changing lights.** The +0.4 stops the step-0 anchor run (65f3671d8) gave them is not on master: there the
  direct view is 3.5 stops under classic at d40_dark (about a tenth of the light), the same with the fix, and no
  fixture lit live reaches that camera (leaving them out changed nothing there). d40_dark is now 0.5 stops darker than
  classic, its still light, not its lights.
- **The bump's length.** Classic dots the bump map's filtered texel as it is (shorter than 1 where its mip level
  averages its normals); lt2 has only the shaded normal's direction (the guides'), so at a distance a noisy bump's
  incident shading is a little lighter in lt2 than in classic.
- **Recordings.** A render-stream recording made before this carries no incident radiosity: replayed, its incident
  shading is 1 (the light as before the fix). The replay loop needs recordings made again for it.

## The reflections anchored to classic's cube term (lane H, 2026-12-04)

`HALO_LT2_REFLECT_ANCHOR` (on unless `0`; `0` is the materials' scales alone, as before). Where a pixel's material has
a cube map, its reflection is classic's reflection term there (the cube map's texel along the reflected direction
through the material's own combiners, per unit of the compose's specular albedo: `lt2_scale_classic_at`) times the
traced radiance's ratio to the mean of its surface's traced reflection about it (the pixels of the same material
within 7 x 7 taps, 2 lighting pixels apart: `lt/lt2_reflect_anchor.comp`), the ratio held in luminance and in hue
(`lt/lt2_reflect_pixel.glsl`, "the anchor"). Over a door, a crate's face or a stretch of floor the reflection is as
bright and as tinted as classic's; within it the traced content (a window's sky, a lamp, an edge, a shadow) varies
about it. The reflections' structure hits are lit from the anchored still light, shaded by the lightmap pass's
incident shading as the pixels' own are; a model's anchored reflection takes classic's object reflection tint
(`object_lights.c`'s `build_distant_lights`) and distance fade (`reflection_fraction`), which the material pass's
albedo leaves out. Not anchored: a material with no cube map (a dynamic mirror), one the vis does not know (the
first-person weapon), one the material table gives a scale.

Two measures of the content were tried first and dropped: the light the surface receives, and the probes' light
along the ray. Both are another quantity than the traced reflection: a50's far door, whose lightmap is dark and which
reflects the lit antechamber, came out 3 stops over classic at the ratio's most.

Measured with `lt2_classic_drift.py` replays (the bake cache ba32c51ef8287e52), `HALO_LT2_REFLECT_ANCHOR=0` against
the anchor, at d6be03868 (the first four scenes) and at 4bbdbff4b (the last four; d6be03868 changes only the models'),
the picture against classic and the reflections' share of the raw light:

| Scene | picture (stops) | bake | bake rms | contrast | chroma | p95 c/l2 | reflect share |
|---|---|---|---|---|---|---|---|
| b30_gate_out | -0.69 -> -0.65 | +0.10 -> +0.16 | 0.54 -> 0.59 | -0.10 -> -0.13 | x0.91 -> x0.91 | 148/115 -> 148/113 | 41 -> 45 % |
| a50_base_in | +0.45 -> +0.40 | +0.34 -> +0.01 | 1.28 -> 0.71 | +0.17 -> -0.17 | x1.14 -> x1.31 | 52/88 -> 52/55 | 97 -> 93 % |
| c10_facility | +0.71 -> +0.71 | +0.33 -> +0.35 | 0.42 -> 0.46 | -0.03 -> -0.04 | x1.28 -> x1.26 | 44/56 -> 44/56 | 44 -> 60 % |
| a50_lamps_night | +1.02 -> +0.97 | +0.09 -> +0.05 | 0.49 -> 0.41 | -0.07 -> -0.06 | x1.32 -> x1.29 | 37/54 -> 37/54 | 35 -> 18 % |
| b30_door_in | +1.42 -> +1.44 | +0.99 -> +1.04 | 1.45 -> 1.45 | -0.52 -> -0.53 | x0.81 -> x0.96 | 58/76 -> 58/77 | 43 -> 68 % |
| b30_door_out | +1.28 -> +1.36 | +0.56 -> +0.64 | 0.83 -> 0.83 | +0.40 -> +0.30 | x1.01 -> x1.49 | 36/68 -> 36/68 | 32 -> 69 % |
| b30_beach | -0.82 -> -0.81 | +0.18 -> +0.18 | 0.73 -> 0.72 | -0.32 -> -0.32 | x0.90 -> x0.90 | 157/114 -> 157/114 | 12 -> 12 % |
| a50_base_out | +0.19 -> +0.38 | +0.07 -> +0.10 | 0.89 -> 0.73 | +0.06 -> +0.01 | x1.06 -> x1.18 | 55/65 -> 54/58 | 96 -> 92 % |

a50's Covenant interior is where it tells: the raw light's spread against classic falls from 1.28 to 0.71 stops rms
and the brightest twentieth from 88 to 55 (classic's 52); the hall's metal sends back what classic's cube does, not
4.6 times its still light. Elsewhere the picture moves by a tenth of a stop or less, but a50_base_out (+0.19 stops
brighter) and the hue of b30's doorway (chroma x1.01 -> x1.49).

What is left:

- **b30's shut door panel** is no darker: b30_door_in's picture is +1.4 stops either way, so its excess is not the
  reflections' (they are now two thirds of its raw light, as classic's term there says), but its still light's
  (bake +1.0).
- **Surfaces whose classic term is strong but whose classic picture is dark.** On b30_gate_out the right-hand wall
  (rows 120-460, columns 840-1040) is +0.82 stops over classic with the anchor, -0.31 without; the anchor's classic
  term there (`HALO_LT2_REFLECT_DEBUG=12`) is bright, a cyan 0.2/0.42/0.54 per unit of the albedo, while classic's
  picture is 0.018. Classic's reflection pass blends by the framebuffer's alpha (`D3DBLEND_DESTALPHA`), so what it
  adds there is that alpha's, which the compose's specular albedo may not be. Not traced yet.
- **The chroma** of a50 and b30's doorway rose (x1.14 -> x1.31, x1.01 -> x1.49): the cube maps' tints, kept in the
  anchor's hue, are stronger than the picture's around them.
