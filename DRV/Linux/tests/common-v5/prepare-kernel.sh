#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Prepare only a new disposable checkout; never install or boot it.
set -euo pipefail
here=$(cd -- "$(dirname -- "$0")" && pwd)
base=4392bb809812ac79449cd0cf1f5e00469ee102d1
tree=6d0446d9812f3fa4207160d5a63086938cb757f8
if [[ $# -lt 1 || $# -gt 2 ]]; then
    echo 'Usage: bash prepare-kernel.sh NEW_DESTINATION [LOCAL_NET_REPOSITORY]' >&2
    exit 2
fi
dest=$1
[[ ! -e "$dest" && ! -L "$dest" ]] || { echo 'Destination must not exist.' >&2; exit 1; }
python3 "$here/verify-package.py"
if [[ $# == 2 ]]; then
    git -C "$2" cat-file -e "$base^{commit}"
    git clone --shared --no-checkout -- "$2" "$dest"
else
    git init -- "$dest"
    git -C "$dest" remote add origin https://git.kernel.org/pub/scm/linux/kernel/git/netdev/net.git
    git -C "$dest" fetch --depth=1 origin "$base"
fi
git -C "$dest" checkout --detach "$base"
git -C "$dest" -c user.name='PTP test checkout' -c user.email=ptp-tests@localhost \
    -c commit.gpgsign=false am "$here"/mail/000[1-8]-*.patch
[[ $(git -C "$dest" rev-parse 'HEAD^{tree}') == "$tree" ]]
[[ $(git -C "$dest" rev-parse HEAD~8) == "$base" ]]
[[ -z $(git -C "$dest" status --porcelain) ]]
printf 'PASS: exact submitted v5 tree %s, eight patches on pinned net base\n' "$tree"
