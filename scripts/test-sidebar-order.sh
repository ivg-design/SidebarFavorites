#!/bin/bash
# Regression tests for sidebar order preservation, wake/mount recovery,
# Remove All suspension, Finder-side reorder observation, and Locations-only favorites.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
source_dir="$root/SidebarFavoritesManager"
work=$(mktemp -d "${TMPDIR:-/tmp}/sbf-order.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

xcrun clang -fobjc-arc -fmodules -c "$source_dir/Services/SFLBridge.m" -o "$work/sfl.o"
xcrun clang -fobjc-arc -fmodules -c "$source_dir/Services/CoreThemeCatalogWriter.m" -o "$work/catalog.o"

xcrun swiftc -parse-as-library \
    -import-objc-header "$source_dir/SidebarFavoritesManager-Bridging-Header.h" \
    "$source_dir"/Models/*.swift \
    "$source_dir"/Services/*.swift \
    "$root/scripts/tests/SidebarOrderRecovery.swift" \
    "$work/sfl.o" "$work/catalog.o" \
    -framework AppKit -framework CoreServices -framework UniformTypeIdentifiers \
    -o "$work/check-sidebar-order"

"$work/check-sidebar-order" "$work"
