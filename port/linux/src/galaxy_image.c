/*
GALAXY_IMAGE.C

The particle strip substituted for ui.map's sky\sky_x10\bitmaps\galaxy
(galaxy_image.h). It is deliberately only a registration layer: every
rendered particle and the resolve live in Vulkan, and non-Vulkan guests
leave the map bitmap alone.
*/

#include "galaxy_image.h"
#include "../game/galaxy_sky.h" /* port: port/linux/game/galaxy_sky.c */
#include "embedded_assets.h"
#include "platform.h"
#include "port_config.h"
#include "xgpu_backend.h"
#include "xgpu_galaxy.h"
#include "xgpu_images.h"

#include <stdint.h>
#include <stdlib.h>
#include <math.h>
#include <string.h>
#include <zlib.h>

#define GALAXY_WIDTH 1024
#define GALAXY_HEIGHT 256
#define GALAXY_DRIFT 0.15f
/* the most any visible particle of the 1x strip moves for a radian of the
galaxy's turn, in pixels (609 measured from the rows, with room): the turn
is applied in steps that move it half a pixel, so the image is drawn again
only when a change would show */
#define GALAXY_TURN_PIXELS 640.0f
/* the view's lines each step of the strip's scale serves: the menu camera's
window magnifies the 1x strip about 3 times on a 1080-line screen
(galaxy_cam1's note), so a strip of scale lines / 540 has a texel to each 1.5
of the screen's pixels (2x at 1080, 3x at 1440, 4x at 2160). The particles'
sizes grow with the scale, so a finer strip (lines / 360, a texel a pixel)
looks the same and costs half again to twice as much; never under 2 (the
strip's old least), never over 16 (a 16384-texel strip) */
#define GALAXY_LINES_PER_SCALE 540
#define GALAXY_SCALE_LEAST 2
#define GALAXY_SCALE_MOST 16

/* The p6 fit for the 1024 by 256 reference strip.  cx, cy, scale and the
pixel sigmas are multiplied by the chosen strip scale below. */
static float const galaxy_cam0[4] = { 494.1357f, 122.0043f, 482.6781f, 1.48227f };
/* cam1[3], the detail: the mid-size particles (1 to 2 1x texels wide) are
drawn half as wide, each keeping its light.  Their soft blobs, magnified
about 3 times on a 1080p screen, become the separate stars of the fit; the
colour at 3 screen pixels and broader moves under 1/255 (offline, the
strip at 2x).  A finer strip or star floor changed nothing visible. */
static float const galaxy_cam1[4] = { -0.003646f, 0.026180f, 0.0f, 0.5f };
static float const galaxy_fit[4] = { GALAXY_WIDTH, GALAXY_HEIGHT, 0.0060192f, 2.5f };
static float const galaxy_sig[4] = { 0.4f, 12.0f, 0.05f, 1.0f };
static float const galaxy_tone[4] = { 1.07f, 0.75f, 0.0f, 0.0f };

extern const unsigned int galaxy_particles_offset, galaxy_particles_size;
void xgpu_texture_replacements_changed(void);

static struct
{
	struct xgpu_galaxy_block block;
	void *rows;
	unsigned int image;
	unsigned long levels;
	float yaw_last, turned, applied;
	int yaw_set, chosen_said, wanted_said;
	/* the image's scale (galaxy_image_scale) */
	int scale;
} galaxy;

#ifdef HALO_VULKAN
/* a particle at most this wide, in pixels of the 1x strip, is a point
star: display.menu_stars_brightness brightens those */
#define GALAXY_POINT_PIXELS 1.0f

static float galaxy_half_float(uint16_t half)
{
	int exponent = (half >> 10) & 0x1f;
	float value = exponent ? ldexpf((float)((half & 0x3ff) | 0x400), exponent - 25) :
		ldexpf((float)(half & 0x3ff), -24);

	return half & 0x8000 ? -value : value;
}

static uint16_t galaxy_float_half(float value)
{
	uint16_t sign = value < 0.0f ? 0x8000 : 0;
	int exponent;
	float mantissa;

	value = fabsf(value);
	if (value >= 65504.0f)
		return (uint16_t)(sign | 0x7bff);
	if (value < ldexpf(1.0f, -14))
		return (uint16_t)(sign | (uint16_t)(value * 16777216.0f + 0.5f));
	mantissa = frexpf(value, &exponent);
	/* (mantissa in [0.5, 1): the half's 1.m times 2^(exponent - 1)) */
	{
		unsigned long bits = (unsigned long)(mantissa * 2048.0f + 0.5f);

		if (bits >= 2048)
		{
			bits >>= 1;
			exponent++;
		}
		return (uint16_t)(sign | (uint16_t)((exponent + 14) << 10) | (uint16_t)(bits & 0x3ff));
	}
}

