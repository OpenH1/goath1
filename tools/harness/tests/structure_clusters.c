/*
STRUCTURE_CLUSTERS.C

The structure's cluster sets (port/linux/game/world_rt_game.c's
world_rt_source_structure_clusters; test_structure_clusters.py): each render
triangle's set of the clusters whose subclusters list its surface (a surface in
two clusters is in both), the sets' visibility by the BSP's PVS rows (set r
sees set e where a cluster of e is in the PVS of a cluster of r, a cluster
always seeing itself), and its memory from the allocator its free gives back
to: the game's file maps malloc and free to the debug allocator (cseries.h),
which crashed on a pointer the C library's calloc gave (b30's first frame).
*/

#include "harness.h"

#include <stddef.h>

/* ---------- the game's types, as world_rt_game.c reads them */

typedef unsigned short word;
typedef struct { real x0, x1, y0, y1, z0, z1; } real_rectangle3d;
struct tag_block { long count; void *address; void *definition; };
struct tag_data { long size; long flags; long stream; void *address; void *definition; };
struct structure_bsp { struct tag_block clusters, surfaces; struct tag_data cluster_data; };

#define MAXIMUM_CLUSTERS_PER_STRUCTURE 512
#define BIT_VECTOR_SIZE_IN_LONGS(bits) (((bits) + 31) >> 5)
#define BIT_VECTOR_SIZE_IN_BYTES(bits) (BIT_VECTOR_SIZE_IN_LONGS(bits) * 4)
#define BIT_VECTOR_TEST_FLAG(vector, bit) ((((vector)[(bit) >> 5]) >> ((bit) & 31)) & 1)
#define TAG_BLOCK_GET_ELEMENT(block, index, type) (&((type *)(block)->address)[index])

struct world_rt_cluster_layout
{
	short sky_index, fog_designator, background_sound_palette_index, sound_environment_palette_index;
	short weather_palette_index, transition_structure_bsp_index, first_runtime_decal_index;
	word runtime_decal_count;
	long unused[6];
	struct tag_block predicted_resources;
	struct tag_block subclusters;
	word first_lens_flare_marker_index, lens_flare_marker_count;
	struct tag_block surface_indices, mirrors, portal_indices;
};
struct world_rt_subcluster_layout
{
	real_rectangle3d world_bounds;
	struct tag_block surface_indices;
};

/* ---------- the fake BSP

Three clusters: 0's two subclusters list surfaces 0, 1 and 5, and 0 again; 1's
lists 1, 2 and 9 (past the surfaces: skipped); 2's lists 3. PVS: 0 and 1 see
each other; 2 sees none (itself all the same). Surface 4 is in no cluster;
surfaces 0 and 5 are both in cluster 0 alone (0 listed twice there). */

static long subcluster0a[] = { 0, 1, 5 }, subcluster0b[] = { 0 }, subcluster1[] = { 1, 2, 9 }, subcluster2[] = { 3 };
static struct world_rt_subcluster_layout subclusters0[2], subclusters1[1], subclusters2[1];
static struct world_rt_cluster_layout clusters[3];
static unsigned long pvs_rows[3] = { 0x2, 0x1, 0x0 };
static struct structure_bsp bsp;

static struct structure_bsp *global_structure_bsp_get(void)
{
	return &bsp;
}

static short world_rt_source_bsp(void)
{
	return 0;
}

static unsigned long *structure_bsp_get_cluster_pvs(struct structure_bsp *structure_bsp, short cluster_index)
{
	(void)structure_bsp;
	return &pvs_rows[cluster_index];
}

static void subcluster_make(struct world_rt_subcluster_layout *subcluster, long *indices, long count)
{
	memset(subcluster, 0, sizeof(*subcluster));
	subcluster->surface_indices.count = count;
	subcluster->surface_indices.address = indices;
}

