#!/bin/zsh
# Build without registering a device, contacting a development team, or publishing.
set -eu
cd "$(dirname "$0")"/..
if ! xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
  print -u2 'Full Xcode with an iOS SDK is required. Set DEVELOPER_DIR to the Xcode Contents/Developer directory.'
  exit 2
fi
scratch=$(mktemp -d -t FolioBuild)
trap 'rm -rf -- "$scratch"' EXIT
common=(-project Folio.xcodeproj -scheme Folio -derivedDataPath "$scratch/DerivedData")
xcodebuild "${common[@]}" -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
for extension in FolioWidget SaveToFolio; do
  test -d "$scratch/DerivedData/Build/Products/Release-iphoneos/Folio.app/PlugIns/$extension.appex"
done
if [[ -n "${FOLIO_SIMULATOR_UDID:-}" ]]; then
  xcodebuild "${common[@]}" -configuration Debug -destination "platform=iOS Simulator,id=$FOLIO_SIMULATOR_UDID" test
else
  print 'Device build verified without signing. Supply FOLIO_SIMULATOR_UDID to also run the UI test.'
fi
