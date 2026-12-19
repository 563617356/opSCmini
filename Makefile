TARGET := iphone:clang:latest:14.0
ARCHS := arm64

include $(THEOS)/makefiles/common.mk

APPLICATION_NAME := AirCast

AirCast_FILES := $(wildcard src/*.m) \
                 $(wildcard renderers/*.m) \
                 $(wildcard lib/core/*.c) \
                 $(wildcard lib/core/playfair/*.c) \
                 $(wildcard lib/core/llhttp/*.c) \
                 lib/core/dns_sd/dns_sd.c

AirCast_FRAMEWORKS := UIKit Foundation CoreGraphics QuartzCore AVFoundation VideoToolbox CoreMedia CoreVideo AudioToolbox
AirCast_CFLAGS := -fobjc-arc -O3 -Wno-error -Wno-unused-variable -Wno-sometimes-uninitialized -Wno-unused-function \
                  -I$(THEOS_PROJECT_DIR)/include \
                  -I$(THEOS_PROJECT_DIR)/lib/core \
                  -I$(THEOS_PROJECT_DIR)/lib/core/playfair \
                  -I$(THEOS_PROJECT_DIR)/lib/core/llhttp \
                  -DEXTERNAL_DNS_SD -DSTANDALONE -DPLIST_210

# 模拟器编译时使用平台字段 patch 过的静态库（真机 iOS 库无法链接到 iOS-simulator）
ifeq ($(findstring simulator,$(THEOS_TARGET_NAME)),simulator)
AirCast_LDFLAGS := -L$(THEOS_PROJECT_DIR)/lib/prebuilt \
                   -lcrypto-sim -lplist-2.0-sim -lresolv -lz
else
AirCast_LDFLAGS := -L$(THEOS_PROJECT_DIR)/lib/prebuilt \
                   -lcrypto -lplist-2.0 -lresolv -lz
endif

AirCast_CODESIGN_FLAGS := -Sentitlements.plist

include $(THEOS_MAKE_PATH)/application.mk

ipa:: all
	@echo "Creating unsigned IPA..."
	@rm -rf Payload AirCast.ipa
	@mkdir -p Payload
	@if [ -d "$(THEOS_OBJ_DIR)/AirCast.app" ]; then \
		cp -r "$(THEOS_OBJ_DIR)/AirCast.app" Payload/; \
	elif [ -d "$(THEOS_OBJ_DIR)/debug/AirCast.app" ]; then \
		cp -r "$(THEOS_OBJ_DIR)/debug/AirCast.app" Payload/; \
	fi
	@zip -qry AirCast.ipa Payload
	@rm -rf Payload
	@echo "Successfully created AirCast.ipa!"
