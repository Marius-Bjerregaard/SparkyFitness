"""Gives the exported test pictures their names and prints small copies in the
log, where they can be read without downloading the artifact."""

import base64
import json
import pathlib
import subprocess
import sys

folder = pathlib.Path(sys.argv[1])
manifest = folder / "manifest.json"
for test in json.loads(manifest.read_text()) if manifest.exists() else []:
    for attachment in test["attachments"]:
        file = folder / attachment["exportedFileName"]
        if file.suffix != ".png":
            continue
        name = attachment["suggestedHumanReadableName"].split("_0_")[0]
        file = file.rename(folder / f"{name}.png")
        small = folder / "small.jpg"
        subprocess.run(
            ["sips", "-Z", "1000", "-s", "format", "jpeg", "-s", "formatOptions", "60"]
            + [file, "--out", small],
            check=True,
            stdout=subprocess.DEVNULL,
        )
        print("PICTURE", name, base64.b64encode(small.read_bytes()).decode())
        small.unlink()
