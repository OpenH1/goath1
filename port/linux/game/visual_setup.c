/*
VISUAL_SETUP.C

First-run "Choose Your Graphics" modal screen
(port/assets/menus/screens/visual_setup.xml): opened once over the main menu
on a fresh install (display.setup_completed is false, and neither
display.graphics nor display.ray_traced_lighting was already set). Offers
PATH TRACING, ENHANCED and CLASSIC (2001 XBOX), dynamically marking and
focusing the recommended preset for the detected GPU.
*/

#include "cseries.h"

#include "visual_setup.h"
#include "benchmark.h"
#include "demo.h"
#include "menu_table.h"

#include "../src/dlss_addon.h"
#include "../src/port_config.h"
#include "../src/report.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* (d3d8_device.c: Track O1 GPU & RT tier helpers + existing upscaler/display helpers) */
extern int halo_rt_supported(void);
extern unsigned long halo_rt_budget_mb(void);
extern const char *halo_gpu_name(void);
extern int halo_dlss_gpu(void);
extern int halo_temporal_dlss_drawn(void);
extern int halo_temporal_upscale_drawn(void);
extern int halo_frames_unseen(void);
extern char const *xgpu_backend_device(void);

/* (menu_functions.c & menu_tags.c) */
extern int pc_menu_visual_setup_open(void);
extern int pc_menu_dlss_addon_open(void);
extern void menu_tags_back(struct widget_instance *widget, struct event_record *event, boolean *deleted);
extern void platform_log(char const *format, ...);

enum
{
	_visual_choice_path_tracing = 0,
	_visual_choice_enhanced,
	_visual_choice_classic,
	NUMBER_OF_VISUAL_SETUP_CHOICES
};

#define VISUAL_SETUP_RT_RECOMMENDED_MB 256UL
#define VISUAL_SETUP_RECOMMENDED_COLOR 0xFF66C2FFUL

static struct
{
	boolean asked;
	boolean pending_dlss_addon;
	boolean needs_focus;
	short chosen;
} visual_setup = { FALSE, FALSE, FALSE, _visual_choice_enhanced };

static int visual_setup_rt_recommended(void)
{
	return halo_rt_supported() && halo_rt_budget_mb() >= VISUAL_SETUP_RT_RECOMMENDED_MB;
}

static char const *visual_setup_gpu_name(void)
{
	char const *name = halo_gpu_name();

	if (name && name[0])
		return name;
	name = xgpu_backend_device();
	return name ? name : "";
}

static int visual_setup_env_nonempty(char const *name)
{
	char const *value = getenv(name);

	return value != NULL && value[0] != 0;
}

static int visual_setup_suppressed(void)
{
	if (config_boolean("display.setup_completed"))
		return 1;
	if (config_server_mode_enabled())
		return 1;
#ifdef HALO_VR
	return 1;
#endif
	if (halo_frames_unseen())
		return 1;
	if (config_boolean("debug.null_renderer") || config_boolean("debug.hidden_window") ||
		config_boolean("debug.fixed_step") || config_boolean("debug.no_clipboard") ||
		config_real("debug.exit_after") > 0.0)
		return 1;
	if (benchmark_active() || demo_playing())
		return 1;
	if (config_command_line_flag("--benchmark") || config_command_line_flag("--stress-test") ||
		config_command_line_flag("--demo"))
		return 1;
	if (config_string("debug.benchmark")[0] || config_string("debug.stress_test")[0] ||
		config_string("demo.play")[0] || config_string("debug.test_input")[0] ||
		config_string("debug.network_test")[0] || config_string("debug.menu_open")[0] ||
		config_string("debug.screenshot_directory")[0] || config_string("debug.screenshot_stream")[0])
		return 1;
	if (visual_setup_env_nonempty("HALO_BENCHMARK") || visual_setup_env_nonempty("HALO_DEMO_PLAY") ||
		visual_setup_env_nonempty("HALO_SCREENSHOT_DIR") || visual_setup_env_nonempty("HALO_TEST_INPUT") ||
		visual_setup_env_nonempty("HALO_RAY_TRACED_LIGHTING") || visual_setup_env_nonempty("HALO_GRAPHICS"))
		return 1;
	if (config_is_set("display.ray_traced_lighting") || config_is_set("display.graphics") ||
		config_pinned_by_environment("display.ray_traced_lighting") ||
		config_pinned_by_environment("display.graphics"))
		return 1;
	return 0;
}

