#!/usr/bin/env bash
# Runs the test suite (Swift Testing).
#
# On machines with only Command Line Tools (no full Xcode), the bundled Testing.framework
# lives under $DEVELOPER_DIR/Library/Developer/Frameworks and its interop library under
# $DEVELOPER_DIR/Library/Developer/usr/lib. SwiftPM does not add those to the search and
# rpath paths automatically, so they are added explicitly here.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

DEV_DIR="$(xcode-select -p)"
FRAMEWORKS_DIR="$DEV_DIR/Library/Developer/Frameworks"
INTEROP_DIR="$DEV_DIR/Library/Developer/usr/lib"

if [[ -d "$FRAMEWORKS_DIR/Testing.framework" ]]; then
    exec swift test \
        -Xswiftc -F -Xswiftc "$FRAMEWORKS_DIR" \
        -Xlinker -F -Xlinker "$FRAMEWORKS_DIR" \
        -Xlinker -rpath -Xlinker "$FRAMEWORKS_DIR" \
        -Xlinker -rpath -Xlinker "$INTEROP_DIR" \
        "$@"
else
    exec swift test "$@"
fi
