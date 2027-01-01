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
id="${EXPO_DEV_BUNDLE_IDENTIFIER:-org.SparkyApps.SparkyFitnessMobile1.dev}"

try() {
  maestro test \
    -e APP_ID="$id" \
    -e SERVER_URL="${SERVER_URL:-https://localhost:3911}" \
    -e EMAIL=test@example.com -e PASSWORD='Testpass123!' \
    --debug-output "$out/debug/$name" --flatten-debug-output "$1"
}

# A busy machine makes a flow fail now and then, so each one gets a second try.
# The login needs a fresh app for that.
again() {
  echo "-- $1 once more"
  xcrun simctl io booted screenshot "$1-first-try.png"
  [ "$1" = 01-login ] || return 0
  [ -d "${APP:-}" ] || return 1
  xcrun simctl uninstall booted "$id"
  xcrun simctl install booted "$APP"
}

# A simulator that has just started is busy for minutes, and loses taps.
for _ in $(seq 16); do
  load="$(sysctl -n vm.loadavg | awk '{ print int($2) }')"
  echo "load: $load"
  [ "$load" -lt 8 ] && break
  sleep 30
done

for flow in "$here"/[0-9]*.yaml; do
  name="$(basename "$flow" .yaml)"
  echo "== $name"
  if try "$flow" || { again "$name" && try "$flow"; }; then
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
