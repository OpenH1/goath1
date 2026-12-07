#!/usr/bin/env python3
"""Compare two moving renders and held scene-linear references from one Halo render recording.

Run on the Vulkan machine containing the recording and built replay. The output directory contains the
two frame-numbered PNG sequences, composed reference PNGs, raw per-lobe float measurements and a manifest.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess

import numpy as np
from PIL import Image, ImageDraw


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def reference_error(view):
    """Tile standard error from eight interleaved held-play means, with a 2% dark-tile floor."""
    width, height = view["width"], view["height"]
    data = np.memmap(view["f32"], dtype="<f4", mode="r", shape=(height, width, 13))
    if Path(view["f32"]).stat().st_size != width * height * 52 or not np.isfinite(data).all():
        raise ValueError(f"invalid linear reference {view['f32']}")
    values = data[:, :, 3]
    mean = float(np.mean(values, dtype=np.float64))
    errors = []
    for y in range(0, height, 32):
        for x in range(0, width, 32):
            batches = data[y:y + 32, x:x + 32, 5:].mean(axis=(0, 1), dtype=np.float64)
            error = batches.std(ddof=1) / np.sqrt(len(batches))
            errors.append(float(error / max(float(batches.mean()), mean * 0.02, 1e-9)))
    return {"mean_linear_luminance": mean, "tile_p90_relative_standard_error": float(np.percentile(errors, 90))}



def compare_pose(paths, output, samples):
    """The full-frame display error and a labeled comparison of the three original PNGs."""
    pictures = []
    for path in paths:
        with Image.open(path) as image:
            pictures.append(image.convert("RGB"))
    if any(image.size != pictures[0].size for image in pictures):
        raise ValueError("different output dimensions for the same recorded frame")
    difference = np.abs(np.asarray(pictures[1], dtype=np.float32) - np.asarray(pictures[2], dtype=np.float32))
    error = {"mean_absolute_rgb_8bit": float(difference.mean(dtype=np.float64)),
             "p90_absolute_rgb_8bit": float(np.percentile(difference, 90))}
    width = min(800, pictures[0].width)
    height = max(1, round(width * pictures[0].height / pictures[0].width))
    sheet = Image.new("RGB", (3 * width, height + 26))
    labels = ["Shipping lt2", "Playable path tracing", f"Held reference ({samples} spp)"]
    for i, (picture, label) in enumerate(zip(pictures, labels)):
        sheet.paste(picture.resize((width, height), Image.Resampling.LANCZOS), (i * width, 26))
        ImageDraw.Draw(sheet).text((i * width + 8, 5), label, fill="white")
    sheet.save(output)
    return error

def run_mode(replay, recording, folder, settings, requests):
    folder.mkdir()
    log = folder / "replay.log"
    environment = dict(os.environ, HALO_LT2_REFERENCE="0", HALO_LT2_VIEW="", HALO_LT_SHADER_DIR="",
                       HALO_RT_AUTO_EXPOSURE="0", **settings)
    with log.open("w") as errors:
        proc = subprocess.run([str(replay), str(recording), "--serve", "--verbose"], env=environment,
                              input="".join(json.dumps(r) + "\n" for r in requests), stdout=subprocess.PIPE,
                              stderr=errors, text=True)
    replies = [json.loads(line) for line in proc.stdout.splitlines() if line.strip()]
    if proc.returncode or len(replies) != len(requests) or not all(r.get("ok") for r in replies):
        raise RuntimeError(f"{folder.name} replay failed, see {log}. {[(r.get('error')) for r in replies if not r.get('ok')]}")
    if settings["HALO_PT"] == "1" and "source-lit path tracing dispatched" not in log.read_text(errors="replace"):
        raise RuntimeError(f"no path tracing dispatch in {log}")
    (folder / "replies.json").write_text(json.dumps(replies, indent=2) + "\n")
    return replies


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("recording", type=Path)
    parser.add_argument("--replay", type=Path, required=True)
    parser.add_argument("--start", type=int, required=True, help="first recorded frame of the moving clip")
    parser.add_argument("--count", type=int, default=60, help="consecutive frames to draw in each moving render")
    parser.add_argument("--frame", type=int, action="append", required=True, help="held reference within the clip, repeatable")
    parser.add_argument("--plays", type=int, default=64, help="held plays of 16 spp each, a multiple of eight")
    parser.add_argument("--bounces", type=int, default=1)
    parser.add_argument("--out", type=Path, required=True, help="new directory for this run")
    args = parser.parse_args()
    if args.start < 0 or not 1 <= args.count <= 100000 or not all(args.start <= n < args.start + args.count for n in args.frame):
        parser.error("choose a nonempty frame interval and reference poses inside it")
    if not 8 <= args.plays <= 100000 or args.plays % 8 or not 1 <= args.bounces <= 8:
        parser.error("plays must be a multiple of 8 in [8, 100000] and bounces in [1, 8]")
    recording, replay = args.recording.resolve(strict=True), args.replay.resolve(strict=True)
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=False)
    metadata = {"recording_sha256": digest(recording), "replay_sha256": digest(replay), "start": args.start,
                "count": args.count, "bounces": args.bounces, "reference_spp": 16 * args.plays, "poses": {}}
    sequence = list(range(args.start, args.start + args.count))
    moving = {}
    for name, enabled in [("lt2", "0"), ("candidate", "1")]:
        folder = out / name
        request = {"cmd": "rt_frames", "n": args.start, "count": args.count, "warm": -1, "last": 1,
                   "every": 1, "dir": str(folder)}
        settings = {"HALO_PT": enabled, "HALO_PT_SPP": "1", "HALO_PT_REFERENCE": "0", "HALO_PT_BOUNCES": str(args.bounces)}
        info, frames = run_mode(replay, recording, folder, settings, [{"cmd": "info"}, request])
        if [p["frame"] for p in frames["pictures"]] != sequence:
            raise RuntimeError(f"{name} did not draw every requested frame")
        if any(not Path(p["png"]).is_file() for p in frames["pictures"]):
            raise RuntimeError(f"{name} missing image")
        moving[name] = {p["frame"]: p["png"] for p in frames["pictures"]}
        metadata[name] = {"width": frames["width"], "height": frames["height"], "build": info.get("build")}
    for n in sorted(set(args.frame)):
        folder = out / f"reference-{n}"
        request = {"cmd": "rt_view", "view": "lt2", "n": n, "hold": args.plays, "last": args.plays, "warm": -1,
                   "pt_mean": True, "accumulate": "lt2,lt2_reflect", "dir": str(folder), "save": str(folder)}
        settings = {"HALO_PT": "1", "HALO_PT_REFERENCE": "1", "HALO_PT_SPP": "16", "HALO_PT_BOUNCES": str(args.bounces)}
        reply, = run_mode(replay, recording, folder, settings, [request])
        if reply.get("pt_mean_plays") != args.plays or not reply.get("pictures") or not Path(reply["pictures"][-1]["png"]).is_file():
            raise RuntimeError(f"frame {n} did not compose the scene-linear mean of every held play")
        views = {v["view"]: v for v in reply["accumulated"]}
        if set(views) != {"lt2", "lt2_reflect"} or any(v["plays"] != args.plays or min(v["batches"]) == 0 for v in views.values()):
            raise RuntimeError(f"frame {n} missing a reference lobe or sample batch")
        metrics = {key: reference_error(v) for key, v in views.items()}
        metrics["candidate_vs_reference_display"] = compare_pose(
            (moving["lt2"][n], moving["candidate"][n], reply["pictures"][-1]["png"]),
            out / f"frame-{n}.png", args.plays * 16)
        metadata["poses"][n] = metrics
    (out / "comparison.json").write_text(json.dumps(metadata, indent=2, allow_nan=False) + "\n")
    print(out / "comparison.json")


if __name__ == "__main__":
    main()