void visual_setup_frame(int main_menu_loaded)
{
	if (visual_setup.pending_dlss_addon)
	{
		if (main_menu_loaded && pc_menu_dlss_addon_open())
			visual_setup.pending_dlss_addon = FALSE;
		return;
	}
	if (visual_setup.asked || !main_menu_loaded)
		return;
	if (visual_setup_suppressed())
	{
		visual_setup.asked = TRUE;
		return;
	}
	/* wait while a higher-priority modal (crash report / safe graphics) is pending */
	if (report_question_pending())
		return;
	if (pc_menu_visual_setup_open())
		visual_setup.asked = TRUE;
}

static void visual_setup_widen(char const *text, unsigned short *wide, short size)
{
	short index;

	for (index = 0; index < size - 1 && text[index]; index++)
		wide[index] = (unsigned char)text[index];
	wide[index] = 0;
}

static void visual_setup_source_opened(void)
{
	visual_setup.chosen = visual_setup_rt_recommended() ? _visual_choice_path_tracing : _visual_choice_enhanced;
	visual_setup.needs_focus = TRUE;
}

static void visual_setup_source_update(struct menu_table_view *view)
{
	if (visual_setup.needs_focus)
	{
		view->focus = visual_setup.chosen;
		visual_setup.needs_focus = FALSE;
	}
	else if (view->focused != NONE && view->focused >= 0 && view->focused < NUMBER_OF_VISUAL_SETUP_CHOICES)
	{
		visual_setup.chosen = view->focused;
	}
	view->count = NUMBER_OF_VISUAL_SETUP_CHOICES;
	view->first = 0;
	view->chosen = visual_setup.chosen;
	view->focus_titles = FALSE;
}

static int visual_setup_source_heading(short index, unsigned short *words, short size)
{
	(void)index;
	(void)words;
	(void)size;
	return FALSE;
}

static void visual_setup_source_cell(short index, char const *column, int focused, struct menu_table_cell *cell)
{
	int rt = halo_rt_supported() != 0;
	int rt_rec = visual_setup_rt_recommended();
	char const *text = "";

	if (index == _visual_choice_path_tracing && !rt)
		cell->disabled = 1;

	if (!strcmp(column, "name"))
	{
		switch (index)
		{
		case _visual_choice_path_tracing:
			text = "PATH TRACING";
			break;
		case _visual_choice_enhanced:
			text = "ENHANCED";
			break;
		case _visual_choice_classic:
			text = "CLASSIC (2001 XBOX)";
			break;
		default:
			break;
		}
	}
	else if (!strcmp(column, "note"))
	{
		switch (index)
		{
		case _visual_choice_path_tracing:
			if (rt_rec)
			{
				text = "RECOMMENDED";
				cell->color = focused ? 0xFFFFFFFFUL : VISUAL_SETUP_RECOMMENDED_COLOR;
			}
			else if (rt)
			{
				text = "8 GB+ RT GPUS";
			}
			else
			{
				text = "REQUIRES RT GPU";
			}
			break;
		case _visual_choice_enhanced:
			if (!rt_rec)
			{
				text = "RECOMMENDED";
				cell->color = focused ? 0xFFFFFFFFUL : VISUAL_SETUP_RECOMMENDED_COLOR;
			}
			break;
		default:
			break;
		}
	}
	visual_setup_widen(text, cell->text, MENU_TABLE_TEXT_LENGTH);
}

struct menu_table_source const visual_setup_choices_source =
{
	visual_setup_source_update,
	visual_setup_source_heading,
	visual_setup_source_cell,
	visual_setup_source_opened,
	NULL
};

