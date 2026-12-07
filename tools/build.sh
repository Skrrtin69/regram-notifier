#!/bin/bash
# Build the three binaries on Linux / WSL with Theos.
#   tools/build.sh [project-dir]
# Output: build/RegramNotifier.dylib, build/RegramNotifierIntents, build/StoryGroups.dylib
#         (the inputs of tools/patch_ipa.py).
# Needs: THEOS (default ~/theos) with an iOS SDK (16.x works) and its Linux toolchain, rsync.
# The project is copied to a Linux folder first (dpkg/ldid dislike Windows-mounted files).
set -e
SRC="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
export THEOS="${THEOS:-$HOME/theos}"
TB="$THEOS/toolchain/linux/iphone/bin"
B="${RGN_BUILD_DIR:-$HOME/.cache/regramnotifier-build}"
mkdir -p "$B"
rsync -a --delete --exclude .theos --exclude obj --exclude out --exclude build --exclude .git "$SRC/" "$B/"
cd "$B"
find . \( -name '*.sh' -o -name Makefile -o -name '*.plist' -o -name '*.intentdefinition' -o -name '*.py' \) -exec sed -i 's/\r$//' {} +
show() { grep -v -E '^\s*$' | grep -E 'error|warning|Error|==>|> ' | tail -30; }

make clean >/dev/null 2>&1 || true
make FINALPACKAGE=1 2>&1 | show
DY=$(find .theos/obj -name RegramNotifier.dylib | head -1)
[ -n "$DY" ] || { echo "BUILD FAILED: no RegramNotifier.dylib"; exit 1; }

( cd appex && { make clean >/dev/null 2>&1 || true; } && make FINALPACKAGE=1 RGN_FLAVOR=ipa 2>&1 | show )
AX=$(find appex/.theos/obj -type f -name RegramNotifierIntents | head -1)
[ -n "$AX" ] || { echo "BUILD FAILED: no extension executable"; exit 1; }

( cd storygroups && { make clean >/dev/null 2>&1 || true; } && make FINALPACKAGE=1 2>&1 | show )
SG=$(find storygroups/.theos/obj -name StoryGroups.dylib | head -1)
[ -n "$SG" ] || { echo "BUILD FAILED: no StoryGroups.dylib"; exit 1; }

mkdir -p "$SRC/build"
cp "$DY" "$SRC/build/RegramNotifier.dylib"
cp "$AX" "$SRC/build/RegramNotifierIntents"
cp "$SG" "$SRC/build/StoryGroups.dylib"
for f in "$DY" "$AX" "$SG"; do
  echo "=== BUILT $(basename "$f") ($(stat -c %s "$f") bytes)"
  if [ -x "$TB/otool" ]; then "$TB/otool" -L "$f" | tail -n +2; fi
done
