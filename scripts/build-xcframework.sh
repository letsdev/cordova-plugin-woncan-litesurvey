#!/bin/sh
# Wraps the vendor's LiteSurvey.framework in an XCFramework.
#
# Woncan ships the SDK as a plain framework with an iOS device slice only. Linking that into
# an iOS Simulator build fails, and an XCFramework without a simulator slice is rejected by
# Xcode as well ("no library for this platform was found"). So the XCFramework gets two slices:
#
#   ios-arm64                      the vendor framework, unchanged
#   ios-arm64_x86_64-simulator     an empty placeholder without headers or module map
#
# With the placeholder, `canImport(LiteSurvey)` is false in simulator builds and the plugin
# compiles as a stub; on devices nothing changes.
#
# Usage: scripts/build-xcframework.sh <path to the vendor's LiteSurvey.framework>
set -eu

VENDOR_FRAMEWORK=${1:?usage: $0 <path to LiteSurvey.framework>}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUTPUT="$ROOT/src/ios/LiteSurvey.xcframework"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# The vendor framework may live inside the XCFramework that is about to be replaced.
cp -R "$VENDOR_FRAMEWORK" "$WORK/device.framework.in"
mkdir -p "$WORK/device" "$WORK/simulator/LiteSurvey.framework"
mv "$WORK/device.framework.in" "$WORK/device/LiteSurvey.framework"

MIN_IOS=$(/usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "$WORK/device/LiteSurvey.framework/Info.plist")

echo 'int LiteSurveySimulatorPlaceholder = 0;' > "$WORK/placeholder.c"
xcrun --sdk iphonesimulator clang -dynamiclib -arch arm64 -arch x86_64 \
  -mios-simulator-version-min="$MIN_IOS" \
  -install_name @rpath/LiteSurvey.framework/LiteSurvey \
  -o "$WORK/simulator/LiteSurvey.framework/LiteSurvey" "$WORK/placeholder.c"

cp "$WORK/device/LiteSurvey.framework/Info.plist" "$WORK/simulator/LiteSurvey.framework/Info.plist"
/usr/libexec/PlistBuddy -c 'Delete :CFBundleSupportedPlatforms' "$WORK/simulator/LiteSurvey.framework/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c 'Add :CFBundleSupportedPlatforms array' \
  -c 'Add :CFBundleSupportedPlatforms:0 string iPhoneSimulator' "$WORK/simulator/LiteSurvey.framework/Info.plist"

rm -rf "$OUTPUT"
xcodebuild -create-xcframework \
  -framework "$WORK/device/LiteSurvey.framework" \
  -framework "$WORK/simulator/LiteSurvey.framework" \
  -output "$OUTPUT"
