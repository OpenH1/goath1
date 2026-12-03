"""rt2 ceiling test (#1717): every light-transport kernel compiled with the ceiling's cuts (CEILING_EYE,
CEILING_MOVERS, ...) into a folder for HALO_LT_SHADER_DIR.

    python3 tools/rt2_ceiling_kernels.py <folder> CEILING_EYE CEILING_MOVERS
"""
import concurrent.futures
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tools import vulkan_lt_shaders as k  # noqa: E402


def main() -> int:
    folder = Path(sys.argv[1])
    cuts = sys.argv[2:]
    folder.mkdir(parents=True, exist_ok=True)
    # (NVIDIA's set: the RADV set's kernels share its names)
    kernels = k.KERNELS
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        made = list(pool.map(lambda kernel: k.spirv(k.FOLDER / kernel[1], [*kernel[2], *cuts], validate=False),
                             kernels))
    for (name, source, defines), words in zip(kernels, made):
        (folder / f"{k.kernel_name(source, defines)}.spv").write_bytes(words)
    print(f"{len(kernels)} kernels with {' '.join(cuts) or 'no cuts'} in {folder}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
