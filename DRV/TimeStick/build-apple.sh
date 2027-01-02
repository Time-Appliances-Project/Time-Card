#!/bin/sh
set -eu
cd "$(dirname "$0")"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
if ! command -v node >/dev/null || ! test -d node_modules/esbuild; then
    echo "error: Install Node.js, then run npm ci --ignore-scripts in DRV/TimeStick before building Studio."
    exit 1
fi
node build.mjs
mkdir -p "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/TimeStick"
cp -R .build/TimeStick/. "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/TimeStick/"
