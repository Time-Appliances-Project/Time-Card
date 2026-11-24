#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -euo pipefail
here=$(cd -- "$(dirname -- "$0")" && pwd)
[[ $# == 1 ]] || { echo 'Usage: bash run-models.sh V5_KERNEL_SOURCE' >&2; exit 2; }
src=$(cd -- "$1" && pwd)
[[ $(git -C "$src" rev-parse 'HEAD^{tree}') == 6d0446d9812f3fa4207160d5a63086938cb757f8 ]]
[[ $(git -C "$src" rev-parse HEAD~8) == 4392bb809812ac79449cd0cf1f5e00469ee102d1 ]]
[[ -z $(git -C "$src" status --porcelain) ]]
python3 "$here/verify-package.py"
export REPEAT=${REPEAT:-100}
python3 "$here/tests/run-cleanup-tests.py" "$src"
python3 "$here/tests/run-runtime-tests.py" "$src" fixed
python3 "$here/tests/run-runtime-tests.py" "$src" sja
python3 "$here/tests/run-routing-tests.py" "$src"
for mode in multi rebind art x1-disabled x1-direction; do
    python3 "$here/tests/run-routing-tests.py" "$src" "$mode"
done
python3 "$here/tests/run-boundary-tests.py" "$src"
python3 "$here/tests/run-mutations.py" "$src"
python3 "$here/tests/routing-mutations.py" "$src"
python3 "$here/tests/runtime-mutations.py" "$src"
printf 'PASS: published v5 model and mutation suites (REPEAT=%s)\n' "$REPEAT"