/* the point stars' light times gain */
static void galaxy_points_brighten(unsigned char *rows, unsigned long count, float gain)
{
	unsigned long index, brightened = 0;

	for (index = 0; index < count; index++)
	{
		uint16_t half[8];
		int c;

		memcpy(half, rows + index * 16, sizeof(half));
		if (galaxy_half_float(half[3]) * galaxy_cam0[2] > GALAXY_POINT_PIXELS)
			continue;
		for (c = 4; c < 7; c++)
			half[c] = galaxy_float_half(galaxy_half_float(half[c]) * gain);
		memcpy(rows + index * 16, half, sizeof(half));
		brightened++;
	}
	platform_log("galaxy: %lu point stars %.2f times as bright (display.menu_stars_brightness)", brightened,
		(double)gain);
}

static unsigned long galaxy_read32(unsigned char const *at)
{
	return (unsigned long)at[0] | (unsigned long)at[1] << 8 |
		(unsigned long)at[2] << 16 | (unsigned long)at[3] << 24;
}

static int galaxy_rows_read(void)
{
	unsigned char *rows = NULL;
	uLongf size;
	unsigned long count;

	if (!galaxy_particles_size)
		return 0;
	/* The host also caps this, but reject malformed embedded data before it
	becomes a guest allocation. */
	size = 16 + 2000000UL * 16;
	rows = malloc(size);
	if (!rows || uncompress(rows, &size, embedded_assets_data(galaxy_particles_offset, galaxy_particles_size),
		galaxy_particles_size) != Z_OK || size < 16 || memcmp(rows, "GALX", 4) || galaxy_read32(rows + 4) != 1 ||
		galaxy_read32(rows + 12) != 0)
	{
		free(rows);
		return 0;
	}
	count = galaxy_read32(rows + 8);
	if (count > 2000000UL || size != 16 + count * 16)
	{
		free(rows);
		return 0;
	}
	{
		float gain = (float)config_real("display.menu_stars_brightness");

		if (gain > 1.0f)
			galaxy_points_brighten(rows + 16, count, gain < 4.0f ? gain : 4.0f);
	}
	/* (the rows alone kept: the room for the largest file let go) */
	galaxy.rows = realloc(rows, size);
	if (!galaxy.rows)
		galaxy.rows = rows;
	galaxy.block.instance_count = (uint32_t)count;
	galaxy.block.instance_data = (uint32_t)(uintptr_t)((unsigned char *)galaxy.rows + 16);
	galaxy.block.instance_serial = 1;
	return 1;
}

#endif

int galaxy_image_wanted(void)
{
#ifdef HALO_VULKAN
	char const *value = config_string("display.menu_galaxy");
	int wanted;

	if (!strcmp(value, "off"))
		return 0;
	if (!strcmp(value, "live"))
		return 1;
	/* ("auto", and "stored", the mode that drew the image again over a
	second's frames, now auto's: live where a discrete GPU affords it each
	frame, about a millisecond, else the original bitmap rather than a
	galaxy that jumps as the camera turns) */
	wanted = xgpu_backend_capabilities.discrete_gpu != 0;
	if (!galaxy.wanted_said)
		platform_log("galaxy: display.menu_galaxy \"%s\": %s", value, wanted ?
			"a discrete GPU, the galaxy drawn live" : "not a discrete GPU, the original bitmap drawn");
	galaxy.wanted_said = 1;
	return wanted;
#else
	return 0;
#endif
}

void galaxy_image_forget(void)
{
	int wanted_said = galaxy.wanted_said;

#ifdef HALO_VULKAN
	if (galaxy.image)
	{
		xgpu_image_delete(galaxy.image);
		xgpu_texture_replacements_changed();
	}
	free(galaxy.rows);
#endif
	memset(&galaxy, 0, sizeof(galaxy));
	/* (the choice said once a run) */
	galaxy.wanted_said = wanted_said;
}

int galaxy_image_scale(long view_height)
{
	long scale = (view_height + GALAXY_LINES_PER_SCALE - 1) / GALAXY_LINES_PER_SCALE;

	return scale < GALAXY_SCALE_LEAST ? GALAXY_SCALE_LEAST : scale > GALAXY_SCALE_MOST ? GALAXY_SCALE_MOST :
		(int)scale;
}

int galaxy_image_registered_scale(void)
{
	return galaxy.image ? galaxy.scale : 0;
}

