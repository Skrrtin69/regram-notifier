#!/usr/bin/env python3
"""Patch RegramNotifier into a Regram sideload IPA.

    python3 patch_ipa.py IN.ipa OUT.ipa [--with-storygroups] [--no-dylib]
                         [--keep-other-extensions] [--build DIR] [--resources DIR]
    python3 patch_ipa.py IN.ipa --check [same options]     validate only, write nothing

What it changes inside Payload/<App>.app:
  + PlugIns/RegramNotifierIntents.appex/   the Intents extension Shortcuts talks to
  + Intents.intentdefinition               declares the "Post Regram Notification" action
  + RegramNotifier.dylib                   app-side helper (permission prompt, tap handling, log)
  + StoryGroups.dylib                      only with --with-storygroups: the Story Groups add-on
  ~ <main executable>                      one LC_LOAD_WEAK_DYLIB appended per dylib
  ~ Info.plist                             NSUserActivityTypes += RegramPostNotificationIntent
  - PlugIns/<every other>.appex            dropped, so only ONE extension needs an App ID

Nothing is code signed here: SideStore signs everything when it installs the IPA.
The script stops with an error, and writes no output, as soon as the IPA does not
look the way it expects. Pure standard library; runs on Windows, WSL or macOS.
"""
import argparse
import io
import os
import plistlib
import struct
import sys
import zipfile

INTENT_CLASS = "RegramPostNotificationIntent"
DYLIB_NAME = "RegramNotifier.dylib"
DYLIB_LOAD_PATH = "@executable_path/" + DYLIB_NAME
STORYGROUPS_NAME = "StoryGroups.dylib"
APPEX_NAME = "RegramNotifierIntents"
APPEX_PRINCIPAL_CLASS = "RGNIntentExtension"
REGRAM_LOAD_PATH = "@executable_path/Regram.dylib"
ANCHOR_DYLIB = "Regram.dylib"     # the host tweak's own dylib: its presence says "this is the expected IPA"
EXTRA_INFO = {}                   # further Info.plist keys a wrapper script may set

MH_MAGIC_64 = 0xFEEDFACF
CPU_TYPE_ARM64 = 0x0100000C
MH_EXECUTE, MH_DYLIB = 2, 6
LC_SEGMENT_64 = 0x19
LC_LOAD_DYLIB = 0xC
LC_ID_DYLIB = 0xD
LC_LOAD_WEAK_DYLIB = 0x80000018
LC_REEXPORT_DYLIB = 0x8000001F
LC_LAZY_LOAD_DYLIB = 0x20
LC_LOAD_UPWARD_DYLIB = 0x80000023
LC_ENCRYPTION_INFO_64 = 0x2C
LC_MAIN = 0x80000028
DYLIB_CMDS = {LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, LC_REEXPORT_DYLIB, LC_LAZY_LOAD_DYLIB, LC_LOAD_UPWARD_DYLIB}
HEADER_PROBE = 1 << 20   # load commands + padding always sit well inside the first MiB


class PatchError(Exception):
    pass


def fail(msg):
    raise PatchError(msg)


# ----------------------------------------------------------------------------- Mach-O

