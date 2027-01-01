#!/usr/bin/env bash
# Prints small copies of the pictures in a folder in the log, where they can be
# read without downloading the artifact.
set -euo pipefail
small="$(mktemp -d)/small.jpg"
for file in "$1"/*.png; do
  [ -e "$file" ] || continue
  sips -Z 1000 -s format jpeg -s formatOptions 60 "$file" --out "$small" >/dev/null
  echo "PICTURE $(basename "$file" .png) $(base64 <"$small" | tr -d '\n')"
done
