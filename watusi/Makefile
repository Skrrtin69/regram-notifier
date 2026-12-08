# WatusiNotifier, app side: watusi/.theos/obj/WatusiNotifier.dylib for the sideloaded Watusi IPA.
# Shares ../src/RGNCore.m (posting, log, identity) with Regram Notifier; the Intents extension
# is the same binary as Regram Notifier's.
#   make                -> release build
#   make WAN_TEST=1     -> also the test hooks (test_post.txt / test_route.txt), for the test phone
export ARCHS = arm64
export TARGET = iphone:clang:16.5:16.0
include $(THEOS)/makefiles/common.mk
LIBRARY_NAME = WatusiNotifier
WatusiNotifier_FILES = ../src/RGNCore.m src/WANApp.m
WatusiNotifier_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -I../src -DRGN_FLAVOR='"watusi"'
ifeq ($(WAN_TEST),1)
WatusiNotifier_CFLAGS += -DWAN_TEST_HOOKS=1
endif
WatusiNotifier_FRAMEWORKS = UIKit Foundation Intents UserNotifications CoreData
WatusiNotifier_INSTALL_PATH = @executable_path
include $(THEOS_MAKE_PATH)/library.mk
