#!/bin/bash
# Static check of a patched IPA with the real Mach-O tools (run inside WSL):
#   wsl -d Ubuntu -- bash /mnt/c/.../tools/verify_ipa.sh /mnt/c/.../patched.ipa
set -e
IPA="$1"; [ -f "$IPA" ] || { echo "usage: $0 <patched.ipa>"; exit 2; }
TB="${THEOS:-$HOME/theos}/toolchain/linux/iphone/bin"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
APP=$(unzip -Z1 "$IPA" 'Payload/*.app/Info.plist' | grep -E '^Payload/[^/]+\.app/Info\.plist$' | sed 's#/Info.plist##')
EXE=$(unzip -p "$IPA" "$APP/Info.plist" | python3 -I -c "import plistlib,sys; print(plistlib.loads(sys.stdin.buffer.read())['CFBundleExecutable'])")
X="PlugIns/RegramNotifierIntents.appex"
unzip -q "$IPA" "$APP/$EXE" "$APP/RegramNotifier.dylib" "$APP/$X/*" "$APP/Info.plist" "$APP/Intents.intentdefinition" -d "$W"
A="$W/$APP"
echo "== $EXE: last load commands"
"$TB/otool" -l "$A/$EXE" | grep -B1 -A5 -E 'LC_LOAD_WEAK_DYLIB|LC_LOAD_DYLIB' | grep -E 'cmd |name ' | tail -8
echo "== $EXE: header"; "$TB/otool" -h "$A/$EXE" | tail -1
echo "== RegramNotifier.dylib"; "$TB/otool" -L "$A/RegramNotifier.dylib" | sed -n '1,2p'; file "$A/RegramNotifier.dylib" | cut -d: -f2
"$TB/nm" -U "$A/RegramNotifier.dylib" 2>/dev/null | grep -c . | sed 's/^/   defined symbols: /'
echo "== extension"; file "$A/$X/RegramNotifierIntents" | cut -d: -f2
"$TB/otool" -L "$A/$X/RegramNotifierIntents" | tail -n +2
"$TB/nm" -u "$A/$X/RegramNotifierIntents" | grep -E 'NSExtensionMain|INExtension|INIntent$|INIntentResponse|UNUserNotificationCenter|UNMutableNotificationContent'
for c in RGNIntentExtension RGNIntentHandler RegramPostNotificationIntent RegramPostNotificationIntentResponse; do
  "$TB/otool" -ov "$A/$X/RegramNotifierIntents" 2>/dev/null | grep -q "name .* $c\$" && echo "   class $c: present" || echo "   class $c: NOT FOUND"
done
echo "== plists"
python3 -I - "$A" "$X" <<'PY'
import plistlib, sys, os
a, x = sys.argv[1], sys.argv[2]
i = plistlib.load(open(os.path.join(a, "Info.plist"), "rb"))
e = plistlib.load(open(os.path.join(a, x, "Info.plist"), "rb"))
d = plistlib.load(open(os.path.join(a, "Intents.intentdefinition"), "rb"))
print("   app  :", i["CFBundleIdentifier"], i["CFBundleShortVersionString"], i["CFBundleVersion"], "NSUserActivityTypes has intent:", "RegramPostNotificationIntent" in i["NSUserActivityTypes"])
print("   appex:", e["CFBundleIdentifier"], e["CFBundleShortVersionString"], e["CFBundleVersion"], e["CFBundlePackageType"], e["NSExtension"])
it = d["INIntents"][0]
print("   intent:", it["INIntentName"] + "Intent", [p["INIntentParameterName"] for p in it["INIntentParameters"]], "output:", it["INIntentResponse"].get("INIntentResponseOutput"))
print("   same definition in app and appex:", open(os.path.join(a, "Intents.intentdefinition"), "rb").read() == open(os.path.join(a, x, "Intents.intentdefinition"), "rb").read())
PY
