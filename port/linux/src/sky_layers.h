/*
SKY_LAYERS.H

ui.map's sky layers under the menu's particle galaxy (the space nebula,
the stars, the star mask and the planet) drawn from our own baked tiles
(sky_layers.c): the stars and the mask as the menu loads, the nebula, from
the bitmap's own colours, and the planet, a lit sphere from the sprite's own
surface (sky_planet.c), when the sky first draws them. The tags' side, which finds the bitmaps,
is port/linux/game/galaxy_sky.c; they are drawn while a menu screen declares
sky="galaxy" sky-layers="baked". Without HALO_VULKAN, or with the setting
galaxy_image_wanted false (display.menu_galaxy "off", or "auto" on a GPU
that is not a discrete one: galaxy_image.h), nothing is registered and the
bitmaps are drawn.
*/

#ifndef SKY_LAYERS_H
#define SKY_LAYERS_H

struct xgpu_texture_description;

enum
{
	SKY_LAYER_NEBULA,
	SKY_LAYER_STARS,
	SKY_LAYER_MASK,
	SKY_LAYER_PLANET,
	SKY_LAYER_COUNT
};

/* the baked images registered in the layers' bitmaps' places, the stars'
tile sized for a view of view_height lines (sky_layers_stars_size) */
void sky_layers_register(long view_height);
/* the stars' tile's size for a view of this many lines, and the registered
one's (0: none) */
unsigned long sky_layers_stars_size(long view_height);
unsigned long sky_layers_registered_stars_size(void);
void sky_layers_forget(void);
/* the image for a texture whose data word is data (described by
description), and its levels, or 0 */
unsigned int sky_layers_texture(unsigned long data, const struct xgpu_texture_description *description,
	unsigned long *levels);
/* whether a stage of these is the stars' bitmap with our stars drawn in its
place (d3d8_device.c: the draw's HDR tag, a light past white as the
galaxy's stars are); its header's second word is its data */
int sky_layers_stars_bound(void *const *textures, unsigned long count);

#endif
