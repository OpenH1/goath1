"""The structure's cluster sets (port/linux/game/world_rt_game.c's world_rt_source_structure_clusters): each triangle's
set of clusters, the sets' PVS visibility, and every block from the allocator its free gives back to (the game's file
maps malloc and free to the debug allocator: a C library calloc crashed b30's first ray-traced frame)."""
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from harness import CHECK_FAILED, build, function, mutated, read, run  # noqa: E402

GAME = "port/linux/game/world_rt_game.c"


def generated(fault=None):
    source = read(GAME)
    code = "\n".join(function(source, name) for name in (
        "cluster_zeroed", "cluster_set_hash", "world_rt_source_structure_clusters"))
    if fault:
        code = mutated(code, *fault)
    return (("under_test.inc", code),)


@pytest.mark.parametrize("case", ["sets", "visibility", "allocator"])
def test_structure_clusters(case):
    status, output = run(build("structure_clusters", generated()), case)
    assert status == 0, output


@pytest.mark.parametrize("fault,case", [
    # a block from the C library's calloc handed to the debug allocator's free (the b30 crash)
    (("\tvoid *made = malloc(count * size);", "\tvoid *made = calloc(count, size);"), "allocator"),
    # a surface's clusters not made each once (a surface twice in one cluster: a set of its own)
    (("\t\t\tif (!kept || list[kept - 1] != list[a])\n", "\t\t\tif (1)\n"), "sets"),
    # a cluster that does not see itself (Halo's rows say nothing of it)
    (("other == index || BIT_VECTOR_TEST_FLAG(data, other)", "BIT_VECTOR_TEST_FLAG(data, other)"), "visibility"),
])
def test_structure_clusters_controls(fault, case):
    status, output = run(build("structure_clusters", generated(fault)), case)
    assert status == CHECK_FAILED, output
