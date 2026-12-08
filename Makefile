# RegramNotifier, app side: a plain dylib loaded by the patched Regram IPA (stock iOS, no Substrate).
#   make FINALPACKAGE=1   -> .theos/obj/RegramNotifier.dylib
# The Intents extension is built from appex/, the Story Groups add-on from storygroups/.
# tools/build.sh builds all three; tools/patch_ipa.sh puts them into your own Regram IPA.
export ARCHS = arm64
export TARGET = iphone:clang:16.5:16.0

include $(THEOS)/makefiles/common.mk
LIBRARY_NAME = RegramNotifier
RegramNotifier_FILES = src/RGNCore.m src/RGNApp.m src/RGNRouting.m src/RGNUnread.m src/RGNForward.m src/RGNInApp.m src/RGNAccounts.m
RegramNotifier_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -DRGN_FLAVOR='"ipa"'
RegramNotifier_FRAMEWORKS = UIKit Foundation Intents UserNotifications
RegramNotifier_INSTALL_PATH = @executable_path
include $(THEOS_MAKE_PATH)/library.mk
