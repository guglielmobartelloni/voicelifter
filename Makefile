CC := xcrun clang
CFLAGS := -std=c11 -Wall -Wextra -Werror -O2
ICON_SOURCE := App/Resources/VoiceLifter.png
ICON := build/VoiceLifter.icns
.PHONY: test clean
test: build/loopback_test build/vocal_dynamics_test
	./build/loopback_test
	./build/vocal_dynamics_test
build/loopback_test: Sources/Loopback/Loopback.c Sources/Loopback/Loopback.h Tests/loopback_test.c
	mkdir -p build
	$(CC) $(CFLAGS) -I Sources/Loopback Sources/Loopback/Loopback.c Tests/loopback_test.c -o $@
clean:
	rm -rf build

.PHONY: app
app: build/VoiceLifter.app/Contents/MacOS/VoiceLifter
build/VocalDynamics.o: Sources/VocalDynamics/VocalDynamics.c Sources/VocalDynamics/VocalDynamics.h
	mkdir -p build
	$(CC) $(CFLAGS) -arch arm64 -mmacosx-version-min=13.0 -c $< -o $@

$(ICON): $(ICON_SOURCE) Makefile
	mkdir -p build/VoiceLifter.iconset
	for size in 16 32 128 256 512; do \
		sips -z $$size $$size $(ICON_SOURCE) --out build/VoiceLifter.iconset/icon_$${size}x$$size.png >/dev/null || exit 1; \
		double=$$((size * 2)); \
		sips -z $$double $$double $(ICON_SOURCE) --out build/VoiceLifter.iconset/icon_$${size}x$$size@2x.png >/dev/null || exit 1; \
	done
	iconutil -c icns build/VoiceLifter.iconset -o $@

build/VoiceLifter.app/Contents/MacOS/VoiceLifter: $(wildcard App/*.swift) App/VocalDynamics-Bridging.h App/Info.plist Makefile build/VocalDynamics.o $(ICON)
	mkdir -p build/VoiceLifter.app/Contents/MacOS build/VoiceLifter.app/Contents/Resources
	xcrun swiftc -target arm64-apple-macos13.0 -swift-version 5 -parse-as-library -O -import-objc-header App/VocalDynamics-Bridging.h App/*.swift build/VocalDynamics.o -o $@ -framework SwiftUI -framework AVFoundation -framework AudioToolbox -framework CoreAudio
	cp App/Info.plist build/VoiceLifter.app/Contents/Info.plist
	cp $(ICON) build/VoiceLifter.app/Contents/Resources/VoiceLifter.icns
	codesign --force --deep --sign - build/VoiceLifter.app

.PHONY: driver
driver: build/VoiceLifter.driver/Contents/MacOS/VoiceLifter
build/VoiceLifter.driver/Contents/MacOS/VoiceLifter: Driver/ProcessedDriver.c Driver/Info.plist Driver/APPLE-LICENSE.txt Sources/Loopback/Loopback.c Sources/Loopback/Loopback.h Makefile $(ICON)
	mkdir -p build/VoiceLifter.driver/Contents/MacOS build/VoiceLifter.driver/Contents/Resources
	$(CC) -std=c11 -O2 -arch arm64 -mmacosx-version-min=13.0 -fblocks -bundle -I Sources/Loopback Driver/ProcessedDriver.c Sources/Loopback/Loopback.c -framework CoreAudio -framework CoreFoundation -o $@
	cp Driver/Info.plist build/VoiceLifter.driver/Contents/Info.plist
	cp Driver/APPLE-LICENSE.txt build/VoiceLifter.driver/Contents/Resources/APPLE-LICENSE.txt
	cp $(ICON) build/VoiceLifter.driver/Contents/Resources/DeviceIcon.icns
	codesign --force --sign - build/VoiceLifter.driver

.PHONY: test-driver
test-driver: build/driver_test
	./build/driver_test
build/driver_test: Tests/driver_test.c Driver/ProcessedDriver.c Sources/Loopback/Loopback.c Sources/Loopback/Loopback.h
	mkdir -p build
	$(CC) -std=c11 -O2 -arch arm64 -fblocks -I Sources/Loopback Tests/driver_test.c Sources/Loopback/Loopback.c -framework CoreAudio -framework CoreFoundation -o $@

.PHONY: test-bundle
test-bundle: driver build/bundle_test
	./build/bundle_test
build/bundle_test: Tests/bundle_test.c
	mkdir -p build
	$(CC) -std=c11 -O2 -arch arm64 Tests/bundle_test.c -framework CoreAudio -framework CoreFoundation -o $@

.PHONY: probe
probe: build/hal_probe
	./build/hal_probe
build/hal_probe: Tests/hal_probe.c Makefile
	mkdir -p build
	$(CC) $(CFLAGS) -arch arm64 -mmacosx-version-min=13.0 Tests/hal_probe.c -framework CoreAudio -framework CoreFoundation -o $@

build/vocal_dynamics_test: Sources/VocalDynamics/VocalDynamics.c Sources/VocalDynamics/VocalDynamics.h Tests/VocalDynamics/test.c
	mkdir -p build
	$(CC) $(CFLAGS) -I Sources/VocalDynamics Sources/VocalDynamics/VocalDynamics.c Tests/VocalDynamics/test.c -o $@

.PHONY: test-vocal-offline
test-vocal-offline: build/vocal_offline_test
	./build/vocal_offline_test
build/vocal_offline_test: App/VocalDynamics.swift App/VocalDynamics-Bridging.h Tests/VocalDynamics/offline.swift build/VocalDynamics.o
	xcrun swiftc -target arm64-apple-macos13.0 -swift-version 5 -parse-as-library -import-objc-header App/VocalDynamics-Bridging.h App/VocalDynamics.swift Tests/VocalDynamics/offline.swift build/VocalDynamics.o -o $@ -framework AVFoundation -framework AudioToolbox
