BIN := pi-overlay-native
LEGACY_BIN := pi-oui pi-overlay tty_overlay_native
SWIFT := pi_overlay_native.swift
SWIFTC ?= swiftc
CODESIGN ?= codesign

# Must match LSMinimumSystemVersion in Info.plist. Building for the host alone
# would silently pick the SDK's default, so the target is spelled out.
DEPLOYMENT_TARGET ?= 13.0
HOST_ARCH := $(shell uname -m)

SWIFT_FRAMEWORKS := -framework Speech -framework AVFoundation -framework UserNotifications
PLIST_LINK := -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist

# Feature flag: the distributed builds compile the Lark/IM profile features out
# (-D IM_DISABLED). `make IM=1 universal` keeps them in a release build; the dev
# `make` target always has them. `PI_OVERLAY_IM=0` disables them at runtime.
IM ?= 0
IM_DEFINE := $(if $(filter 1,$(IM)),,-D IM_DISABLED)

UNIVERSAL_DIR := build/universal
VERSION ?= $(shell git describe --tags --always --dirty 2>/dev/null || echo dev)
DIST_NAME := $(BIN)-$(VERSION)-macos-universal
DIST_STAGE := build/dist/$(DIST_NAME)

NOTIFIER := PiOverlayNotifier.app
NOTIFIER_DIR := build/$(NOTIFIER)
APP := PiOverlay.app
APP_BUNDLE := build/$(APP)
# CFBundleShortVersionString wants numbers: turn "v1.0.0-3-gabc-dirty" into
# "1.0.0". Release builds pass a plain VERSION, dev builds come from git describe.
BUNDLE_VERSION ?= $(shell printf '%s' '$(VERSION)' | sed -E 's/^v//; s/-.*//')
PLISTBUDDY := /usr/libexec/PlistBuddy
LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

# The app lives in Applications; the pi extension is the only thing that goes
# into pi's extension directory.
APPS_DIR ?= $(shell if [ -w /Applications ]; then echo /Applications; else echo $(HOME)/Applications; fi)

.PHONY: all clean run notifier install-notifier app install-app install-extension universal stage package dist

all: $(BIN)

$(BIN): $(SWIFT) Info.plist
	$(SWIFTC) -O -target $(HOST_ARCH)-apple-macos$(DEPLOYMENT_TARGET) -o $@ $< \
		$(SWIFT_FRAMEWORKS) $(PLIST_LINK)
	$(CODESIGN) --force --sign - $@

# Notification helper. It has to be a real .app bundle in a stable location,
# because macOS refuses UserNotifications for processes the pi extension spawns
# directly (see notifier.swift).
notifier: $(NOTIFIER_DIR)

$(NOTIFIER_DIR): notifier.swift NotifierInfo.plist
	mkdir -p $@/Contents/MacOS
	cp NotifierInfo.plist $@/Contents/Info.plist
	$(SWIFTC) -O -o $@/Contents/MacOS/PiOverlayNotifier notifier.swift \
		-framework AppKit -framework UserNotifications
	$(CODESIGN) --force --deep --sign - $@

install-notifier: $(NOTIFIER_DIR)
	mkdir -p "$(HOME)/Applications"
	rm -rf "$(HOME)/Applications/$(NOTIFIER)"
	cp -R $(NOTIFIER_DIR) "$(HOME)/Applications/"
	$(LSREGISTER) -f "$(HOME)/Applications/$(NOTIFIER)"
	@echo "installed $(HOME)/Applications/$(NOTIFIER)"

# Build the app bundle from a binary; $(1) is the executable.
# The extension, the markdown renderer and the notifier helper travel inside
# Contents/Resources so one app is the whole install.
define build_app_bundle
	rm -rf "$(APP_BUNDLE)"
	mkdir -p "$(APP_BUNDLE)/Contents/MacOS" "$(APP_BUNDLE)/Contents/Resources"
	cp Info.plist "$(APP_BUNDLE)/Contents/Info.plist"
	$(PLISTBUDDY) -c "Set :CFBundleShortVersionString $(BUNDLE_VERSION)" "$(APP_BUNDLE)/Contents/Info.plist" >/dev/null
	$(PLISTBUDDY) -c "Set :CFBundleVersion $(BUNDLE_VERSION)" "$(APP_BUNDLE)/Contents/Info.plist" >/dev/null
	cp "$(1)" "$(APP_BUNDLE)/Contents/MacOS/$(BIN)"
	cp markdown-it.min.js extension.ts "$(APP_BUNDLE)/Contents/Resources/"
	cp -R "$(NOTIFIER_DIR)" "$(APP_BUNDLE)/Contents/Resources/"
	$(CODESIGN) --force --deep --sign - "$(APP_BUNDLE)"
