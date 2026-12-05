/*
GALAXY_IMAGE.H

ui.map's sky\sky_x10\bitmaps\galaxy drawn as a particle galaxy
(port/assets/galaxy: our own fitted particle model and traced clusters, no
bitmap pixels): the image the texture cache draws in that bitmap's place
(xbox_textures.c), made by the Vulkan backend from the rows and the block's
camera (xgpu_galaxy.h, xgpu_vulkan_galaxy.c). The tags' side, which finds
the bitmap and gives the menu camera's heading, is
port/linux/game/galaxy_sky.c. Without HALO_VULKAN, or where
galaxy_image_wanted says no (display.menu_galaxy "off", or "auto" on a GPU
that is not a discrete one), nothing is registered and the bitmap is drawn.
*/

#ifndef GALAXY_IMAGE_H
#define GALAXY_IMAGE_H

/* the drawn view's height in pixels: the image registered in the galaxy
bitmap's place (galaxy_sky_data says which texture that is), sized from it
(galaxy_image_scale); the turn so far is kept, so registering it again for
another screen size does not move the galaxy */
void galaxy_image_register(long view_height);
/* the strip's scale over the 1024 by 256 fit for a view of this many lines,
its texels no larger than the screen's pixels; and the registered image's
(0: none) */
int galaxy_image_scale(long view_height);
int galaxy_image_registered_scale(void);
/* whether the menus draw the galaxy (and the sky's baked layers,
sky_layers.c): display.menu_galaxy "live"; "auto" (and "stored", its old
name) on a discrete GPU; never "off", nor without HALO_VULKAN */
int galaxy_image_wanted(void);
void galaxy_image_forget(void);
/* the menu camera's heading this frame (radians, atan2 of its forward j, i) */
void galaxy_image_frame(float yaw);
/* the image for a texture whose data word is data, and its levels, or 0 */
unsigned int galaxy_sky_texture(unsigned long data, unsigned long *levels);
/* whether a draw's bound stages hold the galaxy's bitmap (its HDR tag) */
int galaxy_sky_bound(void *const *textures, unsigned long count);

#endif
