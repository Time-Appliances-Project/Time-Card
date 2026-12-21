#!/bin/bash
# Stage a local evaluation build with separate preferences and no driver extension.
set -eu
base=$(cd "$(dirname "$0")/.." && pwd)
product=${1:?Provide the compiled Time Card Studio.app}
engine=${2:?Provide the universal TimingEngine directory}
dest=${3:?Provide a new destination ending in .app}
test -x "$engine/TimingEngine"
test -e "$product/Contents/Info.plist"
[[ "$dest" == *.app && ! -e "$dest" ]] || exit 2
mkdir -p "$dest/Contents/Helpers" "$dest/Contents/Resources"
rsync -a --exclude '/Contents/Library/SystemExtensions' --exclude '_CodeSignature' "$product/" "$dest/"
ditto --norsrc --noextattr "$engine" "$dest/Contents/Resources/TimingEngine"
ln -s ../Resources/TimingEngine "$dest/Contents/Helpers/TimingEngine"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier org.opentimeserver.timecard.timingpreview' "$dest/Contents/Info.plist"
cp "$base/../../LICENSE.md" "$dest/Contents/Resources/TimeCard-LICENSE.md"
cp "$(python3 -c 'import sysconfig; print(sysconfig.get_path("stdlib"))')/LICENSE.txt" "$dest/Contents/Resources/Python-LICENSE.txt"
codesign --force --deep --sign - --timestamp=none "$dest"
codesign --verify --strict --deep "$dest"