endef

app: $(BIN) notifier
	$(call build_app_bundle,$(CURDIR)/$(BIN))

install-app: app
	mkdir -p "$(APPS_DIR)"
	rm -rf "$(APPS_DIR)/$(APP)"
	cp -R "$(APP_BUNDLE)" "$(APPS_DIR)/"
	xattr -dr com.apple.quarantine "$(APPS_DIR)/$(APP)" 2>/dev/null || true
	$(LSREGISTER) -f "$(APPS_DIR)/$(APP)" >/dev/null 2>&1 || true
	@echo "app installed in $(APPS_DIR)/$(APP)"

clean:
	rm -f $(BIN) $(LEGACY_BIN)
	rm -rf build/$(NOTIFIER) build/$(APP) $(UNIVERSAL_DIR) build/dist build/*.tar.gz build/SHA256SUMS

# Only the pi extension is installed here: index.ts points at this checkout so
# extension changes are picked up by /reload. The app comes from
# `make install-app` (or the release installer) and is resolved from
# Applications by extension.ts.
ext_install_dir := $(HOME)/.pi/agent/extensions/tty-overlay

install-extension:
	mkdir -p "$(ext_install_dir)"
	ln -sf "$(CURDIR)/extension.ts" "$(ext_install_dir)/index.ts"
	# Drop the binary/renderer symlinks the old target created; only the
	# extension belongs in pi now. Real files from a release install are left
	# alone so this cannot delete a working install.
	for f in $(BIN) markdown-it.min.js; do \
		if [ -L "$(ext_install_dir)/$$f" ]; then rm -f "$(ext_install_dir)/$$f"; fi; \
	done
	rm -f $(addprefix $(ext_install_dir)/,$(LEGACY_BIN))
	@if [ ! -d "$(APPS_DIR)/$(APP)" ] && [ ! -d "$(HOME)/Applications/$(APP)" ]; then \
		echo "note: $(APP) not found; install it with 'make install-app' (or the release installer)"; \
	fi
	@echo "extension installed in $(ext_install_dir) (symlinked to this checkout)"

run: $(BIN)
	./run_overlay.sh

# Universal binary for distribution. The runners are arm64 only, so the Intel
# slice is cross-compiled; both use the same deployment target as Info.plist.
universal:
	@mkdir -p $(UNIVERSAL_DIR)
	$(SWIFTC) -O $(IM_DEFINE) -target arm64-apple-macos$(DEPLOYMENT_TARGET) -o $(UNIVERSAL_DIR)/$(BIN).arm64 $(SWIFT) \
		$(SWIFT_FRAMEWORKS) $(PLIST_LINK)
	$(SWIFTC) -O $(IM_DEFINE) -target x86_64-apple-macos$(DEPLOYMENT_TARGET) -o $(UNIVERSAL_DIR)/$(BIN).x86_64 $(SWIFT) \
		$(SWIFT_FRAMEWORKS) $(PLIST_LINK)
	lipo -create $(UNIVERSAL_DIR)/$(BIN).arm64 $(UNIVERSAL_DIR)/$(BIN).x86_64 -output $(UNIVERSAL_DIR)/$(BIN)
	rm -f $(UNIVERSAL_DIR)/$(BIN).arm64 $(UNIVERSAL_DIR)/$(BIN).x86_64
	$(CODESIGN) --force --sign - $(UNIVERSAL_DIR)/$(BIN)
	@file $(UNIVERSAL_DIR)/$(BIN)

# Everything a user needs, in the layout install.sh expects: the app bundle
# (which carries the extension, renderer and notifier) plus the installer and
# docs. Split from `package` so CI can sign/notarize before taring.
stage: universal notifier
	$(call build_app_bundle,$(CURDIR)/$(UNIVERSAL_DIR)/$(BIN))
	rm -rf build/dist
	mkdir -p "$(DIST_STAGE)"
	cp -R "$(APP_BUNDLE)" "$(DIST_STAGE)/"
	cp install.sh LICENSE THIRD-PARTY.md README.md "$(DIST_STAGE)/"
	@echo "staged $(DIST_STAGE)"

package:
	cd build/dist && tar czf "../$(DIST_NAME).tar.gz" "$(DIST_NAME)"
	# Write the checksum with the bare asset name: this is what `shasum -a 256
	# -c` and the install.sh download path expect in release assets.
	cd build && shasum -a 256 "$(DIST_NAME).tar.gz" > SHA256SUMS
	@cat build/SHA256SUMS

dist: stage package
