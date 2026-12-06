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

UNIVERSAL_DIR := build/universal
VERSION ?= $(shell git describe --tags --always --dirty 2>/dev/null || echo dev)
DIST_NAME := $(BIN)-$(VERSION)-macos-universal
DIST_STAGE := build/dist/$(DIST_NAME)

NOTIFIER := PiOverlayNotifier.app
NOTIFIER_DIR := build/$(NOTIFIER)
LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

.PHONY: all clean run notifier install-notifier install-extension universal stage package dist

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

clean:
	rm -f $(BIN) $(LEGACY_BIN)
	rm -rf build/$(NOTIFIER) $(UNIVERSAL_DIR) build/dist build/*.tar.gz build/SHA256SUMS

# Install the pi extension as symlinks into this checkout. A copied extension
# keeps running the binary from the day it was copied — which is how a tty
# overlay without compact mode ended up being spawned — so link instead.
ext_install_dir := $(HOME)/.pi/agent/extensions/tty-overlay

install-extension: $(BIN)
	mkdir -p "$(ext_install_dir)"
	ln -sf "$(CURDIR)/extension.ts" "$(ext_install_dir)/index.ts"
	ln -sf "$(CURDIR)/$(BIN)" "$(ext_install_dir)/$(BIN)"
	ln -sf "$(CURDIR)/markdown-it.min.js" "$(ext_install_dir)/markdown-it.min.js"
	rm -f "$(ext_install_dir)/tty_overlay_native" $(addprefix $(ext_install_dir)/,$(LEGACY_BIN))
	@echo "extension installed in $(ext_install_dir) (symlinked to this checkout)"

run: $(BIN)
	./run_overlay.sh

# Universal binary for distribution. The runners are arm64 only, so the Intel
# slice is cross-compiled; both use the same deployment target as Info.plist.
universal:
	@mkdir -p $(UNIVERSAL_DIR)
	$(SWIFTC) -O -target arm64-apple-macos$(DEPLOYMENT_TARGET) -o $(UNIVERSAL_DIR)/$(BIN).arm64 $(SWIFT) \
		$(SWIFT_FRAMEWORKS) $(PLIST_LINK)
	$(SWIFTC) -O -target x86_64-apple-macos$(DEPLOYMENT_TARGET) -o $(UNIVERSAL_DIR)/$(BIN).x86_64 $(SWIFT) \
		$(SWIFT_FRAMEWORKS) $(PLIST_LINK)
	lipo -create $(UNIVERSAL_DIR)/$(BIN).arm64 $(UNIVERSAL_DIR)/$(BIN).x86_64 -output $(UNIVERSAL_DIR)/$(BIN)
	rm -f $(UNIVERSAL_DIR)/$(BIN).arm64 $(UNIVERSAL_DIR)/$(BIN).x86_64
	$(CODESIGN) --force --sign - $(UNIVERSAL_DIR)/$(BIN)
	@file $(UNIVERSAL_DIR)/$(BIN)

# Everything a user needs, in the layout install.sh expects. Split from
# `package` so CI can sign/notarize the staged files before taring them.
stage: universal notifier
	rm -rf build/dist
	mkdir -p "$(DIST_STAGE)"
	cp $(UNIVERSAL_DIR)/$(BIN) markdown-it.min.js extension.ts install.sh \
		LICENSE THIRD-PARTY.md README.md "$(DIST_STAGE)/"
	cp -R $(NOTIFIER_DIR) "$(DIST_STAGE)/"
	@echo "staged $(DIST_STAGE)"

package:
	cd build/dist && tar czf "../$(DIST_NAME).tar.gz" "$(DIST_NAME)"
	# Write the checksum with the bare asset name: this is what `shasum -a 256
	# -c` and the install.sh download path expect in release assets.
	cd build && shasum -a 256 "$(DIST_NAME).tar.gz" > SHA256SUMS
	@cat build/SHA256SUMS

dist: stage package