int visual_setup_value(char const *name, char *value, unsigned long size)
{
	int rt = halo_rt_supported() != 0;
	int rt_rec = visual_setup_rt_recommended();
	short chosen = visual_setup.chosen;

	value[0] = 0;
	if (!strcmp(name, "visual_setup.gpu"))
	{
		char const *gpu = visual_setup_gpu_name();

		if (gpu[0])
			snprintf(value, size, "%s", gpu);
	}
	else if (!strcmp(name, "visual_setup.heading"))
	{
		switch (chosen)
		{
		case _visual_choice_path_tracing:
			snprintf(value, size, "PATH TRACING");
			break;
		case _visual_choice_enhanced:
			snprintf(value, size, "ENHANCED");
			break;
		case _visual_choice_classic:
			snprintf(value, size, "CLASSIC (2001 XBOX)");
			break;
		default:
			break;
		}
	}
	else if (!strcmp(name, "visual_setup.status"))
	{
		if (chosen == _visual_choice_path_tracing)
		{
			if (rt_rec)
				snprintf(value, size, "Recommended for your GPU");
			else if (rt)
				snprintf(value, size, "Best on 8 GB+ RT GPUs");
			else
				snprintf(value, size, "Requires a ray-tracing GPU");
		}
		else if (chosen == _visual_choice_enhanced && !rt_rec)
		{
			snprintf(value, size, "Recommended for your GPU");
		}
	}
	else if (!strcmp(name, "visual_setup.description"))
	{
		switch (chosen)
		{
		case _visual_choice_path_tracing:
			snprintf(value, size,
				"Full real-time path-traced lighting, shadows, and reflections with automatic DLSS or FSR upscaling.");
			break;
		case _visual_choice_enhanced:
			snprintf(value, size,
				"Modern high-res visuals, per-pixel lighting, contact shadows, and sharp HUD & text.");
			break;
		case _visual_choice_classic:
			snprintf(value, size, "Faithful original Xbox Halo look.");
			break;
		default:
			break;
		}
	}
	else if (!strcmp(name, "visual_setup.can_select"))
	{
		if (chosen != _visual_choice_path_tracing || rt)
			snprintf(value, size, "yes");
	}
	return value[0] != 0;
}

int visual_setup_action(struct widget_instance *widget, struct event_record *event, char const *name, short row,
	int *deleted)
{
	boolean widget_deleted = FALSE;

	*deleted = FALSE;
	if (!strcmp(name, "visual_setup skip"))
	{
		config_write("display.setup_completed", "true");
		platform_log("visual_setup: dismissed, keeping current settings");
		menu_tags_back(widget, event, &widget_deleted);
		*deleted = widget_deleted != 0;
		return TRUE;
	}
	if (!strcmp(name, "visual_setup select"))
	{
		short pick = (row >= 0 && row < NUMBER_OF_VISUAL_SETUP_CHOICES) ? row : visual_setup.chosen;

		if (pick == _visual_choice_path_tracing)
		{
			if (!halo_rt_supported())
				return FALSE;
			config_write("display.graphics", "enhanced");
			config_write("display.ray_traced_lighting", "true");
			config_write("display.render_scale", "0");
			if (halo_temporal_dlss_drawn())
			{
				config_write("display.temporal_aa", "dlss");
			}
			else if (halo_dlss_gpu() && dlss_addon_offered())
			{
				config_write("display.temporal_aa", "fsr");
				config_write("display.dlss_auto_enable", "true");
				visual_setup.pending_dlss_addon = TRUE;
			}
			else if (halo_temporal_upscale_drawn())
			{
				config_write("display.temporal_aa", "fsr");
			}
			config_write("display.setup_completed", "true");
			platform_log("visual_setup: selected Path Tracing%s",
				visual_setup.pending_dlss_addon ? " (opening NVIDIA DLSS add-on)" : "");
		}
		else if (pick == _visual_choice_enhanced)
		{
			config_write("display.graphics", "enhanced");
			config_write("display.ray_traced_lighting", "false");
			config_write("display.setup_completed", "true");
			platform_log("visual_setup: selected Enhanced");
		}
		else if (pick == _visual_choice_classic)
		{
			config_write("display.graphics", "classic");
			config_write("display.ray_traced_lighting", "false");
			config_write("display.setup_completed", "true");
			platform_log("visual_setup: selected Classic (2001 Xbox)");
		}
		else
		{
			return FALSE;
		}
		menu_tags_back(widget, event, &widget_deleted);
		*deleted = widget_deleted != 0;
		return TRUE;
	}
	return FALSE;
}
