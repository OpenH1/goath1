/*
LT2_BAKE_MAPS.C

The ray-traced lighting's bakes made ahead, every BSP of the stock levels
(debug.lt2_bake_maps), so that no level of them bakes behind its loading
screen (lt2_bake_hold.c) or, at a campaign's switch of BSP mid-level, as it
plays: each level loaded in turn as the menus' pictures load theirs
(main.c's main_menu_pictures_map: no saved game read, nothing of the
player's written), its game's clock stopped from its first picture (no
tick, script, cinematic or AI: lt2_bake_hold_seconds), each of its BSPs
switched to (scenario_switch_structure_bsp) and held while the renderer
bakes it at the loading screen's budget (xgpu_backend_lt2_bake_hold) and
writes its file, all under one loading screen ("BAKING LIGHT", the level,
its BSP and the share made), then the next level. A BSP whose bake is read
from its file is passed at once. The game quits once the last is written
(platform_request_quit, a window's close), or goes on at the main menu with
"menu".

The setting: "" none; "stock" every stock level (the ten campaign levels,
the thirteen multiplayer maps); else scenario paths separated by commas
(levels\a10\a10,levels\test\bloodgulch\bloodgulch), and ",menu" at the end
to stay. Nothing without the ray-traced lighting (lt_lights_pass_on: the
setting, ray queries, the enhanced dynamic lights): said, and the game goes
on. A BSP whose bake the renderer gives up on (its hold's limits,
xgpu_vulkan_lt2_bake.c) is said and passed; a level that has not come up in
LT2_BAKE_MAPS_LOAD_SECONDS is said and passed.
*/

#include "cseries.h"
#include "game/game.h"
#include "main/main.h"
#include "scenario/scenario.h"
#include "scenario/scenario_definitions.h"
#include "tag_files/tag_files.h"

#include <stdio.h>
#include <string.h>

/* the platform layer's and main.c's */
char const *config_string(const char *name);
void platform_log(const char *format, ...);
void platform_request_quit(void);
int lt_lights_pass_on(void);
int xgpu_backend_lt2_bake_hold(int screen, float *progress, unsigned long *seconds_left);
void halo_loading_screen_begin(int follow_progress);
void halo_loading_screen_progress(float progress, char const *caption);
void halo_loading_screen_end(void);
void main_menu_pictures_map(char const *map_name);
void main_menu_pictures_end(void);
unsigned long long SDL_GetTicksNS(void);

#define LT2_BAKE_MAPS_MOST 32
#define LT2_BAKE_MAPS_LOAD_SECONDS 120.0
#define LT2_BAKE_MAPS_SETTLE 4

static char const *const lt2_bake_maps_stock[] =
{
	"levels\\a10\\a10", "levels\\a30\\a30", "levels\\a50\\a50", "levels\\b30\\b30", "levels\\b40\\b40",
	"levels\\c10\\c10", "levels\\c20\\c20", "levels\\c40\\c40", "levels\\d20\\d20", "levels\\d40\\d40",
	"levels\\test\\beavercreek\\beavercreek", "levels\\test\\bloodgulch\\bloodgulch",
	"levels\\test\\boardingaction\\boardingaction", "levels\\test\\carousel\\carousel",
	"levels\\test\\chillout\\chillout", "levels\\test\\damnation\\damnation", "levels\\test\\hangemhigh\\hangemhigh",
	"levels\\test\\longest\\longest", "levels\\test\\prisoner\\prisoner", "levels\\test\\putput\\putput",
	"levels\\test\\ratrace\\ratrace", "levels\\test\\sidewinder\\sidewinder", "levels\\test\\wizard\\wizard",
};

enum
{
	_lt2_bake_maps_off,
	_lt2_bake_maps_start,  /* waiting for the main menu */
	_lt2_bake_maps_load,   /* a level asked for, not up yet */
	_lt2_bake_maps_bake,   /* a BSP held while it bakes */
	_lt2_bake_maps_done
};

