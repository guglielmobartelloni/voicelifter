CC := xcrun clang
CFLAGS := -std=c11 -Wall -Wextra -Werror -O2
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
app: build/ProcessedMicrophone.app/Contents/MacOS/ProcessedMicrophone
build/VocalDynamics.o: Sources/VocalDynamics/VocalDynamics.c Sources/VocalDynamics/VocalDynamics.h
	mkdir -p build
	$(CC) $(CFLAGS) -arch arm64 -mmacosx-version-min=13.0 -c $< -o $@

build/ProcessedMicrophone.app/Contents/MacOS/ProcessedMicrophone: $(wildcard App/*.swift) App/VocalDynamics-Bridging.h App/Info.plist Makefile build/VocalDynamics.o
	mkdir -p build/ProcessedMicrophone.app/Contents/MacOS
	xcrun swiftc -target arm64-apple-macos13.0 -swift-version 5 -parse-as-library -O -import-objc-header App/VocalDynamics-Bridging.h App/*.swift build/VocalDynamics.o -o $@ -framework SwiftUI -framework AVFoundation -framework AudioToolbox -framework CoreAudio
	cp App/Info.plist build/ProcessedMicrophone.app/Contents/Info.plist
	codesign --force --deep --sign - build/ProcessedMicrophone.app

.PHONY: driver
driver: build/ProcessedMicrophone.driver/Contents/MacOS/ProcessedMicrophone
build/ProcessedMicrophone.driver/Contents/MacOS/ProcessedMicrophone: Driver/ProcessedDriver.c Driver/Info.plist Driver/APPLE-LICENSE.txt Sources/Loopback/Loopback.c Sources/Loopback/Loopback.h Makefile
	mkdir -p build/ProcessedMicrophone.driver/Contents/MacOS build/ProcessedMicrophone.driver/Contents/Resources
	$(CC) -std=c11 -O2 -arch arm64 -mmacosx-version-min=13.0 -fblocks -bundle -I Sources/Loopback Driver/ProcessedDriver.c Sources/Loopback/Loopback.c -framework CoreAudio -framework CoreFoundation -o $@
	cp Driver/Info.plist build/ProcessedMicrophone.driver/Contents/Info.plist
	cp Driver/APPLE-LICENSE.txt build/ProcessedMicrophone.driver/Contents/Resources/APPLE-LICENSE.txt
	codesign --force --sign - build/ProcessedMicrophone.driver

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
