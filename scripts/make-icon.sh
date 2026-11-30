#!/bin/zsh
# Regenerates Resources/AppIcon.icns (and AppIcon-preview.png) from code.
#   scripts/make-icon.sh [output-dir]
set -euo pipefail
cd "$(dirname "$0")/.."
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
swiftc -O -o "$TMP/make-icon" scripts/icon/main.swift Sources/DumpApp/StatusIcon.swift
"$TMP/make-icon" "${1:-Resources}"