static struct
{
	int state, read;
	char maps[LT2_BAKE_MAPS_MOST][128];
	int count, next, stay;
	char const *map;
	short bsp, bsps;
	int held, baked, passed;
	/* (pictures to draw before the renderer is asked again: a BSP's
	structure comes into its scene a frame or two after it is switched to) */
	int settle;
	unsigned long long began, asked;
} lt2_bake_maps;

static void lt2_bake_maps_read(
	void)
{
	char const *setting = config_string("debug.lt2_bake_maps");
	char list[2048], *name, *rest;

	lt2_bake_maps.read = TRUE;
	if (!setting || !setting[0])
		return;
	if (!lt_lights_pass_on())
	{
		platform_log("lt2 bake maps: none made: the ray-traced lighting is off (display.ray_traced_lighting, ray "
			"queries, display.dynamic_lights \"enhanced\")");
		return;
	}
	snprintf(list, sizeof(list), "%s", setting);
	for (name = list; name; name = rest)
	{
		rest = strchr(name, ',');
		if (rest)
			*rest++ = 0;
		if (!name[0])
			continue;
		if (!strcmp(name, "menu"))
			lt2_bake_maps.stay = TRUE;
		else if (!strcmp(name, "stock"))
		{
			int index;

			for (index = 0; index < (int)NUMBEROF(lt2_bake_maps_stock) && lt2_bake_maps.count < LT2_BAKE_MAPS_MOST;
				index++)
				snprintf(lt2_bake_maps.maps[lt2_bake_maps.count++], sizeof(lt2_bake_maps.maps[0]), "%s",
					lt2_bake_maps_stock[index]);
		}
		else if (lt2_bake_maps.count < LT2_BAKE_MAPS_MOST)
			snprintf(lt2_bake_maps.maps[lt2_bake_maps.count++], sizeof(lt2_bake_maps.maps[0]), "%s", name);
	}
	if (lt2_bake_maps.count)
	{
		lt2_bake_maps.state = _lt2_bake_maps_start;
		lt2_bake_maps.began = SDL_GetTicksNS();
		platform_log("lt2 bake maps: %d levels to bake, every BSP of each", lt2_bake_maps.count);
	}
}

int lt2_bake_maps_active(
	void)
{
	return lt2_bake_maps.state == _lt2_bake_maps_load || lt2_bake_maps.state == _lt2_bake_maps_bake;
}

static void lt2_bake_maps_caption(
	float progress)
{
	char caption[256];
	char const *short_name = strrchr(lt2_bake_maps.map, '\\');
	float whole = ((float)(lt2_bake_maps.next - 1) +
		(lt2_bake_maps.bsps > 0 ? ((float)lt2_bake_maps.bsp + progress) / (float)lt2_bake_maps.bsps : 0.0f)) /
		(float)lt2_bake_maps.count;

	snprintf(caption, sizeof(caption), "Baking light: %s, BSP %d of %d, %d%% (level %d of %d)",
		short_name ? short_name + 1 : lt2_bake_maps.map, lt2_bake_maps.bsp + 1, lt2_bake_maps.bsps > 0 ?
		lt2_bake_maps.bsps : 1, (int)(progress * 100.0f), lt2_bake_maps.next, lt2_bake_maps.count);
	halo_loading_screen_progress(whole < 0.999f ? whole : 0.999f, caption);
}

static void lt2_bake_maps_next_level(
	void)
{
	if (lt2_bake_maps.next >= lt2_bake_maps.count)
	{
		platform_log("lt2 bake maps: done in %.0f s: %d BSPs baked or read, %d passed",
			(double)(SDL_GetTicksNS() - lt2_bake_maps.began) * 1.0e-9, lt2_bake_maps.baked, lt2_bake_maps.passed);
		lt2_bake_maps.state = _lt2_bake_maps_done;
		halo_loading_screen_progress(1.0f, NULL);
		halo_loading_screen_end();
		main_menu_pictures_end();
		if (lt2_bake_maps.stay)
			main_menu_load();
		else
			platform_request_quit();
		return;
	}
	lt2_bake_maps.map = lt2_bake_maps.maps[lt2_bake_maps.next++];
	lt2_bake_maps.bsp = 0;
	lt2_bake_maps.bsps = 0;
	lt2_bake_maps.held = FALSE;
	lt2_bake_maps.asked = SDL_GetTicksNS();
	lt2_bake_maps.state = _lt2_bake_maps_load;
	platform_log("lt2 bake maps: %s (%d of %d)", lt2_bake_maps.map, lt2_bake_maps.next, lt2_bake_maps.count);
	main_menu_pictures_map(lt2_bake_maps.map);
}