void galaxy_image_register(long view_height)
{
#ifdef HALO_VULKAN
	float scale, yaw_last = galaxy.yaw_last, turned = galaxy.turned;
	int yaw_set = galaxy.yaw_set;
	long largest;

	galaxy_image_forget();
	if (!galaxy_image_wanted())
		return;
	/* (the turn so far kept: a new map's was let go by galaxy_sky_reset) */
	galaxy.yaw_last = yaw_last;
	galaxy.turned = turned;
	galaxy.applied = GALAXY_DRIFT * turned;
	galaxy.yaw_set = yaw_set;
	if (!galaxy_rows_read())
	{
		platform_log("galaxy: the particle rows cannot be read: the original bitmap is drawn");
		return;
	}
	/* (the strip as fine as the view's pixels, so its stars stay sharp) */
	galaxy.scale = galaxy_image_scale(view_height);
	scale = (float)galaxy.scale;
	galaxy.block.magic = XGPU_GALAXY_MAGIC;
	galaxy.block.version = XGPU_GALAXY_VERSION;
	galaxy.block.mode = XGPU_GALAXY_LIVE;
	memcpy(galaxy.block.cam0, galaxy_cam0, sizeof(galaxy.block.cam0));
	memcpy(galaxy.block.cam1, galaxy_cam1, sizeof(galaxy.block.cam1));
	memcpy(galaxy.block.fit, galaxy_fit, sizeof(galaxy.block.fit));
	memcpy(galaxy.block.sig, galaxy_sig, sizeof(galaxy.block.sig));
	memcpy(galaxy.block.tone, galaxy_tone, sizeof(galaxy.block.tone));
	galaxy.block.cam0[0] *= scale;
	galaxy.block.cam0[1] *= scale;
	galaxy.block.cam0[2] *= scale;
	galaxy.block.sig[0] *= scale;
	galaxy.block.sig[1] *= scale;
	/* (each particle's light is spread over scale squared as many pixels:
	its per-pixel intensity is raised to match, keeping the 1x brightness) */
	galaxy.block.sig[3] *= scale * scale;
	galaxy.block.fit[0] *= scale;
	galaxy.block.fit[1] *= scale;
	galaxy.levels = 1;
	for (largest = (long)galaxy.block.fit[0] > (long)galaxy.block.fit[1] ? (long)galaxy.block.fit[0] :
		(long)galaxy.block.fit[1]; largest > 1; largest >>= 1)
		galaxy.levels++;
	galaxy.image = xgpu_image_create(&galaxy.block, (unsigned long)galaxy.block.fit[0],
		(unsigned long)galaxy.block.fit[1], galaxy.levels, XGPU_IMAGE_GALAXY, FALSE);
	if (!galaxy.image)
	{
		platform_log("galaxy: no image for the particle sky: the original bitmap is drawn");
		galaxy_image_forget();
		return;
	}
	xgpu_texture_replacements_changed();
	platform_log("galaxy: %lu particles at %lux%lu (%dx, a %ld-line view) in place of the sky's galaxy bitmap, "
		"drawn live", (unsigned long)galaxy.block.instance_count, (unsigned long)galaxy.block.fit[0],
		(unsigned long)galaxy.block.fit[1], galaxy.scale, view_height);
#else
	(void)view_height;
#endif
}

void galaxy_image_frame(float yaw)
{
#ifdef HALO_VULKAN
	float delta;

	if (!galaxy.image)
		return;
	if (!galaxy.yaw_set)
	{
		galaxy.yaw_last = yaw;
		galaxy.yaw_set = 1;
	}
	/* (the turn since the first frame, unwrapped across the heading's
	-pi to pi seam, so the galaxy never jumps a turn) */
	delta = yaw - galaxy.yaw_last;
	if (delta > 3.14159265f)
		delta -= 6.28318531f;
	else if (delta < -3.14159265f)
		delta += 6.28318531f;
	galaxy.turned += delta;
	galaxy.yaw_last = yaw;
	/* (the strip's scale: its pixels per unit over the 1x fit's) */
	if (fabsf(GALAXY_DRIFT * galaxy.turned - galaxy.applied) * GALAXY_TURN_PIXELS *
		(galaxy.block.cam0[2] / galaxy_cam0[2]) >= 0.5f)
		galaxy.applied = GALAXY_DRIFT * galaxy.turned;
	galaxy.block.cam1[2] = galaxy.applied;
	galaxy.block.frame++;
	xgpu_image_changed(galaxy.image);
#else
	(void)yaw;
#endif
}

/* (the galaxy bitmap's pixels' virtual address, which a texture header's
data word, their physical address, is compared with as replacement_get
makes it: PLATFORM_PHYSICAL_TO_VIRTUAL) */
static unsigned long galaxy_source_data(void)
{
	return galaxy.image ? galaxy_sky_data() : 0;
}

unsigned int galaxy_sky_texture(unsigned long data, unsigned long *levels)
{
	unsigned long source = galaxy_source_data();

	if (source && (unsigned long)PLATFORM_PHYSICAL_TO_VIRTUAL(data) == source)
	{
		if (!galaxy.chosen_said)
			platform_log("galaxy: the particle sky is drawn in the bitmap's place");
		galaxy.chosen_said = 1;
		*levels = galaxy.levels;
		return galaxy.image;
	}
	return 0;
}

/* whether a stage of these is the galaxy's bitmap (d3d8_device.c: the
draw's HDR tag); its header's second word is its data, as
replacement_choose reads it */
int galaxy_sky_bound(void *const *textures, unsigned long count)
{
	unsigned long stage, source = galaxy_source_data();

	if (!source)
		return 0;
	for (stage = 0; stage < count; stage++)
		if (textures[stage] &&
			(unsigned long)PLATFORM_PHYSICAL_TO_VIRTUAL(((unsigned long const *)textures[stage])[1]) == source)
			return 1;
	return 0;
}
