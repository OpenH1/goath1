"""Exercise PT source publication and hybrid bake transitions without Vulkan or map assets."""
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from harness import CHECK_FAILED, build, function, mutated, read, run  # noqa: E402


def program(fault=None):
    source = read("port/linux/vulkan/xgpu_vulkan_lt2_bake.c")
    code = "\n".join(function(source, name) for name in (
        "lt2_bake_mode", "xgpu_vulkan_lt2_pt_sources_draw", "lt2_sources_ready", "xgpu_vulkan_lt2_bake_settled",
        "xgpu_vulkan_lt2_bake_lamps_generation",
    ))
    if fault:
        code = mutated(code, *fault)
    return build("lt2_source_modes", (("under_test.inc", code),))


@pytest.mark.parametrize("case", ["switch", "publish"])
def test_mode(case):
    status, output = run(program(), case)
    assert status == 0, output


@pytest.mark.parametrize("case,fault", [
    ("switch", ("bake.near_wanted++;", "")),
    ("publish", ("bake.lamps_uploaded && bake.inputs &&", "bake.lamps_uploaded &&")),
    ("publish", ("LT2_BUFFER_OWN_STILL + 1, bake.lamps);", "LT2_BUFFER_OWN_STILL + 1, bake.lamps_shown);")),
])
def test_negative_control(case, fault):
    status, output = run(program(fault), case)
    assert status == CHECK_FAILED, output
