ARCHS = arm64 arm64e
TARGET = iphone:clang:16.5:16.0
THEOS_PACKAGE_SCHEME = roothide
include $(THEOS)/makefiles/common.mk
TWEAK_NAME = SpotifyHomeCounts
SpotifyHomeCounts_FILES = Counts.xm
SpotifyHomeCounts_CFLAGS = -fobjc-arc
SpotifyHomeCounts_FRAMEWORKS = Foundation UIKit CarPlay
include $(THEOS_MAKE_PATH)/tweak.mk
