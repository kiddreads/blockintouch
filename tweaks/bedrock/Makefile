# Blockintouch Bedrock tweaks. No Theos: clang and the iOS SDK (Xcode).
#   make            arm64, iOS 15+, into build/ios
#   make catalyst   Mac Catalyst build of the same sources (compile check and smoke test)
#   make test       Catalyst build plus the smoke test (arm64 Mac)
PLATFORM ?= ios
BUILD := build/$(PLATFORM)

ifeq ($(PLATFORM),ios)
SDK = $(shell xcrun --sdk iphoneos --show-sdk-path)
CC := xcrun --sdk iphoneos clang
TARGET = -target arm64-apple-ios15.0 -isysroot $(SDK)
else
SDK = $(shell xcrun --sdk macosx --show-sdk-path)
CC := xcrun --sdk macosx clang
TARGET = -target arm64-apple-ios15.0-macabi -isysroot $(SDK) \
          -iframework $(SDK)/System/iOSSupport/System/Library/Frameworks -L$(SDK)/System/iOSSupport/usr/lib
endif

CFLAGS = -Os -DBT_VERSION=\"$(VERSION)\" -fvisibility=hidden -Wall -Wextra -Wno-unused-parameter
# headerpad: LiveContainer adds a load command and a signature when it imports a tweak
LDFLAGS := -dynamiclib -Wl,-headerpad,0x4000 -Wl,-dead_strip \
           -framework Foundation -framework UIKit -framework CoreGraphics -framework QuartzCore -framework AVFoundation -framework GameController -lz

# logged at launch, so a crash report says which release it came from
VERSION := bedrock-tweaks-6+$(shell git rev-parse --short HEAD 2>/dev/null)
COMMON := src/BTCommon.m src/Guard.m src/Entry.m
HEADERS := $(wildcard src/*.h)

# name : feature flag : sources
Hz120_SRC       := src/Hz120.m
Hz120_FLAG      := BT_HZ120
NoDim_SRC       := src/NoDim.m
NoDim_FLAG      := BT_NODIM
FullScreen_SRC  := src/FullScreen.m
FullScreen_FLAG := BT_FULLSCREEN
Input_SRC       := src/Input.m
Input_FLAG      := BT_INPUT
Audio_SRC       := src/Audio.m
Audio_FLAG      := BT_AUDIO
Thermal_SRC     := src/Thermal.m
Thermal_FLAG    := BT_THERMAL
ShareWorlds_SRC  := src/ShareWorlds.m src/BTZip.c
ShareWorlds_FLAG := BT_SHAREWORLDS
Performance_SRC  := src/Performance.m
Performance_FLAG := BT_PERFORMANCE
HUD_SRC         := src/HUD.m
HUD_FLAG        := BT_HUD
BatterySaver_SRC  := src/BatterySaver.m src/Performance.m
BatterySaver_FLAG := BT_BATTERYSAVER

PvP_SRC         := src/HUD.m
PvP_FLAG        := BT_PVP
TouchPlus_SRC   := src/TouchTuning.m src/Controls.m src/Touch.m
TouchPlus_FLAG  := BT_TOUCHPLUS
LowLatency_SRC  := src/TouchTuning.m
LowLatency_FLAG := BT_LOWLATENCY
AutoTap_SRC     := src/Controls.m src/Touch.m
AutoTap_FLAG    := BT_AUTOTAP

SINGLES := Hz120 NoDim FullScreen Input Audio Thermal ShareWorlds Performance HUD PvP TouchPlus AutoTap BatterySaver LowLatency
MinecraftEssentials_SRC  := $(sort $(foreach name,$(SINGLES),$($(name)_SRC)))
MinecraftEssentials_FLAG := BT_ALL
NAMES := MinecraftEssentials $(SINGLES)

.PHONY: all catalyst test clean
all: $(NAMES:%=$(BUILD)/%.dylib)

define dylib
$(BUILD)/$(1).dylib: $(COMMON) $($(1)_SRC) $(HEADERS) Makefile
	@mkdir -p $(BUILD)
	$$(CC) $$(TARGET) $(CFLAGS) -fobjc-arc -D$($(1)_FLAG) -DBT_SUFFIX=$(1) $(LDFLAGS) \
	    -install_name @rpath/$(1).dylib -o $$@ $(COMMON) $($(1)_SRC)
	codesign --force --sign - --timestamp=none $$@
endef
$(foreach name,$(NAMES),$(eval $(call dylib,$(name))))

catalyst:
	$(MAKE) PLATFORM=catalyst all

test:
	test/run.sh

clean:
	rm -rf build
