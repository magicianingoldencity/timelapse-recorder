#!/bin/bash
# Build a universal (Apple Silicon + Intel) TimelapseRecorder.app and zip it for a
# GitHub release: build/TimelapseRecorder-<version>-macOS-universal.zip
set -euo pipefail
cd "$(dirname "$0")"

ARCHS="arm64 x86_64" ./install.sh --build

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)
ZIP="build/TimelapseRecorder-$VERSION-macOS-universal.zip"
# ditto keeps the bundle's symlinks, permissions and code signature intact.
ditto -c -k --sequesterRsrc --keepParent build/TimelapseRecorder.app "$ZIP"

codesign --verify --strict build/TimelapseRecorder.app
echo "architectures: $(lipo -archs build/TimelapseRecorder.app/Contents/MacOS/TimelapseRecorder)"
echo "release zip:   $ZIP"
echo "sha256:        $(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
