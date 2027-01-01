#!/usr/bin/env bash
# Prints small copies of the pictures in a folder in the log, where they can be
# read without downloading the artifact. Maestro keeps the pictures a flow takes
# in folders of its own, so those are searched too.
set -euo pipefail
small="$(mktemp -d)/small.jpg"
seen=" "
while IFS= read -r file; do
  name="$(basename "$file" .png)"
  case "$seen" in *" $name "*) continue ;; esac
  seen="$seen$name "
  sips -Z 1000 -s format jpeg -s formatOptions 60 "$file" --out "$small" >/dev/null
  echo "PICTURE $name $(base64 <"$small" | tr -d '\n')"
done < <(find "$1" "$HOME/.maestro/tests" -name '[0-9][0-9]-*.png' 2>/dev/null | sort)
