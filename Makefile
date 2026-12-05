TARGET := iphone:clang:latest:15.0
ARCHS = arm64
Tint18Root_FRAMEWORKS = UIKit Preferences
THEOS_PACKAGE_SCHEME = rootless
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = Tint18
Tint18_FILES = Tweak.x
Tint18_FRAMEWORKS = UIKit QuartzCore CoreGraphics
Tint18_CFLAGS = -fobjc-arc

include $(THEOS_MAKE_PATH)/tweak.mk
SUBPROJECTS += tint18prefs
include $(THEOS_MAKE_PATH)/aggregate.mk

