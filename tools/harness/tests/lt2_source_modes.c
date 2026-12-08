/* PT source preparation exercised with a recording GPU and a pending hybrid cache read. */
#include "harness.h"
#include <stdint.h>

#include "decls.inc"

enum { LT2_BAKE_NONE, LT2_BAKE_WAITING, LT2_BAKE_STARTING, LT2_BAKE_BAKING, LT2_BAKE_WHOLE };
enum { LT2_BUFFER_OWN_STILL = 4 };
struct xgpu_vulkan_buffer { int retired; };
struct xgpu_vulkan_lt2_frame { struct xgpu_vulkan_buffer *bound; };
static struct
{
	struct xgpu_vulkan_buffer *texels, *texels_shown, *list, *lamps_shown, *lamps;
	int sources_only, state, ready, shown, shown_held, seed, differ, list_mode, refreeze, save_pending, audit_pending;
	int boxes_count, boxes_all, holding, letting, hold_whole, hold_scene_waits, room;
	int present, lamps_uploaded, glows_measured, object_glows_measured, loading;
	uint64_t made, inputs, near_made, near_wanted, hold_dropped, light_waited;
	uint64_t hold_asked, hold_began, hold_moved, hold_said, letting_asked;
	double hold_done, hold_most, steady, waited;
	unsigned count, samples, pass;
} bake;
static struct xgpu_vulkan_buffer buffers[5];
static int have_inputs, near_ok, measurements;
static unsigned rendered_frames;
static uint64_t lt2_bake_now(void) { return 1000000000ull; }
static unsigned xgpu_vulkan_lt2_whole_frames(void) { return rendered_frames; }
static int xgpu_vulkan_lt2_reflect_scale_pending(void) { return 0; }
static double lt2_bake_done(void) { return 0; }
static void lt2_bake_settings(void) {}
static int lt2_bake_writer_free(void)
{
	CHECK(!bake.sources_only, "PT load waited for a hybrid file writer");
	return 1;
}
#define host_logf(...) ((void)0)
static void lt2_bake_read_stop(void) { bake.loading = 0; }
static void xgpu_vulkan_lt2_buffer_free(struct xgpu_vulkan_buffer *b) { if (b) b->retired++; }
static int lt2_bake_inputs_whole(void) { return have_inputs; }
static void xgpu_vulkan_lt2_set_buffer(struct xgpu_vulkan_lt2_frame *f, int slot, struct xgpu_vulkan_buffer *b)
{
	CHECK(slot == LT2_BUFFER_OWN_STILL + 1, "expected the live lamp slot");
	f->bound = b;
}
static void lt2_bake_glows(struct xgpu_vulkan_lt2_frame *f) { (void)f; measurements++; }
static void lt2_bake_object_glows(struct xgpu_vulkan_lt2_frame *f) { (void)f; measurements++; }
static int lt2_bake_near(struct xgpu_vulkan_lt2_frame *f)
{
	CHECK(f->bound == bake.lamps && f->bound && !f->bound->retired, "local proposals must index the live table");
	if (near_ok)
		bake.near_made = bake.near_wanted;
	return near_ok;
}
#include "under_test.inc"

static void test_switch(void)
{
	int i;

	bake.made = 42;
	bake.state = LT2_BAKE_WHOLE;
	bake.ready = bake.loading = bake.save_pending = bake.shown_held = bake.holding = 1;
	bake.near_wanted = bake.near_made = 8;
	bake.texels = &buffers[0];
	bake.texels_shown = &buffers[1];
	bake.list = &buffers[2];
	bake.lamps_shown = &buffers[3];
	bake.lamps = &buffers[4];
	bake.glows_measured = bake.object_glows_measured = 1;
	lt2_bake_mode(1);
	CHECK(bake.state == LT2_BAKE_WAITING && !bake.ready && !bake.loading && !bake.save_pending && !bake.shown_held &&
		!bake.holding, "PT entered with stale hybrid state");
	for (i = 0; i < 4; i++)
		CHECK(buffers[i].retired == 1, "hybrid buffer %d still retained", i);
	CHECK(bake.lamps == &buffers[4] && !buffers[4].retired && bake.glows_measured && bake.object_glows_measured,
		"measured emitters and their active buffer must survive the switch");
	CHECK(bake.near_wanted == 9, "PT feedback still accepts hybrid's generation");
	lt2_bake_mode(1);
	CHECK(bake.near_wanted == 9, "stable mode invalidated its source table");
	lt2_bake_mode(0);
	CHECK(!bake.sources_only && !xgpu_vulkan_lt2_bake_settled() && !bake.texels_shown &&
		bake.state == LT2_BAKE_WAITING && bake.near_wanted == 10, "hybrid must load or solve for the current scene");
}

static void test_publish(void)
{
	struct xgpu_vulkan_lt2_frame frame = { 0 };

	lt2_bake_mode(1);
	bake.present = bake.lamps_uploaded = bake.glows_measured = bake.object_glows_measured = have_inputs = 1;
	bake.lamps = &buffers[0];
	bake.lamps_shown = &buffers[1];
	bake.inputs = 7;
	CHECK(!xgpu_vulkan_lt2_pt_sources_draw(&frame) && !xgpu_vulkan_lt2_bake_settled(),
		"unexpected readiness when the GPU could not publish local proposals");
	near_ok = 1;
	CHECK(xgpu_vulkan_lt2_pt_sources_draw(&frame) && measurements == 4 && xgpu_vulkan_lt2_bake_settled() &&
		xgpu_vulkan_lt2_bake_lamps_generation() == bake.near_wanted, "source generation did not become playable");
	bake.inputs = 0;
	CHECK(!xgpu_vulkan_lt2_bake_settled(), "a new glow measurement must be uploaded before releasing the hold");
	bake.inputs = 8;
	bake.near_wanted++;
	CHECK(!xgpu_vulkan_lt2_bake_settled(), "changed lamps require matching GPU proposals");
	lt2_bake_mode(0);
	CHECK(xgpu_vulkan_lt2_pt_sources_draw(&frame) && measurements == 4 && frame.bound == bake.lamps,
		"PT diagnostics must sample the active table after hybrid measures its own still light");
}

static void test_load(void)
{
	lt2_bake_mode(1);
	bake.made = bake.present = bake.lamps_uploaded = bake.inputs = 1;
	bake.glows_measured = bake.object_glows_measured = have_inputs = 1;
	bake.near_made = bake.near_wanted;
	bake.hold_most = 30;
	bake.state = LT2_BAKE_WAITING;
	bake.holding = 1;
	CHECK(xgpu_vulkan_lt2_bake_settled(), "the final held dispatch has published all emitters");
	CHECK(xgpu_vulkan_lt2_bake_hold(1) & XGPU_STREAM_BAKE_HOLD_HELD,
		"released on the preparation frame before a playable frame was drawn");
	rendered_frames = LT2_BAKE_HOLD_WHOLE_FRAMES;
	CHECK(xgpu_vulkan_lt2_bake_hold(1) == 0, "the completed PT view did not release the loading screen");
}

int main(int argc, char **argv)
{
	if (argc == 2 && !strcmp(argv[1], "switch"))
		test_switch();
	else if (argc == 2 && !strcmp(argv[1], "load"))
		test_load();
	else if (argc == 2 && !strcmp(argv[1], "publish"))
		test_publish();
	else
		return 2;
	return 0;
}
