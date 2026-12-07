# RegramNotifierIntents.appex: the Intents extension that handles the Shortcuts action.
# Only the executable is taken from this build; tools/patch_ipa.py (and tools/build.sh
# for the test app) assemble the .appex bundle around it.
export ARCHS = arm64
export TARGET = iphone:clang:16.5:16.0
RGN_FLAVOR ?= ipa
include $(THEOS)/makefiles/common.mk

APPEX_NAME = RegramNotifierIntents
RegramNotifierIntents_FILES = ../src/RGNCore.m ../src/RGNExtension.m
RegramNotifierIntents_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -DRGN_FLAVOR='"$(RGN_FLAVOR)"'
RegramNotifierIntents_FRAMEWORKS = Foundation Intents UserNotifications

include $(THEOS_MAKE_PATH)/appex.mk
