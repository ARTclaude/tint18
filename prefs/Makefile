TARGET := iphone:clang:latest:15.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = Tint18Prefs
Tint18Prefs_FILES = Tint18PrefsController.m
Tint18Prefs_FRAMEWORKS = UIKit
Tint18Prefs_LDFLAGS = -Wl,-undefined,dynamic_lookup
Tint18Prefs_INSTALL_PATH = /Library/PreferenceBundles
Tint18Prefs_CFLAGS = -fobjc-arc -fno-modules -fno-autolink

include $(THEOS_MAKE_PATH)/bundle.mk
