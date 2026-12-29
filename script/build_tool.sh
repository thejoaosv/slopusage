#!/usr/bin/env bash
# Builds the `slopusage` tool for Linux into dist/: script/build_tool.sh <version> [x86_64|aarch64 ...]
# It needs the open-source Swift toolchain and its matching Static Linux SDK (swift.org/install); Xcode's
# Swift can't use that SDK. SWIFT picks the `swift` to run, SWIFT_SDKS the folder the SDK is in.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: script/build_tool.sh <version> [x86_64|aarch64 ...]}"
[[ "$VERSION" =~ ^[0-9A-Za-z.-]+$ ]] || { echo "“$VERSION” isn’t a version." >&2; exit 1; }
shift
[ $# -gt 0 ] || set -- x86_64 aarch64
SWIFT="${SWIFT:-swift}"
SCRATCH="${SCRATCH:-.build/tool}"
SDKS=()
[ -z "${SWIFT_SDKS:-}" ] || SDKS=(--swift-sdks-path "$SWIFT_SDKS")
export SLOPUSAGE_TOOL=1

VERSION_FILE=Sources/SlopUsageTool/ToolVersion.swift
WORK="$(mktemp -d)"
cp "$VERSION_FILE" "$WORK/version"
trap 'cp "$WORK/version" "$VERSION_FILE"; rm -rf "$WORK"' EXIT
sed "s/\"dev\"/\"$VERSION\"/" "$WORK/version" > "$VERSION_FILE"

mkdir -p dist
for arch in "$@"; do
  build=(build -c release --product slopusage-tool --swift-sdk "$arch-swift-linux-musl" ${SDKS[@]+"${SDKS[@]}"}
    --scratch-path "$SCRATCH/$arch" -Xlinker -s)
  "$SWIFT" "${build[@]}"
  cp "$("$SWIFT" "${build[@]}" --show-bin-path)/slopusage-tool" "$WORK/slopusage"
  file="slopusage-linux-$arch.tar.gz"
  tar -czf "dist/$file" -C "$WORK" slopusage
  (cd dist && { sha256sum "$file" 2>/dev/null || shasum -a 256 "$file"; } > "$file.sha256")
  echo "Built dist/$file"
done
