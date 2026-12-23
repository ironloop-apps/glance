#!/usr/bin/env bash
# Build an unsigned Release IPA; the install service signs it.
set -euo pipefail
N=${1:-1}
xcodebuild build -project HomelabGlance.xcodeproj -scheme HomelabGlance -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath build/dd-ipa \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  CURRENT_PROJECT_VERSION="$N" | tail -n 30
mkdir -p build/ipa/Payload
cp -R build/dd-ipa/Build/Products/Release-iphoneos/HomelabGlance.app build/ipa/Payload/
(cd build/ipa && zip -qry ../Glance.ipa Payload)
ls -la build/Glance.ipa