static void bsp_make(void)
{
	memset(clusters, 0, sizeof(clusters));
	subcluster_make(&subclusters0[0], subcluster0a, 3);
	subcluster_make(&subclusters0[1], subcluster0b, 1);
	subcluster_make(&subclusters1[0], subcluster1, 3);
	subcluster_make(&subclusters2[0], subcluster2, 1);
	clusters[0].subclusters.count = 2;
	clusters[0].subclusters.address = subclusters0;
	clusters[1].subclusters.count = 1;
	clusters[1].subclusters.address = subclusters1;
	clusters[2].subclusters.count = 1;
	clusters[2].subclusters.address = subclusters2;
	memset(&bsp, 0, sizeof(bsp));
	bsp.clusters.count = 3;
	bsp.clusters.address = clusters;
	bsp.surfaces.count = 6;
	bsp.surfaces.address = clusters;
	bsp.cluster_data.size = 3 * 4;
	bsp.cluster_data.address = pvs_rows;
}

/* ---------- the debug allocator (cseries.h's malloc and free): free of a
pointer it never gave out fails, as debug_free crashed */

#define TRACKED 64
static void *tracked[TRACKED];
static int tracked_count;

static void *tracked_malloc(size_t size)
{
	void *made = (malloc)(size ? size : 1);
	int index;

	for (index = 0; index < TRACKED && tracked[index]; index++)
		;
	CHECK(index < TRACKED, "too many blocks");
	tracked[index] = made;
	tracked_count++;
	return made;
}

static void tracked_free(void *pointer)
{
	int index;

	if (!pointer)
		return;
	for (index = 0; index < TRACKED && tracked[index] != pointer; index++)
		;
	CHECK(index < TRACKED, "free of a pointer the debug allocator never gave out (a calloc?)");
	tracked[index] = NULL;
	tracked_count--;
	(free)(pointer);
}

#define malloc(size) tracked_malloc(size)
#define free(pointer) tracked_free(pointer)

#include "under_test.inc"

#undef malloc
#undef free

int main(int argc, char **argv)
{
	char const *test = argc > 1 ? argv[1] : "";
	long surfaces[8] = { 0, 1, 2, 3, 1, 0, 4, 5 }, row_words = 0, count;
	unsigned short sets[8];
	unsigned int rows[4];

	bsp_make();
	if (!strcmp(test, "sets"))
	{
		/* (its sets: {0}, {0, 1}, {1}, {2}; surface 4 in none; 5's {0} as 0's, listed twice) */
		count = world_rt_source_structure_clusters(0, surfaces, 8, sets, NULL, 0, &row_words);
		CHECK(count == 4 && row_words == 1, "%ld sets of %ld words", count, row_words);
		CHECK(sets[0] == 0 && sets[1] == 1 && sets[2] == 2 && sets[3] == 3, "sets %u %u %u %u", sets[0], sets[1],
			sets[2], sets[3]);
		CHECK(sets[4] == 1 && sets[5] == 0, "a set found again is not the same: %u %u", sets[4], sets[5]);
		CHECK(sets[6] == 0xFFFF, "a surface in no cluster has a set: %u", sets[6]);
		CHECK(sets[7] == 0, "a cluster listing a surface twice makes it another set: %u", sets[7]);
	}
	else if (!strcmp(test, "visibility"))
	{
		count = world_rt_source_structure_clusters(0, surfaces, 8, sets, rows, 4, &row_words);
		CHECK(count == 4 && row_words == 1, "%ld sets of %ld words", count, row_words);
		/* (sets {0}, {0, 1}, {1} see each other, not {2}; {2} sees itself alone) */
		CHECK(rows[0] == 0x7 && rows[1] == 0x7 && rows[2] == 0x7, "rows %x %x %x", rows[0], rows[1], rows[2]);
		CHECK(rows[3] == 0x8, "cluster 2's set sees %x (itself alone)", rows[3]);
		/* (too little room: none) */
		CHECK(world_rt_source_structure_clusters(0, surfaces, 8, sets, rows, 3, &row_words) == 0 && row_words == 0,
			"rows written past their room");
	}
	else if (!strcmp(test, "allocator"))
	{
		/* (every block from the debug allocator and given back to it) */
		world_rt_source_structure_clusters(0, surfaces, 8, sets, NULL, 0, &row_words);
		world_rt_source_structure_clusters(0, surfaces, 8, sets, rows, 4, &row_words);
		CHECK(tracked_count == 0, "%d blocks kept", tracked_count);
	}
	else
		return 2;
	return 0;
}
