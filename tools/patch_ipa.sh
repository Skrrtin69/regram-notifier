#!/bin/bash
# Patch RegramNotifier into a Regram IPA. Works from Git Bash (Windows) or inside WSL.
#   tools/patch_ipa.sh <Regram.ipa> [output.ipa] [--no-dylib] [--keep-other-extensions]
# Builds the dylib and the extension first if build/ is empty (needs Theos in WSL).
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
IN="$1"; [ -n "$IN" ] && [ -f "$IN" ] || { echo "usage: $0 <Regram.ipa> [output.ipa] [--no-dylib] [--keep-other-extensions]"; exit 2; }
shift
OUT=""; case "${1:-}" in --*|"") ;; *) OUT="$1"; shift;; esac
[ -n "$OUT" ] || OUT="$ROOT/out/$(basename "${IN%.ipa}")_RegramNotifier.ipa"
if [ ! -f "$ROOT/build/RegramNotifier.dylib" ] || [ ! -f "$ROOT/build/RegramNotifierIntents" ]; then
  echo "build/ is incomplete, building first..."
  if command -v wsl.exe >/dev/null 2>&1 && [ -z "${WSL_DISTRO_NAME:-}" ]; then bash "$HERE/wslbuild.sh"
  else bash "$HERE/build.sh" "$ROOT"; fi
fi
case "$(uname -s)" in MINGW*|MSYS*) PY=python;; *) PY=python3;; esac
command -v "$PY" >/dev/null 2>&1 || PY=python3
"$PY" -I "$HERE/patch_ipa.py" "$IN" "$OUT" "$@"
# Do the Instagram / Regram methods the add-ons rely on still exist in this IPA?
# A line that is not "ok" names the feature that will quietly switch itself off.
for LIST in "$ROOT/storygroups/hooks.txt" "$ROOT/routing/app_methods.txt" "$ROOT/routing/badge_methods.txt" "$ROOT/routing/inapp_methods.txt"; do
  echo "== checking $(basename "$LIST") against $(basename "$IN")"
  "$PY" -I "$HERE/check_hooks.py" "$IN" "$LIST" | grep -v -E "^   ok |skipping" || true
done
echo "== checking inapp_ivars.txt against $(basename "$IN")"
"$PY" -I "$HERE/check_ivars.py" "$IN" "$ROOT/routing/inapp_ivars.txt" || true
