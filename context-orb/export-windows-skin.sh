#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")" && pwd)"
build_dir="$(mktemp -d)"
trap 'rm -rf "$build_dir"' EXIT
swiftc -O -swift-version 5 -D ORB_SKIN_EXPORT -framework AppKit \
  "$root/Sources/OrbView.swift" "$root/Sources/Telemetry.swift" "$root/Sources/SkinExport/main.swift" \
  -o "$build_dir/export-skin"
"$build_dir/export-skin" "$root/../desktop/skin"
