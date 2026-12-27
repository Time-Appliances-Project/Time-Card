#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
# Docker cannot create a nested volume mount under the read-only source tree.
mkdir -p target
docker build -t time-card-studio-builder packaging/snap
extra=()
if [[ -n "${STUDIO_INSTRUMENTS:-}" ]]; then
    test -d "$STUDIO_INSTRUMENTS"
    extra=(-v "$(realpath "$STUDIO_INSTRUMENTS"):/instruments:ro")
fi
docker run --rm "${extra[@]}" -v "$(realpath ../../..):/src:ro" -v time-card-studio-target:/src/DRV/Linux/TimeCardControlCenter/target -v time-card-studio-cargo:/root/.cargo/registry time-card-studio-builder
id=$(docker create -v time-card-studio-target:/out time-card-studio-builder)
work=$(mktemp -d)
trap 'docker rm "$id" >/dev/null; rm -rf "$work"' EXIT
docker cp "$id:/out/studio-snap" "$work/"
snap pack "$work/studio-snap" .
