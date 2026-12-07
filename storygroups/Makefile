# StoryGroups, sideload build: a plain dylib for the patched Regram IPA (stock iOS, no Substrate).
# Sources are a copy of the jailbreak tweak with three marked changes (search for STG_SIDELOAD
# and STGRuntimeHook). The jailbreak .deb is still built from the original project.
export ARCHS = arm64
export TARGET = iphone:clang:16.5:16.0
include $(THEOS)/makefiles/common.mk

LIBRARY_NAME = StoryGroups
StoryGroups_FILES = $(filter-out src/STGProbe.m,$(wildcard src/*.m))
StoryGroups_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-unused-function -DSTG_SIDELOAD=1
StoryGroups_FRAMEWORKS = UIKit Foundation CoreGraphics QuartzCore
StoryGroups_INSTALL_PATH = @executable_path

include $(THEOS_MAKE_PATH)/library.mk
