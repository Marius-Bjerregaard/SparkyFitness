#!/usr/bin/env bash
# Runs every flow in this folder, in order, against the booted simulator, and
# goes on when one fails. Needs Maestro and testserver/start.sh.
# Usage: run.sh <folder for the pictures and results>
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$1"
out="$(cd "$1" && pwd)"
cd "$out" || exit 1
: >flows.txt
failed=0
for flow in "$here"/[0-9]*.yaml; do
  name="$(basename "$flow" .yaml)"
  echo "== $name"
  if maestro test \
    -e APP_ID="${EXPO_DEV_BUNDLE_IDENTIFIER:-org.SparkyApps.SparkyFitnessMobile1.dev}" \
    -e SERVER_URL="${SERVER_URL:-https://localhost:3911}" \
    -e EMAIL=test@example.com -e PASSWORD='Testpass123!' \
    --debug-output "$out/debug/$name" --flatten-debug-output "$flow"; then
    echo "$name: passed" >>flows.txt
  else
    failed=1
    echo "$name: failed" >>flows.txt
    xcrun simctl io booted screenshot "$name-failed.png"
    maestro hierarchy >"debug/$name-screen.json"
    # What could be found on the screen, in short.
    grep -oE '"(text|accessibilityText|hintText|resource-id|value)" *: *"[^"]+"' \
      "debug/$name-screen.json" | sort -u | head -80
    # Nothing else works without the login.
    [ "$name" = 01-login ] && break
  fi
done
cat flows.txt
exit $failed
