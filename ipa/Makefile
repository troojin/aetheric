TARGET := iphone:clang:latest:14.0
ARCHS = arm64
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = ModMenu

ModMenu_FILES = src/Tweak.mm src/hooks/Hooks.mm src/fs/VirtualFS.mm src/runtime/network/Networking.mm src/runtime/env/API.mm src/runtime/env/Lib.mm src/runtime/env/Roblox.mm src/runtime/bridge/ScriptBridge.mm src/menu/Menu.mm src/ui/MenuView.mm
ModMenu_FRAMEWORKS = UIKit Foundation CoreGraphics QuartzCore Security UniformTypeIdentifiers AVFoundation
ModMenu_CFLAGS = -fobjc-arc -Isrc

include $(THEOS_MAKE_PATH)/tweak.mk
