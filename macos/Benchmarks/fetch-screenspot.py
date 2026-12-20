#!/usr/bin/env python3
"""Freeze a reproducible external Mac GUI grounding sample, without a desktop."""
import argparse
import concurrent.futures
import hashlib
import json
import pathlib
import random
import subprocess
import urllib.parse
import urllib.request

REPOSITORY = "Voxel51/ScreenSpot"
REVISION = "7ca161c8e104e1c62285145662a0e7041d3ebbdf"
BASE = f"https://huggingface.co/datasets/{REPOSITORY}/resolve/{REVISION}/"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=pathlib.Path)
    parser.add_argument("--count", type=int, default=24)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    annotation_path = args.output / "samples.json"
    if not annotation_path.exists():
        subprocess.run(["curl", "-fL", "--retry", "2", "--output", str(annotation_path), BASE + "samples.json"], check=True)
    samples = json.loads(annotation_path.read_text())["samples"]
    mac = [item for item in samples if item["data_source"]["label"].lower() == "macos"]
    random.Random(20261220).shuffle(mac)
    selected = []
    seen = set()
    for item in mac:
        if item["filepath"] in seen:
            continue
        selected.append(item)
        seen.add(item["filepath"])
        if len(selected) == args.count:
            break
    if len(selected) != args.count:
        raise RuntimeError(f"Only {len(selected)} distinct Mac screenshots available")

    def fetch(item):
        identifier = item["_id"]["$oid"]
        image = args.output / f"{identifier}.jpg"
        source = args.output / f"{identifier}.png"
        if not image.exists():
            subprocess.run(["curl", "-fsSL", "--retry", "2", "--output", str(source), BASE + urllib.parse.quote(item["filepath"])], check=True)
            subprocess.run(["sips", "-Z", "1280", "-s", "format", "jpeg", "-s", "formatOptions", "75", str(source), "--out", str(image)], check=True, stdout=subprocess.DEVNULL)
            source.unlink()
        return {
            "id": identifier,
            "instruction": item["instruction"],
            "kind": item["detection"]["label"],
            "box": item["detection"]["bounding_box"],
            "image": image.name,
            "sha256": hashlib.sha256(image.read_bytes()).hexdigest(),
            "source": item["filepath"],
            "repository": REPOSITORY,
            "revision": REVISION,
        }

    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as workers:
        manifest = list(workers.map(fetch, selected))
    (args.output / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(f"Frozen {len(manifest)} unique macOS grounding examples from {REPOSITORY}@{REVISION}")


if __name__ == "__main__":
    main()