class MachO:
    """Just enough of a thin 64-bit Mach-O header to list and append load commands."""

    def __init__(self, head, what):
        self.what = what
        if len(head) < 32:
            fail(f"{what}: too small to be a Mach-O file")
        magic, cputype, _sub, filetype, ncmds, sizeofcmds, _flags, _res = struct.unpack_from("<IIIIIIII", head, 0)
        if magic == 0xCAFEBABE or magic == 0xBEBAFECA:
            fail(f"{what}: fat (multi-architecture) binary; this script only handles thin arm64")
        if magic != MH_MAGIC_64:
            fail(f"{what}: not a 64-bit Mach-O file (magic {magic:#x})")
        if cputype != CPU_TYPE_ARM64:
            fail(f"{what}: not arm64 (cputype {cputype:#x})")
        if 32 + sizeofcmds > len(head):
            fail(f"{what}: load commands ({sizeofcmds} bytes) do not fit in the first {len(head)} bytes read")
        self.filetype, self.ncmds, self.sizeofcmds = filetype, ncmds, sizeofcmds
        self.dylibs = []          # (cmd, name)
        self.id_dylib = None
        self.cryptid = None
        self.has_main = False
        self.first_data = None    # lowest file offset used by section contents
        off = 32
        for _ in range(ncmds):
            cmd, cmdsize = struct.unpack_from("<II", head, off)
            if cmdsize < 8 or off + cmdsize > 32 + sizeofcmds:
                fail(f"{what}: corrupt load command at offset {off}")
            if cmd in DYLIB_CMDS or cmd == LC_ID_DYLIB:
                (name_off,) = struct.unpack_from("<I", head, off + 8)
                raw = head[off + name_off:off + cmdsize]
                name = raw.split(b"\0", 1)[0].decode("utf-8", "replace")
                if cmd == LC_ID_DYLIB:
                    self.id_dylib = name
                else:
                    self.dylibs.append((cmd, name))
            elif cmd == LC_ENCRYPTION_INFO_64:
                (self.cryptid,) = struct.unpack_from("<I", head, off + 16)
            elif cmd == LC_MAIN:
                self.has_main = True
            elif cmd == LC_SEGMENT_64:
                (nsects,) = struct.unpack_from("<I", head, off + 64)
                for i in range(nsects):
                    s = off + 72 + i * 80
                    size, offset = struct.unpack_from("<QI", head, s + 40)
                    flags = struct.unpack_from("<I", head, s + 64)[0]
                    zerofill = (flags & 0xFF) in (0x1, 0xC, 0x12)   # S_ZEROFILL, S_GB_ZEROFILL, S_THREAD_LOCAL_ZEROFILL
                    if offset and size and not zerofill:
                        self.first_data = offset if self.first_data is None else min(self.first_data, offset)
            off += cmdsize
        self.cmds_end = 32 + sizeofcmds

    def dylib_names(self):
        return [n for _c, n in self.dylibs]

    def append_weak_dylib(self, head, path):
        """Return a new header (same length) with one LC_LOAD_WEAK_DYLIB appended.

        Appending keeps every existing dylib ordinal unchanged, so binds and
        chained fixups stay valid. Weak means: if iOS cannot load the dylib the
        app still launches, just without the helper.
        """
        name = path.encode() + b"\0"
        cmdsize = (24 + len(name) + 7) & ~7
        cmd = struct.pack("<IIIIII", LC_LOAD_WEAK_DYLIB, cmdsize, 24, 2, 0x00010000, 0x00010000)
        cmd += name.ljust(cmdsize - 24, b"\0")
        if self.first_data is None:
            fail(f"{self.what}: found no section data; cannot tell where the header padding ends")
        room = self.first_data - self.cmds_end
        if cmdsize > room:
            fail(f"{self.what}: only {room} bytes of header padding, need {cmdsize} for the new load command")
        pad = head[self.cmds_end:self.cmds_end + cmdsize]
        if pad.count(0) != len(pad):
            fail(f"{self.what}: the header padding after the load commands is not empty; refusing to overwrite it")
        out = bytearray(head)
        out[self.cmds_end:self.cmds_end + cmdsize] = cmd
        struct.pack_into("<II", out, 16, self.ncmds + 1, self.sizeofcmds + cmdsize)
        return bytes(out), room - cmdsize


# ----------------------------------------------------------------------------- pieces

def appex_info_plist(app_info):
    """Info.plist of the Intents extension, derived from the host app's Info.plist."""
    return {
        "CFBundleDevelopmentRegion": "en",
        "CFBundleDisplayName": "RegramNotifier",
        "CFBundleExecutable": APPEX_NAME,
        "CFBundleIdentifier": app_info["CFBundleIdentifier"] + "." + APPEX_NAME,
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleName": APPEX_NAME,
        "CFBundlePackageType": "XPC!",
        # iOS wants an extension's versions to match its app's.
        "CFBundleShortVersionString": app_info.get("CFBundleShortVersionString", "1.0"),
        "CFBundleVersion": app_info.get("CFBundleVersion", "1"),
        "CFBundleSupportedPlatforms": ["iPhoneOS"],
        "MinimumOSVersion": app_info.get("MinimumOSVersion", "16.0"),
        "UIDeviceFamily": app_info.get("UIDeviceFamily", [1]),
        "UIRequiredDeviceCapabilities": ["arm64"],
        "NSExtension": {
            "NSExtensionAttributes": {
                "IntentsRestrictedWhileLocked": [],     # must run while the phone is locked
                "IntentsSupported": [INTENT_CLASS],
            },
            "NSExtensionPointIdentifier": "com.apple.intents-service",
            "NSExtensionPrincipalClass": APPEX_PRINCIPAL_CLASS,
        },
    }


