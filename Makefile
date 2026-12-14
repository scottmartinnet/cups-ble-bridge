# CUPS BLE Bridge: see README.md.
#
#   make        the app, build/CUPS BLE Bridge.app
#   make dmg    the disk image to distribute, build/CUPS-BLE-Bridge-<version>.dmg
#   make run    build and open the app

VERSION = 0.1.0
ID = io.github.scottmartinnet.cups-ble-bridge
APP = build/CUPS BLE Bridge.app
DMG = build/CUPS-BLE-Bridge-$(VERSION).dmg
ARCHS = arm64 x86_64
MACOS = 13.0
SWIFTC = swiftc -O -swift-version 5

SHARED = $(wildcard Sources/Shared/*.swift)
APP_SOURCES = $(wildcard Sources/App/*.swift) $(SHARED)
BRIDGE_SOURCES = $(wildcard Sources/Bridge/*.swift) $(SHARED)

# make can't use paths with spaces as targets: build/app.stamp stands for the app.
app: build/app.stamp

# One binary for both kinds of Mac: built per architecture, then joined.
build/%/app: $(APP_SOURCES)
	mkdir -p $(@D)
	$(SWIFTC) -target $*-apple-macos$(MACOS) -parse-as-library -o $@ $(APP_SOURCES)

build/%/bridge: $(BRIDGE_SOURCES) Resources/Bridge-Info.plist
	mkdir -p $(@D)
	$(SWIFTC) -target $*-apple-macos$(MACOS) -o $@ $(BRIDGE_SOURCES) \
	  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Resources/Bridge-Info.plist

build/AppIcon.icns: tools/make-icon.swift
	rm -rf build/AppIcon.iconset && mkdir -p build/AppIcon.iconset
	swift tools/make-icon.swift build/AppIcon.iconset
	iconutil -c icns -o $@ build/AppIcon.iconset

build/app.stamp: $(ARCHS:%=build/%/app) $(ARCHS:%=build/%/bridge) Resources/App-Info.plist Resources/agent.plist build/AppIcon.icns
	rm -rf "$(APP)"
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources" "$(APP)/Contents/Library/LaunchAgents"
	lipo -create -output "$(APP)/Contents/MacOS/CUPS BLE Bridge" $(ARCHS:%=build/%/app)
	lipo -create -output "$(APP)/Contents/MacOS/cups-ble-bridge" $(ARCHS:%=build/%/bridge)
	cp Resources/agent.plist "$(APP)/Contents/Library/LaunchAgents/$(ID).agent.plist"
	cp build/AppIcon.icns "$(APP)/Contents/Resources/"
	sed 's/@VERSION@/$(VERSION)/' Resources/App-Info.plist > "$(APP)/Contents/Info.plist.tmp"
	# Unsigned release: signed ad hoc (no developer identity), inside out.
	codesign -s - -f --identifier $(ID).agent "$(APP)/Contents/MacOS/cups-ble-bridge"
	mv "$(APP)/Contents/Info.plist.tmp" "$(APP)/Contents/Info.plist"
	codesign -s - -f "$(APP)"
	touch $@

dmg: $(DMG)

$(DMG): build/app.stamp
	rm -rf build/dmg "$@" && mkdir -p build/dmg
	cp -R "$(APP)" build/dmg/
	ln -s /Applications build/dmg/Applications
	hdiutil create -volname "CUPS BLE Bridge" -srcfolder build/dmg -fs HFS+ -format UDZO -ov "$@"

run: app
	open "$(APP)"

clean:
	rm -rf build

.PHONY: app dmg run clean
