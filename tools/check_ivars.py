#!/usr/bin/env python3
"""Do the instance variables listed in a file still exist, with the expected kind of type?
usage: check_ivars.py <app.ipa> <list file>      (lines: Class  _variable  @|B)"""
import os, re, struct, sys, zipfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check_hooks import Image  # noqa: E402


def ivars_of(img, wanted):
    """{class name: {ivar name: type encoding}} for the wanted classes defined in this image."""
    out = {}
    sect = img.sects.get(("__DATA_CONST", "__objc_classlist")) or img.sects.get(("__DATA", "__objc_classlist"))
    if not sect:
        return out
    addr, size, _ = sect
    for i in range(size // 8):
        cls = img.ptr(addr + i * 8)
        if not cls:
            continue
        ro = img.ptr(cls + 32) & ~7
        if not ro or img.off(ro) is None:
            continue
        name = img.cstr(img.ptr(ro + 24))
        if name not in wanted:
            continue
        found = {}
        lst = img.ptr(ro + 48)
        if lst and img.off(lst) is not None:
            entsize, count = struct.unpack_from("<II", img.d, img.off(lst))
            if entsize == 32 and count < 5000:
                for k in range(count):
                    e = lst + 8 + k * 32
                    found[img.cstr(img.ptr(e + 8))] = img.cstr(img.ptr(e + 16)) or "?"
        out[name] = found
    return out


def main():
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    wanted = []
    for line in open(sys.argv[2], encoding="utf-8"):
        parts = line.split("#")[0].split()
        if len(parts) == 3:
            wanted.append(tuple(parts))
    classes = {w[0] for w in wanted}
    have = {}
    z = zipfile.ZipFile(sys.argv[1])
    for n in z.namelist():
        if not re.match(r"^Payload/[^/]+\.app/([^/]+|Frameworks/[^/]+\.framework/[^/.]+)$", n) or n.endswith("/"):
            continue
        if z.getinfo(n).file_size < 1 << 20:
            continue
        data = z.read(n)
        try:
            img = Image(n.split("/")[-1], data)
        except Exception:
            continue
        have.update(ivars_of(img, classes))
    bad = 0
    for cls, name, kind in wanted:
        types = have.get(cls)
        if types is None:
            print(f"   class not found      {cls}"); bad += 1
        elif name not in types:
            print(f"   variable not found   {cls}  {name}"); bad += 1
        elif not types[name].startswith(kind):
            print(f"   type changed         {cls}  {name}   now {types[name]!r}, expected {kind}"); bad += 1
    print("all instance variables resolve" if not bad else f"{bad} instance variable(s) did not resolve")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
