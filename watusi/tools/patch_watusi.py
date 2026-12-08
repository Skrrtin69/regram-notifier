#!/usr/bin/env python3
"""Patch WatusiNotifier into a Watusi sideload IPA (the tools/patch_ipa.py steps, Watusi's names).

    python -I watusi/tools/patch_watusi.py IN.ipa OUT.ipa [--files-access]       (or IN.ipa --check)

Adds PlugIns/RegramNotifierIntents.appex, Intents.intentdefinition and WatusiNotifier.dylib, and
one weak load command for the dylib. The original IPA is only read.
"""
import os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import patch_ipa as p

p.DYLIB_NAME = "WatusiNotifier.dylib"
p.DYLIB_LOAD_PATH = "@executable_path/" + p.DYLIB_NAME
p.ANCHOR_DYLIB = "Watusi.dylib"
p.REGRAM_LOAD_PATH = "@executable_path/Watusi.dylib"
# --files-access: make the app's Documents folder show up in the Files app ("On My iPhone"), which
# is where the add-on's log.txt is written. WhatsApp does not offer that folder by itself.
if "--files-access" in sys.argv:
    sys.argv.remove("--files-access")
    p.EXTRA_INFO = {"UIFileSharingEnabled": True, "LSSupportsOpeningDocumentsInPlace": True}
if "--build" not in sys.argv:
    sys.argv += ["--build", os.path.join(ROOT, "watusi", "build")]
if "--resources" not in sys.argv:
    sys.argv += ["--resources", os.path.join(ROOT, "resources")]
p.main()
