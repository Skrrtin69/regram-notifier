#!/usr/bin/env python3
"""Static check: does each hooked method really exist ON ITS CLASS in an IPA?

    python3 check_hooks.py IN.ipa HOOKS.txt

HOOKS.txt has one hook per line:  ClassName  selector   (# starts a comment).
A Swift class is written the way NSClassFromString takes it: Module.Class.
A class name ending in * matches by prefix (for generic Swift class names).

Unlike a plain string search this walks the Objective-C metadata (__objc_classlist,
class_ro_t, method lists, including the relative method lists and chained-fixup
pointers that the old otool in Theos cannot read) of the main executable,
Regram.dylib and every embedded framework. It reads the IPA and changes nothing.

Limits: a method that the class only INHERITS is reported as "inherited/absent"
(fine for UIKit overrides such as layoutSubviews, which a hook adds as an override);
and existing is not the same as behaving as before.
"""
import os
import plistlib
import struct
import sys
import zipfile

LC_SEGMENT_64 = 0x19


class Image:
    def __init__(self, name, data):
        self.name, self.d = name, data
        magic, _cpu, _sub, _ft, ncmds, _sz, _fl, _r = struct.unpack_from("<IIIIIIII", data, 0)
        if magic != 0xFEEDFACF:
            raise ValueError("not a thin 64-bit Mach-O")
        self.segs, self.sects = [], {}
        off = 32
        self.base = None
        for _ in range(ncmds):
            cmd, size = struct.unpack_from("<II", data, off)
            if cmd == LC_SEGMENT_64:
                segname = data[off + 8:off + 24].split(b"\0")[0].decode()
                vmaddr, vmsize, fileoff, filesize = struct.unpack_from("<QQQQ", data, off + 24)
                nsects = struct.unpack_from("<I", data, off + 64)[0]
                self.segs.append((vmaddr, vmsize, fileoff, filesize))
                if segname == "__TEXT":
                    self.base = vmaddr
                for i in range(nsects):
                    s = off + 72 + i * 80
                    sect = data[s:s + 16].split(b"\0")[0].decode()
                    addr, ssize, soff = struct.unpack_from("<QQI", data, s + 32)
                    self.sects[(segname, sect)] = (addr, ssize, soff)
            off += size
        self.base = self.base or 0

    def off(self, vm):
        for vmaddr, vmsize, fileoff, filesize in self.segs:
            if vmaddr <= vm < vmaddr + filesize:
                return vm - vmaddr + fileoff
        return None

    def ptr(self, vm):
        """Read a pointer slot and undo chained-fixup / pointer-auth packing."""
        o = self.off(vm)
        if o is None:
            return 0
        raw = struct.unpack_from("<Q", self.d, o)[0]
        if raw == 0 or raw >> 63:            # null or a bind (imported symbol)
            return 0
        if self.off(raw) is not None:        # already a plain address
            return raw
        target = raw & 0xFFFFFFFFF           # DYLD_CHAINED_PTR_64(_OFFSET): 36-bit target
        for cand in (target, target + self.base):
            if self.off(cand) is not None:
                return cand
        target = raw & 0xFFFFFFFF            # arm64e auth rebase: 32-bit offset
        for cand in (target + self.base, target):
            if self.off(cand) is not None:
                return cand
        return 0

    def cstr(self, vm):
        o = self.off(vm)
        if o is None:
            return None
        end = self.d.find(b"\0", o, o + 4096)
        return self.d[o:end].decode("utf-8", "replace") if end >= 0 else None

    def methods(self, list_vm):
        o = self.off(list_vm)
        if o is None:
            return {}
        entsize, count = struct.unpack_from("<II", self.d, o)
        relative = bool(entsize & 0x80000000)
        direct = bool(entsize & 0x40000000)
        size = entsize & 0xFFFC
        if count > 20000 or size not in (12, 24):
            return {}
        out = {}
        for i in range(count):
            e = list_vm + 8 + i * size
            eo = self.off(e)
            if eo is None:
                break
            if relative:
                rel, trel = struct.unpack_from("<ii", self.d, eo)
                target = e + rel
                name = self.cstr(target) if direct else self.cstr(self.ptr(target))
                types = self.cstr(e + 4 + trel)
            else:
                name = self.cstr(self.ptr(e))
                types = self.cstr(self.ptr(e + 8))
            if name:
                out[name] = types or "?"
        return out

    def classes(self):
        """Yield (name, {instance method selector: type encoding}) for every class defined here."""
        sect = self.sects.get(("__DATA_CONST", "__objc_classlist")) or self.sects.get(("__DATA", "__objc_classlist"))
        if not sect:
            return
        addr, size, _ = sect
        for i in range(size // 8):
            cls = self.ptr(addr + i * 8)
            if not cls:
                continue
            ro = self.ptr(cls + 32) & ~7
            if not ro or self.off(ro) is None:
                continue
            name = self.cstr(self.ptr(ro + 24))
            mlist = self.ptr(ro + 32) & ~1
            yield name, (self.methods(mlist) if mlist else {})


def mangled(name):
    if "." in name:
        mod, cls = name.split(".", 1)
        return f"_TtC{len(mod)}{mod}{len(cls)}{cls}"
    return name


def main():
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    ipa, hooks_file = sys.argv[1:3]
    hooks = []
    for line in open(hooks_file, encoding="utf-8"):
        line = line.split("#", 1)[0].split()
        if len(line) == 2:
            hooks.append(tuple(line))
    z = zipfile.ZipFile(ipa)
    apps = sorted({n.split("/")[1] for n in z.namelist() if n.startswith("Payload/") and n.count("/") >= 2 and n.split("/")[1].endswith(".app")})
    if len(apps) != 1:
        print(f"ERROR: expected one Payload/*.app, found {apps}")
        return 1
    app = f"Payload/{apps[0]}/"
    info = plistlib.loads(z.read(app + "Info.plist"))
    files = [app + info["CFBundleExecutable"]]
    for n in z.namelist():
        parts = n[len(app):].split("/")
        if n.startswith(app) and len(parts) == 1 and n.endswith(".dylib"):
            files.append(n)
        if n.startswith(app + "Frameworks/") and len(parts) == 3 and parts[1].endswith(".framework") and parts[2] == parts[1][:-10]:
            files.append(n)
    wanted = {mangled(c) for c, _ in hooks}
    prefixes = tuple(w[:-1] for w in wanted if w.endswith("*"))
    found = {}      # class name -> (image, methods)
    total = 0
    for n in files:
        try:
            img = Image(os.path.basename(n), z.read(n))
        except Exception as e:
            print(f"   (skipping {os.path.basename(n)}: {e})")
            continue
        count = 0
        for name, methods in img.classes():
            count += 1
            if name in wanted or (prefixes and name and name.startswith(prefixes)):
                found[name] = (img.name, methods)
        total += count
        del img
    print(f"IPA: {os.path.basename(ipa)} ({info.get('CFBundleShortVersionString')}), {total} Objective-C classes read from {len(files)} binaries")
    bad = 0
    for cls, sel in hooks:
        m = mangled(cls)
        hits = [k for k in found if k == m or (m.endswith("*") and k.startswith(m[:-1]))]
        if not hits:
            print(f"   MISSING CLASS   {cls}  {sel}")
            bad += 1
            continue
        for k in hits:
            image, methods = found[k]
            if sel in methods:
                print(f"   ok              {cls}  {sel}   [{image}]  types {methods[sel]}")
            else:
                print(f"   inherited/absent {cls}  {sel}   [{image}, class has {len(methods)} methods]")
                bad += 1
    print("all hooks resolve" if not bad else f"{bad} hook(s) need a look (see above)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
