#!/usr/bin/env python3
"""List Objective-C classes in an IPA whose names match a pattern, with their methods.

    python3 dump_classes.py IN.ipa CLASS_REGEX [METHOD_REGEX]

Reads the IPA (main executable, root dylibs, embedded frameworks) with the same metadata
reader as check_hooks.py and changes nothing. With METHOD_REGEX only matching methods are
printed, and classes without a match are skipped. Swift-only members do not appear: they
are not in the Objective-C metadata.
"""
import os
import plistlib
import re
import sys
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check_hooks import Image  # noqa: E402


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 2
    ipa, class_re = sys.argv[1], re.compile(sys.argv[2])
    method_re = re.compile(sys.argv[3]) if len(sys.argv) > 3 else None
    z = zipfile.ZipFile(ipa)
    apps = sorted({n.split("/")[1] for n in z.namelist() if n.startswith("Payload/") and n.count("/") >= 2 and n.split("/")[1].endswith(".app")})
    app = f"Payload/{apps[0]}/"
    info = plistlib.loads(z.read(app + "Info.plist"))
    files = [app + info["CFBundleExecutable"]]
    for n in z.namelist():
        parts = n[len(app):].split("/")
        if n.startswith(app) and len(parts) == 1 and n.endswith(".dylib"):
            files.append(n)
        if n.startswith(app + "Frameworks/") and len(parts) == 3 and parts[1].endswith(".framework") and parts[2] == parts[1][:-10]:
            files.append(n)
    shown = 0
    for n in files:
        try:
            img = Image(os.path.basename(n), z.read(n))
        except Exception:
            continue
        for name, methods in img.classes():
            if not name or not class_re.search(name):
                continue
            picked = {m: t for m, t in methods.items() if not method_re or method_re.search(m)}
            if method_re and not picked:
                continue
            shown += 1
            print(f"{name}  [{img.name}]  {len(methods)} methods")
            for m in sorted(picked):
                print(f"    {m}    {picked[m]}")
        del img
    print(f"{shown} class(es) shown")
    return 0


if __name__ == "__main__":
    sys.exit(main())
