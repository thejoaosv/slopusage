#!/usr/bin/env bash
set -euo pipefail

# Generates iOS/SlopUsage.xcodeproj and builds the iPhone app with its widgets.
#
# Usage: script/build_ios.sh [generate|simulator|device]
#   generate   only write the Xcode project, to open and run from Xcode
#   simulator  build for the simulator, signed to run locally (default)
#   device     build for an iPhone, signed with the team in iOS/project.yml
# Env:   DEMO=1  build with sample accounts and usage instead of the user's
#
# Needs xcodegen (brew install xcodegen). The app lands in .build/ios/Build/Products.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
MODE="${1:-simulator}"
DERIVED="$ROOT_DIR/.build/ios"
ICONS="$ROOT_DIR/iOS/Generated/ProviderIcons.xcassets"

# iOS draws SVGs only from an asset catalog, so make one from the icons the Mac app ships.
rm -rf "$ICONS"
mkdir -p "$ICONS"
echo '{"info":{"author":"xcode","version":1}}' >"$ICONS/Contents.json"
for icon in "$ROOT_DIR"/Sources/SlopUsage/Resources/ProviderIcons/*.svg; do
  name="$(basename "$icon" .svg)"
  mkdir "$ICONS/$name.imageset"
  cp "$icon" "$ICONS/$name.imageset/"
  cat >"$ICONS/$name.imageset/Contents.json" <<JSON
{"images":[{"filename":"$name.svg","idiom":"universal"}],"info":{"author":"xcode","version":1},"properties":{"preserves-vector-representation":true,"template-rendering-intent":"template"}}
JSON
done

xcodegen generate --quiet --spec "$ROOT_DIR/iOS/project.yml"
case "$MODE" in
  generate) exit 0 ;;
  simulator) DESTINATION=(-destination 'generic/platform=iOS Simulator' ARCHS=arm64 CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=) ;;
  device) DESTINATION=(-destination 'generic/platform=iOS' -allowProvisioningUpdates) ;;
  *) echo "usage: script/build_ios.sh [generate|simulator|device]" >&2; exit 2 ;;
esac

SETTINGS=()
[ "${DEMO:-}" = 1 ] && SETTINGS+=('SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) SLOPUSAGE_DEVELOPMENT')
xcodebuild -project "$ROOT_DIR/iOS/SlopUsage.xcodeproj" -scheme SlopUsage -configuration "${CONFIG:-Debug}" \
  -derivedDataPath "$DERIVED" "${DESTINATION[@]}" ${SETTINGS[@]+"${SETTINGS[@]}"} -quiet build
