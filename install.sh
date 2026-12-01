#!/bin/bash
# Build TimelapseRecorder.app, install it to ~/Applications and launch it.
#   ./install.sh            build + install + launch
#   ./install.sh --build    build only (into ./build)
# ARCHS="arm64 x86_64" builds a universal binary (default: this Mac's architecture).
set -euo pipefail
cd "$(dirname "$0")"

NAME=TimelapseRecorder
BUNDLE_ID=com.local.TimelapseRecorder
APP="build/$NAME.app"
DEST="$HOME/Applications/$NAME.app"

rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
# Command Line Tools ships a stale usr/include/swift/module.modulemap (2023) next to
# bridging.modulemap; both define SwiftBridging and every SDK import fails. The fix
# would be `sudo rm` of the stale file; instead a VFS overlay hides it from the compiler.
STALE=/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap
FIX_FLAGS=()
if [[ -f "$STALE" && -f "${STALE%/*}/bridging.modulemap" ]]; then
    mkdir -p build/toolchain-fix
    : > build/toolchain-fix/empty.modulemap
    cat > build/toolchain-fix/overlay.yaml <<EOF
{"version": 0, "case-sensitive": "false", "roots": [
  {"type": "file", "name": "$STALE", "external-contents": "$PWD/build/toolchain-fix/empty.modulemap"}
]}
EOF
    FIX_FLAGS=(-vfsoverlay build/toolchain-fix/overlay.yaml -Xcc -ivfsoverlay -Xcc build/toolchain-fix/overlay.yaml)
fi

SLICES=()
for arch in ${ARCHS:-$(uname -m)}; do
    swiftc -O -swift-version 5 -target "$arch-apple-macos14.0" ${FIX_FLAGS[@]+"${FIX_FLAGS[@]}"} \
        -o "build/$NAME-$arch" Sources/*.swift
    SLICES+=("build/$NAME-$arch")
done
lipo -create "${SLICES[@]}" -output "$APP/Contents/MacOS/$NAME"
rm -f "${SLICES[@]}"
# Ad-hoc signature: every rebuild changes it, so macOS asks for Screen Recording again.
codesign --force --sign - --identifier "$BUNDLE_ID" "$APP"
echo "built $APP"

[[ "${1:-}" == "--build" ]] && exit 0

# Quit a running copy (it finishes and saves any recording in progress first).
if pgrep -x "$NAME" >/dev/null; then
    osascript -e "tell application id \"$BUNDLE_ID\" to quit" || true
    for _ in $(seq 1 120); do pgrep -x "$NAME" >/dev/null || break; sleep 0.5; done
fi

mkdir -p "$HOME/Applications"
rm -rf "$DEST"
cp -R "$APP" "$DEST"
# The new ad-hoc signature no longer matches the old Screen Recording grant. Drop the stale
# entry so macOS shows a clean permission prompt on the first click.
if tccutil reset ScreenCapture "$BUNDLE_ID" >/dev/null 2>&1; then
    defaults delete "$BUNDLE_ID" askedScreenPermission >/dev/null 2>&1 || true
fi
open "$DEST"
echo "installed and launched $DEST"
