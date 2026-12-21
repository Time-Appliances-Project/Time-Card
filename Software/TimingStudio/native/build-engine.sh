#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
out=${1:?Provide an absolute staging directory}
mkdir -p "$out/assets/vendor"
rsync -a --delete --delete-excluded --exclude '__pycache__' --exclude '*.pyc' "$PWD/vendor/" "$out/assets/vendor/"
python3 -m PyInstaller --noconfirm --clean --name TimingEngine --target-arch universal2 --onedir --console --distpath "$out" --workpath "$out/build" --specpath "$out" --paths "$PWD" --add-data "$PWD/web:web" --add-data "$out/assets/vendor:vendor" --add-data "$PWD/engine.py:." --add-data "$PWD/observer.py:." "$PWD/studio.py"
