/*
LT_FOG_LEVELS.C

The levels whose fog the ray-traced lighting keeps at Classic's brightness
(lt_lights.h's lt_fog_level_lit).

lt2 lights the fog physically (xgpu_vulkan_lt2_volume.c, lane V): the air
takes the light that reaches it, the suns through their shadows and the sky
where it is open, so fog in shadow is darker than Classic's, which has the
same brightness everywhere. The maintainer's rule (2026-12-06) keeps that,
with no Classic floor, but for a level whose look is its mist: there the
eye stands inside a planar fog under cover, the lit fog goes near black and
the level loses the look it was made with. Such a level is listed here, by
the maintainer's eye, with the share of its fog lit physically: 0 its fog at
Classic's brightness (as HALO_LT2_VOLUME_LIT=0 has every level), 1
physically lit (every level not listed). HALO_LT2_VOLUME_LIT, a debug
setting, overrides the table in the renderer.

The candidates were found from the tags (every BSP's fog palette, the fog
tags' density, depth and colour, the clusters under them) and each looked
at, Classic against lt2 lit, at a camera inside its fog. The levels left
out and why are listed in PR #1876.
*/

#include "cseries.h"
#include "scenario/scenario.h"
#include "tag_files/tag_files.h"

#include "lt_lights.h"

#include <ctype.h>

static struct lt_fog_level
{
	/* the scenario's tag name, and its BSP (NONE every BSP) */
	char const *scenario;
	short bsp;
	/* the share of the fog lit physically, 0 to 1 */
	float lit;
} const lt_fog_levels[] = {
	/* c10's swamp: its lavender mist is the level's look, and under the
	canopy the air the sky reaches is about 5% of Classic's fog light, near
	black (Bungie's lightmap has the swamp as dark: it is the fog alone that
	Classic draws bright). BSPs 0 and 5 are the swamp's, the two its fog
	(levels\c10\swamp fog) is in; the facility's (1 to 4) are lit by its
	lamps, and keep the lit fog */
	{ "levels\\c10\\c10", 0, 0.0f },
	{ "levels\\c10\\c10", 5, 0.0f },
};

static int lt_fog_level_name_is(char const *name, char const *other)
{
	for (; *name && *other; name++, other++)
	{
		if (tolower((unsigned char)*name) != tolower((unsigned char)*other))
			return 0;
	}
	return *name == *other;
}

float lt_fog_level_lit(void)
{
	char const *scenario;
	int index;

	/* (looked up each time, a window's fog a frame: a scenario's tag index
	is no key, another map's may be the same) */
	if (global_scenario_index == NONE || !(scenario = tag_get_name(global_scenario_index)))
		return 1.0f;
	for (index = 0; index < (int)NUMBEROF(lt_fog_levels); index++)
	{
		struct lt_fog_level const *level = &lt_fog_levels[index];

		if ((level->bsp == NONE || level->bsp == global_structure_bsp_index) &&
			lt_fog_level_name_is(scenario, level->scenario))
		{
			return level->lit;
		}
	}
	return 1.0f;
}