def check_intent_definition(data, path):
    try:
        d = plistlib.loads(data)
    except Exception as e:
        fail(f"{path}: not a valid property list ({e})")
    names = [i.get("INIntentName", "") + "Intent" for i in d.get("INIntents", [])]
    if INTENT_CLASS not in names:
        fail(f"{path}: does not define {INTENT_CLASS} (found {names})")


def read_file(path, what):
    if not os.path.isfile(path):
        fail(f"missing {what}: {path}\n       build it first: tools/wslbuild.sh ipa")
    with open(path, "rb") as f:
        return f.read()


def clone_info(src, name=None):
    zi = zipfile.ZipInfo(name or src.filename, src.date_time)
    zi.external_attr = src.external_attr
    zi.create_system = src.create_system
    zi.compress_type = zipfile.ZIP_STORED if src.is_dir() else zipfile.ZIP_DEFLATED
    return zi


def new_info(name, date_time, mode):
    zi = zipfile.ZipInfo(name, date_time)
    zi.create_system = 3                       # unix, so the mode bits are honoured
    zi.external_attr = (0o100000 | mode) << 16
    zi.compress_type = zipfile.ZIP_DEFLATED
    return zi


# ----------------------------------------------------------------------------- main

def patch(args):
    build, res = args.build, args.resources
    inject_dylib = not args.no_dylib

    # --- our own inputs ------------------------------------------------------
    intentdef = read_file(os.path.join(res, "Intents.intentdefinition"), "intent definition")
    check_intent_definition(intentdef, "Intents.intentdefinition")
    appex_bin = read_file(os.path.join(build, APPEX_NAME), "extension executable")
    m = MachO(appex_bin[:HEADER_PROBE], APPEX_NAME)
    if m.filetype != MH_EXECUTE or not m.has_main:
        fail(f"{APPEX_NAME}: not an executable with an entry point")
    for sym in (b"RGNIntentExtension", b"RegramPostNotificationIntent", b"handleRegramPostNotification:completion:"):
        if sym not in appex_bin:
            fail(f"{APPEX_NAME}: expected symbol {sym.decode()} is not in the binary")
    # Each add-on is its own dylib with its own weak load command, so one failing
    # to load cannot take the other (or the app) down with it.
    dylibs = []          # (file name, bytes), in load order
    wanted = ([DYLIB_NAME] if inject_dylib else []) + ([STORYGROUPS_NAME] if args.with_storygroups else [])
    for name in wanted:
        data = read_file(os.path.join(build, name), "dylib")
        m = MachO(data[:HEADER_PROBE], name)
        if m.filetype != MH_DYLIB:
            fail(f"{name}: not a dynamic library")
        if m.id_dylib != "@executable_path/" + name:
            fail(f"{name}: install name is {m.id_dylib!r}, expected '@executable_path/{name}'")
        bad = [n for n in m.dylib_names() if not n.startswith(("/usr/lib/", "/System/Library/"))]
        if bad:
            fail(f"{name}: links against {bad}, which does not exist on a stock iPhone (Substrate?)")
        if b"MSHookMessageEx" in data or b"MSHookFunction" in data:
            fail(f"{name}: still refers to Substrate (MSHook...); it would not load on a stock iPhone")
        dylibs.append((name, data))

    # --- the IPA ---------------------------------------------------------------
    if not os.path.isfile(args.input):
        fail(f"input IPA not found: {args.input}")
    if not args.check and os.path.exists(args.output) and os.path.samefile(args.input, args.output):
        fail("output must not be the input file")
    try:
        zin = zipfile.ZipFile(args.input)
    except zipfile.BadZipFile as e:
        fail(f"{args.input}: not a zip/IPA file ({e})")
    names = zin.namelist()
    apps = sorted({n.split("/")[1] for n in names if n.startswith("Payload/") and n.count("/") >= 2 and n.split("/")[1].endswith(".app")})
    if len(apps) != 1:
        fail(f"expected exactly one Payload/*.app in the IPA, found {apps or 'none'}")
    app = f"Payload/{apps[0]}/"
    nameset = set(names)
    if app + "Info.plist" not in nameset:
        fail(f"{app}Info.plist is missing")
    info_entry = zin.getinfo(app + "Info.plist")
    info_raw = zin.read(info_entry)
    info_fmt = plistlib.FMT_BINARY if info_raw.startswith(b"bplist00") else plistlib.FMT_XML
    try:
        info = plistlib.loads(info_raw)
    except Exception as e:
        fail(f"{app}Info.plist: cannot be parsed ({e})")
    for key in ("CFBundleExecutable", "CFBundleIdentifier"):
        if not isinstance(info.get(key), str) or not info[key]:
            fail(f"{app}Info.plist has no {key}")
    exe_name = app + info["CFBundleExecutable"]
    if exe_name not in nameset:
        fail(f"main executable {exe_name} is missing from the IPA")
    print(f"IPA        : {os.path.basename(args.input)}")
    print(f"app        : {apps[0]}  {info['CFBundleIdentifier']}  {info.get('CFBundleShortVersionString')} ({info.get('CFBundleVersion')}), min iOS {info.get('MinimumOSVersion')}")

    # already patched / collisions
    for n in (app + DYLIB_NAME, app + STORYGROUPS_NAME, app + "Intents.intentdefinition", f"{app}PlugIns/{APPEX_NAME}.appex/Info.plist"):
        if n in nameset:
            fail(f"{n} already exists in this IPA. It is already patched (use the original IPA), "
                 "or the app now ships its own file of that name and this script must be updated.")
    if "INIntentsSupported" in info:
        fail("the app's Info.plist now has INIntentsSupported (it handles SiriKit intents itself); "
             "check by hand how that interacts with the extension before patching")
    if app + ANCHOR_DYLIB not in nameset:
        fail(f"{app}{ANCHOR_DYLIB} not found: this does not look like the expected sideload IPA")

    # main executable header
    with zin.open(exe_name) as f:
        head = f.read(HEADER_PROBE)
    exe = MachO(head, exe_name)
    if exe.filetype != MH_EXECUTE:
        fail(f"{exe_name}: not an executable (filetype {exe.filetype})")
    if exe.cryptid not in (None, 0):
        fail(f"{exe_name}: still FairPlay-encrypted (cryptid {exe.cryptid}); a decrypted IPA is required")
    if REGRAM_LOAD_PATH not in exe.dylib_names():
        fail(f"{exe_name}: does not load {REGRAM_LOAD_PATH}; Regram's layout changed, check before patching")
    new_head, cur = head, exe
    load_paths = ["@executable_path/" + name for name, _ in dylibs]
    for path in load_paths:
        if path in exe.dylib_names():
            fail(f"{exe_name}: already loads {path}; use the original, unpatched IPA")
        new_head, room_left = cur.append_weak_dylib(new_head, path)
        cur = MachO(new_head, exe_name + " (patched)")
    if dylibs:
        if cur.dylib_names() != exe.dylib_names() + load_paths or cur.ncmds != exe.ncmds + len(dylibs):
            fail("internal error: patched header does not parse back as expected")
        print(f"executable : {info['CFBundleExecutable']}  {exe.ncmds} -> {cur.ncmds} load commands "
              f"(+ {', '.join(n for n, _ in dylibs)}), {room_left} bytes of header padding left")

    # Info.plist
    acts = list(info.get("NSUserActivityTypes", []))
    if INTENT_CLASS not in acts:
        acts.append(INTENT_CLASS)
    info["NSUserActivityTypes"] = acts
    info.update(EXTRA_INFO)
    new_info_raw = plistlib.dumps(info, fmt=info_fmt)
    appex_plist = plistlib.dumps(appex_info_plist(info), fmt=plistlib.FMT_BINARY)

    other_appex = sorted({n[len(app):].split("/")[1] for n in names if n.startswith(app + "PlugIns/") and n.count("/") >= 4}
                         | {n[len(app):].split("/")[1] for n in names if n.startswith(app + "Extensions/") and n.count("/") >= 4})
    drop_prefixes = ()
    if other_appex and not args.keep_other_extensions:
        drop_prefixes = tuple(f"{app}{d}/{x}/" for d in ("PlugIns", "Extensions") for x in other_appex)
        print(f"extensions : dropping {', '.join(other_appex)}")
    elif other_appex:
        print(f"extensions : keeping {', '.join(other_appex)} (each one costs an App ID on a free Apple ID)")

    if args.check:
        zin.close()
        print("check only : every precondition holds; nothing was written")
        return

    # --- write -----------------------------------------------------------------
    tmp = args.output + ".partial"
    os.makedirs(os.path.dirname(os.path.abspath(args.output)), exist_ok=True)
    total = sum(z.file_size for z in zin.infolist())
    done = 0
    last = -1
    try:
        with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED, compresslevel=args.level, allowZip64=True) as zout:
            for z in zin.infolist():
                if z.filename.startswith(drop_prefixes) if drop_prefixes else False:
                    continue
                zi = clone_info(z)
                if z.is_dir():
                    zout.writestr(zi, b"")
                    continue
                if z.filename == info_entry.filename:
                    zout.writestr(zi, new_info_raw)
                elif z.filename == exe_name:
                    with zin.open(z) as src, zout.open(zi, "w", force_zip64=True) as dst:
                        skipped = src.read(len(head))
                        if skipped != head:
                            fail("internal error: executable changed while reading")
                        dst.write(new_head)
                        while True:
                            chunk = src.read(1 << 22)
                            if not chunk:
                                break
                            dst.write(chunk)
                else:
                    with zin.open(z) as src, zout.open(zi, "w", force_zip64=z.file_size >= (1 << 31)) as dst:
                        while True:
                            chunk = src.read(1 << 22)
                            if not chunk:
                                break
                            dst.write(chunk)
                done += z.file_size
                pct = done * 100 // max(total, 1)
                if pct // 10 != last:
                    last = pct // 10
                    print(f"  repacking {pct:3d}%", flush=True)
            dt = info_entry.date_time
            if not any(n.startswith(app + "PlugIns/") for n in zout.namelist()):
                d = zipfile.ZipInfo(app + "PlugIns/", dt)
                d.create_system = 3
                d.external_attr = (0o40755 << 16) | 0x10
                zout.writestr(d, b"")
            d = zipfile.ZipInfo(f"{app}PlugIns/{APPEX_NAME}.appex/", dt)
            d.create_system = 3
            d.external_attr = (0o40755 << 16) | 0x10
            zout.writestr(d, b"")
            zout.writestr(new_info(f"{app}PlugIns/{APPEX_NAME}.appex/Info.plist", dt, 0o644), appex_plist)
            zout.writestr(new_info(f"{app}PlugIns/{APPEX_NAME}.appex/{APPEX_NAME}", dt, 0o755), appex_bin)
            zout.writestr(new_info(f"{app}PlugIns/{APPEX_NAME}.appex/Intents.intentdefinition", dt, 0o644), intentdef)
            zout.writestr(new_info(app + "Intents.intentdefinition", dt, 0o644), intentdef)
            for name, data in dylibs:
                zout.writestr(new_info(app + name, dt, 0o755), data)
        verify(tmp, args.input, app, exe_name, info, exe, dylibs, intentdef, appex_bin, drop_prefixes)
    except BaseException:
        if os.path.exists(tmp):
            os.remove(tmp)
        raise
    finally:
        zin.close()
    os.replace(tmp, args.output)
    print(f"OK         : {args.output}  ({os.path.getsize(args.output) / 1048576:.0f} MB)")
    print(f"next       : install it with SideStore and choose \"Keep App Extensions\" (see INSTRUCTIONS.md)")


