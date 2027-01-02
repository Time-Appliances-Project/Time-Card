#!/bin/sh
set -eu
cd "$(dirname "$0")"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
if ! command -v node >/dev/null || ! test -d node_modules/esbuild; then
    echo "error: Install Node.js, then run npm ci --ignore-scripts in DRV/TimeStick before building Studio."
    exit 1
fi
case "${PLATFORM_NAME:?Missing Apple build platform}" in
    iphoneos|iphonesimulator) node build.mjs --ios; source_dir=.build/ios/TimeStick ;;
    macosx) node build.mjs; source_dir=.build/TimeStick ;;
    *) echo "Unsupported Apple platform: $PLATFORM_NAME" >&2; exit 1 ;;
esac
mkdir -p "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/TimeStick"
cp -R "$source_dir/." "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/TimeStick/"
