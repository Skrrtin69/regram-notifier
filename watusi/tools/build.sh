#!/bin/bash
# Build WatusiNotifier.dylib on Linux / WSL with Theos.
#   watusi/tools/build.sh [project-dir] [test]
# Output: watusi/build/WatusiNotifier.dylib, plus a copy of build/RegramNotifierIntents (the
#         extension is the same binary Regram Notifier uses: run tools/build.sh first).
# "test" also compiles the test hooks (test_post.txt / test_route.txt, see WANApp.m).
# Needs: THEOS (default ~/theos) with an iOS SDK (16.x works) and its Linux toolchain, rsync.
set -e
SRC="${1:-$(cd "$(dirname "$0")/../.." && pwd)}"; MODE="${2:-release}"
export THEOS="${THEOS:-$HOME/theos}"
TB="$THEOS/toolchain/linux/iphone/bin"
B="${RGN_BUILD_DIR:-$HOME/.cache/regramnotifier-build}-watusi"
mkdir -p "$B"
rsync -a --delete --exclude .theos --exclude obj --exclude build "$SRC/src" "$SRC/watusi" "$B/"
cd "$B"
find . \( -name '*.sh' -o -name Makefile -o -name '*.plist' -o -name '*.py' \) -exec sed -i 's/\r$//' {} +
cd watusi
make clean >/dev/null 2>&1 || true
if [ "$MODE" = test ]; then make FINALPACKAGE=1 WAN_TEST=1 2>&1 | grep -E 'error|warning|Error|==>|> ' | tail -30
else make FINALPACKAGE=1 2>&1 | grep -E 'error|warning|Error|==>|> ' | tail -30; fi
DY=$(find .theos/obj -name WatusiNotifier.dylib | head -1)
[ -n "$DY" ] || { echo "BUILD FAILED: no WatusiNotifier.dylib"; exit 1; }
[ -f "$SRC/build/RegramNotifierIntents" ] || { echo "missing build/RegramNotifierIntents: run tools/build.sh first (or take it from a release)"; exit 1; }
mkdir -p "$SRC/watusi/build"
cp "$DY" "$SRC/watusi/build/WatusiNotifier.dylib"
cp "$SRC/build/RegramNotifierIntents" "$SRC/watusi/build/RegramNotifierIntents"
echo "=== BUILT WatusiNotifier.dylib ($(stat -c %s "$DY") bytes, $MODE)"
if [ -x "$TB/otool" ]; then "$TB/otool" -L "$DY" | tail -n +2; fi