def verify(path, original, app, exe_name, info, exe, dylibs, intentdef, appex_bin, dropped):
    """Re-open the finished IPA and check everything we rely on, from the file itself."""
    with zipfile.ZipFile(path) as z:
        bad = z.testzip()
        if bad:
            fail(f"verification: CRC error in {bad}")
        names = set(z.namelist())
        with z.open(exe_name) as f:
            m = MachO(f.read(HEADER_PROBE), exe_name)
        want = exe.dylib_names() + ["@executable_path/" + name for name, _ in dylibs]
        if m.dylib_names() != want:
            fail("verification: the executable's dylib list is not what was intended")
        with zipfile.ZipFile(original) as zo:
            if z.getinfo(exe_name).file_size != zo.getinfo(exe_name).file_size:
                fail("verification: executable size changed")
        i2 = plistlib.loads(z.read(app + "Info.plist"))
        if INTENT_CLASS not in i2.get("NSUserActivityTypes", []):
            fail("verification: NSUserActivityTypes was not updated")
        changed = {k for k in set(i2) | set(info) if i2.get(k) != info.get(k)}
        if changed:
            fail(f"verification: unexpected Info.plist differences: {sorted(changed)}")
        ex = plistlib.loads(z.read(f"{app}PlugIns/{APPEX_NAME}.appex/Info.plist"))
        if ex["CFBundleIdentifier"] != info["CFBundleIdentifier"] + "." + APPEX_NAME:
            fail("verification: extension bundle identifier is not prefixed by the app's")
        if ex["NSExtension"]["NSExtensionAttributes"]["IntentsSupported"] != [INTENT_CLASS]:
            fail("verification: extension does not declare the intent")
        if z.read(f"{app}PlugIns/{APPEX_NAME}.appex/{APPEX_NAME}") != appex_bin:
            fail("verification: extension executable differs")
        if z.read(app + "Intents.intentdefinition") != intentdef or \
           z.read(f"{app}PlugIns/{APPEX_NAME}.appex/Intents.intentdefinition") != intentdef:
            fail("verification: intent definition differs")
        for name, data in dylibs:
            if z.read(app + name) != data:
                fail(f"verification: {name} differs")
        if dropped and any(n.startswith(dropped) for n in names):
            fail("verification: an extension that should have been dropped is still present")
        left = sorted({n[len(app):].split("/")[1] for n in names if n.startswith(app + "PlugIns/") and n.count("/") >= 4})
    loads = ", ".join(name for name, _ in dylibs) or "none added"
    print(f"verified   : zip CRCs, weak load commands ({loads}), Info.plist, extension {ex['CFBundleIdentifier']}")
    print(f"extensions : {', '.join(left)} in the patched IPA")


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    root = os.path.dirname(here)
    ap = argparse.ArgumentParser(description="Patch RegramNotifier into a Regram sideload IPA.")
    ap.add_argument("input", nargs="?")
    ap.add_argument("output", nargs="?")
    ap.add_argument("--build", default=os.path.join(root, "build"), help="folder with RegramNotifier.dylib and RegramNotifierIntents")
    ap.add_argument("--resources", default=os.path.join(root, "resources"), help="folder with Intents.intentdefinition")
    ap.add_argument("--no-dylib", action="store_true", help="do not add RegramNotifier.dylib (extension only)")
    ap.add_argument("--with-storygroups", action="store_true", help="also add StoryGroups.dylib (the Story Groups add-on)")
    ap.add_argument("--check", action="store_true", help="run every check on the IPA and the built files, write nothing")
    ap.add_argument("--keep-other-extensions", action="store_true", help="do not drop the IPA's other app extensions")
    ap.add_argument("--level", type=int, default=6, help="zip compression level 1-9 (default 6)")
    ap.add_argument("--appex-info", nargs=3, metavar=("BUNDLE_ID", "SHORT_VERSION", "VERSION"),
                    help="only print the extension's Info.plist (XML) for a host app; used for the test app")
    args = ap.parse_args()
    if args.appex_info:
        host = {"CFBundleIdentifier": args.appex_info[0], "CFBundleShortVersionString": args.appex_info[1],
                "CFBundleVersion": args.appex_info[2], "MinimumOSVersion": "16.0"}
        sys.stdout.buffer.write(plistlib.dumps(appex_info_plist(host), fmt=plistlib.FMT_XML))
        return 0
    if not args.input or (not args.output and not args.check):
        ap.error("IN.ipa and OUT.ipa are required (or IN.ipa --check)")
    try:
        patch(args)
    except PatchError as e:
        print(f"\nERROR: {e}\nNo output was written.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
