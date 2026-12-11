SIM ?= iPad Pro 13-inch (M5)
DEST = platform=iOS Simulator,name=$(SIM)
DERIVED = build/DerivedData
APP = $(DERIVED)/Build/Products/Debug-iphonesimulator/Storyboarder.app

IPA_DERIVED = build/dd
IPA_DIR = build/ipa
DEVICE_APP = $(IPA_DERIVED)/Build/Products/Release-iphoneos/Storyboarder.app

.PHONY: gen build test-core run shots clean ipa-unsigned mac mac-run

MAC_DERIVED = build/DerivedData-mac
MAC_APP = $(MAC_DERIVED)/Build/Products/Debug/Storyboarder.app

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

# Release build for any iOS device, code signing off, zipped as
# build/ipa/Storyboarder-<version>-unsigned.ipa.
ipa-unsigned: gen
	xcodebuild -project Storyboarder.xcodeproj -scheme Storyboarder -configuration Release \
		-destination 'generic/platform=iOS' -derivedDataPath $(IPA_DERIVED) \
		CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" -quiet build
	@set -e; \
	VERSION=$$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' '$(DEVICE_APP)/Info.plist'); \
	IPA="Storyboarder-$$VERSION-unsigned.ipa"; \
	rm -rf '$(IPA_DIR)/Payload'; mkdir -p '$(IPA_DIR)/Payload'; \
	cp -R '$(DEVICE_APP)' '$(IPA_DIR)/Payload/'; \
	cd '$(IPA_DIR)' && rm -f "$$IPA" && zip -qry "$$IPA" Payload && rm -rf Payload; \
	echo "Built $(IPA_DIR)/$$IPA"

# Native macOS app (not Catalyst): same sources, AppKit-hosted chrome.
mac: gen
	xcodebuild -project Storyboarder.xcodeproj -scheme Storyboarder-macOS -destination 'platform=macOS' -derivedDataPath $(MAC_DERIVED) -quiet build

mac-run: mac
	open $(MAC_APP)

clean:
	rm -rf build Storyboarder.xcodeproj
