#!/usr/bin/env python3
"""Static check: do the Instagram / Regram classes and selectors an add-on relies on
still exist in a given IPA?

    python3 check_symbols.py IN.ipa SOURCE_DIR [--skip FILE ...]

Collects every class-like and selector-like string literal (and every @selector())
from the Objective-C sources, then looks each one up in the IPA's main executable
and in Regram.dylib. It reads the IPA; it never changes it.

A name that is found only proves the string is in the binary, not that the method
still behaves the same. A name that is NOT found is a real warning: that hook or
call will be skipped (the add-ons guard every lookup) and the feature behind it is
gone until the source is updated.
"""
import glob
import os
import plistlib
import re
import sys
import zipfile

NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_.]*(?::(?:[A-Za-z_][A-Za-z0-9_]*:)*)?")
LITERAL = re.compile(r'@"((?:[^"\\]|\\.)*)"')
SELECTOR = re.compile(r"@selector\(([^)]+)\)")
# Names every app has (UIKit / Foundation); not worth reporting.
SYSTEM = ("UI", "NS", "CA", "CG", "AV", "UN", "IN", "WK", "PH")


def candidates(src_dir, skip):
    out = {}
    for path in sorted(glob.glob(os.path.join(src_dir, "*.m")) + glob.glob(os.path.join(src_dir, "*.h"))):
        base = os.path.basename(path)
        if base in skip:
            continue
        text = open(path, encoding="utf-8").read()
        found = set(m.group(1).strip() for m in SELECTOR.finditer(text))
        for m in LITERAL.finditer(text):
            v = m.group(1)
            if len(v) < 6 or not NAME.fullmatch(v):
                continue
            looks_like_code = ":" in v or v.startswith(("IG", "RG", "FR", "FB", "_")) or \
                (re.search(r"[a-z][A-Z]", v) and " " not in v and "." not in v) or \
                re.fullmatch(r"[A-Z][A-Za-z0-9]+\.[A-Z][A-Za-z0-9]+", v)
            if looks_like_code:
                found.add(v)
        for v in found:
            out.setdefault(v, set()).add(base)
    return out


def needles(name):
    """Byte strings whose presence shows the name exists in a Mach-O."""
    if "." in name and ":" not in name:           # Swift "Module.Class" -> mangled _TtC6Module5Class
        mod, cls = name.split(".", 1)
        return [f"{len(mod)}{mod}{len(cls)}{cls}".encode(), name.encode()]
    return [name.encode()]


def main():
    args = sys.argv[1:]
    skip = set()
    while "--skip" in args:
        i = args.index("--skip")
        skip.add(args[i + 1])
        del args[i:i + 2]
    if len(args) != 2:
        print(__doc__)
        return 2
    ipa, src = args
    z = zipfile.ZipFile(ipa)
    apps = sorted({n.split("/")[1] for n in z.namelist() if n.startswith("Payload/") and n.count("/") >= 2 and n.split("/")[1].endswith(".app")})
    if len(apps) != 1:
        print(f"ERROR: expected one Payload/*.app, found {apps}")
        return 1
    app = f"Payload/{apps[0]}/"
    info = plistlib.loads(z.read(app + "Info.plist"))
    print(f"IPA: {os.path.basename(ipa)}  ({info.get('CFBundleShortVersionString')})")
    blobs = {info["CFBundleExecutable"]: z.read(app + info["CFBundleExecutable"])}
    if app + "Regram.dylib" in z.namelist():
        blobs["Regram.dylib"] = z.read(app + "Regram.dylib")
    else:
        print("WARNING: no Regram.dylib in this IPA")
    # Instagram keeps much of its code (design system, networking) in embedded frameworks.
    for n in z.namelist():
        parts = n[len(app):].split("/")
        if n.startswith(app + "Frameworks/") and len(parts) == 3 and parts[1].endswith(".framework") \
                and parts[2] == parts[1][:-len(".framework")]:
            blobs[parts[1]] = z.read(n)
    cands = candidates(src, skip)
    missing = []
    where_count = {k: 0 for k in blobs}
    for name in sorted(cands):
        hits = [k for k, blob in blobs.items() if any(n in blob for n in needles(name))]
        if not hits and name.startswith(SYSTEM):
            continue
        if hits:
            for k in hits:
                where_count[k] += 1
        else:
            missing.append(name)
    print(f"checked {len(cands)} names from {src}: " + ", ".join(f"{v} found in {k}" for k, v in where_count.items()))
    if missing:
        print(f"NOT FOUND ({len(missing)}):")
        for name in missing:
            print(f"   {name}    (used in {', '.join(sorted(cands[name]))})")
    else:
        print("every name was found")
    return 0


if __name__ == "__main__":
    sys.exit(main())
