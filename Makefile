# TouchToCode
#   make            universal (arm64 + x86_64) release build -> build/TouchToCode.app
#   make app VERSION=0.2.0   same, with that version (default: the latest v* git tag, else Info.plist)
#   make zip        build/TouchToCode-<version>.zip (+ .sha256) for releases
#   make test       unit tests
#   make run        build and open the app
#   make collectors copy collectors/ttc to ~/.touchtocode/bin/ttc

SWIFT_FLAGS = -c release --arch arm64 --arch x86_64
TAG_VERSION := $(shell git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null | sed 's/^v//')
VERSION ?= $(or $(TAG_VERSION),$(shell /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" packaging/Info.plist))
# Build number: commits so far (1 in shallow CI checkouts).
BUILD ?= $(or $(shell git rev-list --count HEAD 2>/dev/null),1)

.PHONY: all app zip test run collectors clean

all: app

app:
	swift build $(SWIFT_FLAGS)
	rm -rf build/TouchToCode.app
	mkdir -p build/TouchToCode.app/Contents/MacOS
	cp packaging/Info.plist build/TouchToCode.app/Contents/
	/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $(VERSION)" build/TouchToCode.app/Contents/Info.plist
	/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(BUILD)" build/TouchToCode.app/Contents/Info.plist
	mkdir -p build/TouchToCode.app/Contents/Resources
	sed 's/^TTC_VERSION=".*"/TTC_VERSION="$(VERSION)"/' collectors/ttc > build/TouchToCode.app/Contents/Resources/ttc
	chmod 755 build/TouchToCode.app/Contents/Resources/ttc
	cp -R packaging/Localization/*.lproj build/TouchToCode.app/Contents/Resources/
	cp "$$(swift build $(SWIFT_FLAGS) --show-bin-path)/TouchToCode" build/TouchToCode.app/Contents/MacOS/
	codesign --force --sign - build/TouchToCode.app >/dev/null 2>&1 || true
	@echo "Built build/TouchToCode.app ($(VERSION), build $(BUILD))"

zip: app
	cd build && rm -f TouchToCode-$(VERSION).zip TouchToCode-$(VERSION).zip.sha256
	cd build && ditto -c -k --keepParent TouchToCode.app TouchToCode-$(VERSION).zip
	cd build && shasum -a 256 TouchToCode-$(VERSION).zip > TouchToCode-$(VERSION).zip.sha256
	@cat build/TouchToCode-$(VERSION).zip.sha256

test:
	swift test

run: app
	open build/TouchToCode.app

collectors:
	mkdir -p $(HOME)/.touchtocode/bin
	sed 's/^TTC_VERSION=".*"/TTC_VERSION="$(VERSION)"/' collectors/ttc > $(HOME)/.touchtocode/bin/ttc
	chmod 755 $(HOME)/.touchtocode/bin/ttc
	@echo "Installed ~/.touchtocode/bin/ttc"

clean:
	rm -rf .build build
