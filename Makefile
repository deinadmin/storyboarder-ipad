SIM ?= iPad Pro 13-inch (M5)
DEST = platform=iOS Simulator,name=$(SIM)
DERIVED = build/DerivedData
APP = $(DERIVED)/Build/Products/Debug-iphonesimulator/Storyboarder.app

.PHONY: gen build test-core run shots clean

gen:
	xcodegen generate --quiet

build: gen
	xcodebuild -project Storyboarder.xcodeproj -scheme Storyboarder -destination '$(DEST)' -derivedDataPath $(DERIVED) -quiet build

test-core:
	cd Packages/StoryboarderCore && xcodebuild -scheme StoryboarderCore-Package -destination '$(DEST)' -derivedDataPath ../../$(DERIVED)-core -quiet test

run: build
	xcrun simctl boot '$(SIM)' 2>/dev/null || true
	xcrun simctl install '$(SIM)' $(APP)
	xcrun simctl launch '$(SIM)' com.storyboarder.ipad

clean:
	rm -rf build Storyboarder.xcodeproj
