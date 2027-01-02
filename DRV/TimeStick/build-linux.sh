#!/bin/bash
set -euo pipefail
out=$(realpath -m "${1:?Studio binary directory required}")
cd "$(dirname "$0")"
test -x node_modules/.bin/esbuild || npm ci --ignore-scripts --no-audit --no-fund
npm run build
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/.build/linux}"
cargo build --release --locked --features custom-protocol --manifest-path apps/windows/src-tauri/Cargo.toml
cargo build --release --locked --manifest-path apps/linux/src-tauri/Cargo.toml
mkdir -p "$out/stick-factory/firmware"
install -m755 "$CARGO_TARGET_DIR"/release/{timecard-stick,timecard-usb-clock,timecard-timenic} "$out/"
install -m644 apps/windows/factory/{flash,installation,provision,startup}.py apps/linux/factory/*.py "$out/stick-factory/"
install -m644 apps/mobile/modules/timestick-native/ios/FactoryFirmware/{persistent-public.der,TimeStick-V3-74.tspkg,resident71-code.bin,resident71-data.bin,timing74-code.bin} "$out/stick-factory/firmware/"
install -m755 apps/linux/TimeStick-Factory "$out/"
"$out/TimeStick-Factory" check-assets
