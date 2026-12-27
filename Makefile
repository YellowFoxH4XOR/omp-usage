APP := .build/OMP Usage.app
DEST := $(HOME)/Applications/OMP Usage.app
ICONSET := .build/AppIcon.iconset
ARCHS := --arch arm64 --arch x86_64
export SDKROOT := $(shell xcrun --sdk macosx --show-sdk-path)

.PHONY: build install run dmg
build: .build/AppIcon.icns
	xcrun swift build -c release $(ARCHS)
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	cp Info.plist "$(APP)/Contents/Info.plist"
	cp .build/AppIcon.icns Assets/ProviderIcons-LICENSE.txt "$(APP)/Contents/Resources/"
	cp "$$(xcrun swift build -c release $(ARCHS) --show-bin-path)/OMPUsage" "$(APP)/Contents/MacOS/OMPUsage"
	xcrun strip -S -x "$(APP)/Contents/MacOS/OMPUsage"
	bash Widget/build.sh "$(APP)"

Assets/AppIcon.png: Assets/Icon.swift
	xcrun swift $< $@

.build/AppIcon.icns: Assets/AppIcon.png
	mkdir -p $(ICONSET)
	@set -e; for size in 16 32 128 256 512; do \
		sips -z $$size $$size $< --out $(ICONSET)/icon_$${size}x$${size}.png >/dev/null; \
		double=$$((size * 2)); \
		sips -z $$double $$double $< --out $(ICONSET)/icon_$${size}x$${size}@2x.png >/dev/null; \
	done
	iconutil -c icns $(ICONSET) -o $@

install: build
	mkdir -p "$(HOME)/Applications"
	ditto "$(APP)" "$(DEST)"

run: install
	open "$(DEST)"

dmg: build
	mkdir -p .build/disk
	ditto "$(APP)" ".build/disk/OMP Usage.app"
	ln -sfn /Applications .build/disk/Applications
	hdiutil create -ov -volname "OMP Usage" -srcfolder .build/disk -format UDZO .build/OMP-Usage.dmg
