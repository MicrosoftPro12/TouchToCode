# TouchToCode
#   make            universal (arm64 + x86_64) release build -> build/TouchToCode.app
#   make test       unit tests
#   make run        build and open the app
#   make collectors copy collectors/ttc to ~/.touchtocode/bin/ttc

SWIFT_FLAGS = -c release --arch arm64 --arch x86_64

.PHONY: all app test run collectors clean

all: app

app:
	swift build $(SWIFT_FLAGS)
	rm -rf build/TouchToCode.app
	mkdir -p build/TouchToCode.app/Contents/MacOS
	cp packaging/Info.plist build/TouchToCode.app/Contents/
	mkdir -p build/TouchToCode.app/Contents/Resources
	install -m 755 collectors/ttc build/TouchToCode.app/Contents/Resources/ttc
	cp "$$(swift build $(SWIFT_FLAGS) --show-bin-path)/TouchToCode" build/TouchToCode.app/Contents/MacOS/
	codesign --force --sign - build/TouchToCode.app >/dev/null 2>&1 || true
	@echo "Built build/TouchToCode.app"

test:
	swift test

run: app
	open build/TouchToCode.app

collectors:
	mkdir -p $(HOME)/.touchtocode/bin
	install -m 755 collectors/ttc $(HOME)/.touchtocode/bin/ttc
	@echo "Installed ~/.touchtocode/bin/ttc"

clean:
	rm -rf .build build
