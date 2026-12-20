"""Create disposable review rolls. Run from a checkout with Swift, Pillow and Node."""
import argparse
import json
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

from PIL import Image, ImageOps

here = Path(__file__).resolve().parent
repo = here.parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("output", type=Path, help="A new directory under the test root")
args = parser.parse_args()
out = args.output.resolve()
out.mkdir()
(out / "roll").mkdir()
(out / "mixed").mkdir()
subprocess.run(["node", here / "fetch-raw.mjs"], check=True)
for raw in json.loads((here / "raw.json").read_text()):
    shutil.copyfile(here.parent / ".fixture-cache/e" / raw["name"], out / "mixed" / raw["name"])

with tempfile.TemporaryDirectory(dir=out) as work:
    temp = Path(work)
    photos = sorted((repo / "ui/public/scans").glob("*.webp"), key=lambda p: int(p.stem))
    assert len(photos) == 10
    for i, photo in enumerate(photos):
        with Image.open(photo) as image:
            rgb = ImageOps.fit(image.convert("RGB"), (1080, 720), Image.Resampling.LANCZOS)
            (temp / f"{i}.rgb").write_bytes(rgb.tobytes())
    # Compile the test helper with the actual shared sources, outside the app graph.
    exe = temp / "negative-lab.exe"
    obj = temp / ("JNLCore.obj" if os.name == "nt" else "JNLCore.o")
    subprocess.run(["swiftc", "-O", "-whole-module-optimization", "-parse-as-library",
                    "-module-name", "JNLCore", "-package-name", "JNL", "-emit-module", "-emit-object",
                    *sorted((repo / "Sources/JNLCore").glob("*.swift")), "-o", obj], check=True, cwd=temp)
    subprocess.run(["swiftc", "-O", "-parse-as-library", "-I", temp, obj,
                    here.parent / "JNLCoreTests/Support/SimulatedC41Film.swift",
                    here / "Negatives.swift", "-o", exe], check=True, cwd=temp)
    subprocess.run([exe, temp, out], check=True)

shutil.copyfile(next((out / "roll").glob("01-*.tif")), out / "mixed" / "01-negative.tif")
for path in out.glob("**/*.tif"):
    with Image.open(path) as image:
        channels = 4 if path.name == "infrared.tif" else 3
        assert image.tag_v2[258] == (16,) * channels and image.tag_v2[277] == channels
        assert path.stat().st_size == 160 + image.width * image.height * channels * 2
        if channels == 4:
            assert image.getchannel("A").getextrema()[0] < 100
print("Review rolls ready in", out)
