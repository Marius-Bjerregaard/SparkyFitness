#!/bin/bash
# Builds the app on a Mac and installs it on an iPhone connected by cable,
# signed with your own Apple developer team. Run it again to update the app.
#
#   ./scripts/install-on-iphone.sh
#
# The team, the app id and the name are kept in .env, which git ignores.
set -euo pipefail
cd "$(dirname "$0")/.."

fail() {
  echo "$1" >&2
  exit 1
}

[ "$(uname)" = Darwin ] || fail "This needs a Mac."
xcodebuild -version >/dev/null 2>&1 ||
  fail "Install Xcode from the App Store, open it once, then run: sudo xcode-select -s /Applications/Xcode.app"
command -v brew >/dev/null || fail "Install Homebrew first: https://brew.sh"

for tool in node pnpm pod; do
  command -v "$tool" >/dev/null && continue
  case "$tool" in
    pod) brew install cocoapods ;;
    *) brew install "$tool" ;;
  esac
done

# The Apple Watch app is part of the build, so Xcode needs watchOS too.
for platform in iOS watchOS; do
  xcrun simctl list runtimes | grep "^$platform " >/dev/null ||
    xcodebuild -downloadPlatform "$platform"
done

touch .env
if ! grep -q '^EXPO_DEV_APPLE_TEAM_ID=.' .env; then
  echo "Your Team ID has 10 characters. Find it on https://developer.apple.com/account under Membership details."
  read -r -p "Team ID: " team
  [[ "$team" =~ ^[A-Z0-9]{10}$ ]] || fail "That is not a Team ID."
  id="app.sparkyfitness.$(echo "$team" | tr '[:upper:]' '[:lower:]')"
  cat >>.env <<ENV
EXPO_DEV_APPLE_TEAM_ID=$team
EXPO_DEV_BUNDLE_IDENTIFIER=$id
IOS_APP_GROUP_DEV=group.$id
EXPO_DEV_APP_NAME=SparkyFitness
ENV
fi

(cd .. && pnpm install --frozen-lockfile --filter "." --filter "sparkyfitnessmobile...")
pnpm run ios:release:clean