/* whether the level asked for is the one up */
static boolean lt2_bake_maps_level_up(
	void)
{
	char const *name;

	if (!game_in_progress() || main_menu_is_loaded() || global_scenario_index == NONE || !global_scenario)
		return FALSE;
	name = tag_get_name(global_scenario_index);
	return name && !csstrcasecmp(name, lt2_bake_maps.map);
}

void lt2_bake_maps_frame(
	void)
{
	float progress;
	unsigned long seconds_left;

	/* (read once the main menu is up: the renderer's ray queries known) */
	if (!lt2_bake_maps.read && main_menu_is_loaded())
		lt2_bake_maps_read();
	switch (lt2_bake_maps.state)
	{
	case _lt2_bake_maps_start:
		if (!main_menu_is_loaded())
			return;
		halo_loading_screen_begin(TRUE);
		lt2_bake_maps_next_level();
		return;
	case _lt2_bake_maps_load:
		if (!lt2_bake_maps_level_up())
		{
			if ((double)(SDL_GetTicksNS() - lt2_bake_maps.asked) * 1.0e-9 > LT2_BAKE_MAPS_LOAD_SECONDS)
			{
				platform_log("lt2 bake maps: %s not up in %.0f s: passed", lt2_bake_maps.map, LT2_BAKE_MAPS_LOAD_SECONDS);
				lt2_bake_maps.passed++;
				lt2_bake_maps_next_level();
			}
			return;
		}
		lt2_bake_maps.bsps = global_scenario->structure_bsp_references.count;
		lt2_bake_maps.bsp = global_structure_bsp_index;
		/* (from the first BSP: a level may start in another) */
		if (lt2_bake_maps.bsp != 0 && lt2_bake_maps.bsps > 0)
		{
			scenario_switch_structure_bsp(0);
			lt2_bake_maps.bsp = global_structure_bsp_index;
		}
		lt2_bake_maps.held = FALSE;
		lt2_bake_maps.settle = LT2_BAKE_MAPS_SETTLE;
		lt2_bake_maps.state = _lt2_bake_maps_bake;
		return;
	case _lt2_bake_maps_bake:
		if (lt2_bake_maps.settle > 0)
		{
			lt2_bake_maps.settle--;
			return;
		}
		/* (asked after each picture drawn: its lighting drawn) */
		if (xgpu_backend_lt2_bake_hold(TRUE, &progress, &seconds_left))
		{
			lt2_bake_maps.held = TRUE;
			lt2_bake_maps_caption(progress);
			return;
		}
		lt2_bake_maps.baked++;
		platform_log("lt2 bake maps: %s BSP %d of %d settled%s", lt2_bake_maps.map, lt2_bake_maps.bsp + 1,
			lt2_bake_maps.bsps, lt2_bake_maps.held ? "" : " (read from its file, or no structure)");
		lt2_bake_maps.held = FALSE;
		if (lt2_bake_maps.bsp + 1 < lt2_bake_maps.bsps)
		{
			if (scenario_switch_structure_bsp((short)(lt2_bake_maps.bsp + 1)))
			{
				lt2_bake_maps.bsp = global_structure_bsp_index;
				lt2_bake_maps.settle = LT2_BAKE_MAPS_SETTLE;
			}
			else
			{
				platform_log("lt2 bake maps: %s BSP %d refused: the level passed", lt2_bake_maps.map,
					lt2_bake_maps.bsp + 2);
				lt2_bake_maps.passed++;
				lt2_bake_maps_next_level();
			}
			lt2_bake_maps_caption(0.0f);
			return;
		}
		lt2_bake_maps_next_level();
		return;
	default:
		return;
	}
}
