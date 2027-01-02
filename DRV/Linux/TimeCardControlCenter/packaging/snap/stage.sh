#!/bin/bash
set -euo pipefail
test "$(dpkg --print-architecture)" = amd64
cargo build --locked --release --all-features
out=target/studio-snap
rm -rf "$out"
mkdir -p "$out"/{bin,meta/gui,studio,Models,TimingStudio,licenses}
cp packaging/snap/snap.yaml "$out/meta/"
install -m755 packaging/snap/{instrument,launch} target/release/timecard-control-center{,-tui} /usr/bin/ssh /usr/sbin/{ptp4l,phc2sys,pmc,ts2phc,ethtool} "$out/bin/"
strip "$out"/bin/timecard-control-center*
# Tauri generates build metadata next to its manifest. Build from a writable
# copy, leaving the bind-mounted Studio sources untouched.
stick=$(mktemp -d)
tar -C ../../TimeStick --exclude=node_modules --exclude=target --exclude=.build --exclude=dist -cf - . | tar -C "$stick" -xf -
export CARGO_TARGET_DIR="$PWD/target/stick"
bash "$stick/build-linux.sh" "$PWD/$out/bin"
mkdir -p "$out/usr/lib/timecard-stick/ptm" "$out/usr/lib/python3/dist-packages" "$out/usr/lib/x86_64-linux-gnu" "$out/usr/sbin"
install -m755 /usr/sbin/ptp4l "$out/usr/sbin/"
cp -r "$stick/apps/linux/ptm/." "$out/usr/lib/timecard-stick/ptm/"
mv "$out/bin/stick-factory" "$out/usr/lib/timecard-stick/factory"
install -m755 "$stick/apps/linux/snap/local/TimeStick-Factory" "$out/bin/"
cp -r /usr/lib/python3/dist-packages/{cryptography,usb} "$out/usr/lib/python3/dist-packages/"
cp -L /usr/lib/x86_64-linux-gnu/libusb-1.0.so.0 "$out/usr/lib/x86_64-linux-gnu/"
cp "$stick/NOTICE.md" "$out/licenses/TimeStick.md"
cp "$stick/dist/licenses.txt" "$out/licenses/TimeStick.txt"
cp ../../Windows/assets/timecard-app-icon.png "$out/meta/gui/icon.png"
sed -e 's|^Exec=.*|Exec=time-card-studio|' -e 's|^Icon=.*|Icon=${SNAP}/meta/gui/icon.png|' packaging/*.desktop > "$out/meta/gui/time-card-studio.desktop"
cp studio/*.py "$out/studio/"
cp ../../Models/*.{jpg,mesh,png} "$out/Models/"
cp -r /sources "$out/licenses/"
cp ../../Remote/timecard-remote-bridge "$out/studio/linux_bridge.py"
cp -r ../../../Software/TimingStudio/{web,*.py} "$out/TimingStudio/"
rm -f "$out/TimingStudio/prepare.py"
mkdir -p "$out/TimingStudio/vendor"
# Private test builds can supply an already prepared, licensed instrument bundle.
if [[ -d /instruments ]]; then
    for name in stick firmware.mjs ptpbox research.py observer PTPBox-LICENSE; do
        if [[ -e "/instruments/$name" ]]; then
            cp -r "/instruments/$name" "$out/TimingStudio/vendor/"
        fi
    done
    if [[ -d /instruments/ptpbox || -d /instruments/observer || -f /instruments/research.py ]]; then
        test -s /instruments/PTPBox-LICENSE
    fi
fi
cp studio/cross.py "$out/TimingStudio/vendor/"
cp ../../../LICENSE.md "$out/licenses/"
for pkg in openssh-client linuxptp ethtool; do
    cp -L "/usr/share/doc/$pkg/copyright" "$out/licenses/$pkg"
done
cp /usr/share/common-licenses/GPL-2 "$out/licenses/"
