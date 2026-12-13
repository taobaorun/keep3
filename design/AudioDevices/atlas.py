"""Pack each Blender turntable into one transparent 12 by 12 texture.

Usage from the project root: python3 design/AudioDevices/atlas.py FRAME_DIRECTORY
Requires ImageMagick 7. Use the same directory passed to render.py.
"""
import json
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[2] / "Keep3/Resources/Assets.xcassets"
frames = Path(sys.argv[1])
for src in sorted(frames.iterdir()):
    if not src.is_dir():
        continue
    files = [src / f"{i:03}.png" for i in range(144)]
    if any(not f.is_file() for f in files):
        raise ValueError(f"Incomplete sequence in {src}")
    target = root / f"Device{src.name}.imageset"
    target.mkdir(parents=True, exist_ok=True)
    output = target / "Turntable.png"
    subprocess.run(["magick", "montage", *map(str, files), "-background", "none",
                    "-tile", "12x12", "-geometry", "112x112+0+0", "miff:" + str(src / "grid.miff")],
                   check=True)
    subprocess.run(["magick", str(src / "grid.miff"), "-strip", "-dither", "None",
                    "-colors", "256", "-depth", "8", "-define", "png:compression-level=9",
                    str(output)], check=True)
    (src / "grid.miff").unlink()
    (target / "Contents.json").write_text(json.dumps({
        "images": [{"filename": output.name, "idiom": "universal", "scale": "1x"}],
        "info": {"author": "xcode", "version": 1},
    }, indent=2)+"\n")
    print(src.name, output.stat().st_size,flush=True)
