#!/bin/bash
# Optional, per-user runtime. Do not import from system packages or the user's Python environment.
set -euo pipefail
umask 077
base="$HOME/Library/Application Support/Yuji/ScriptRuntime"
target="$base/cpython-3.13.17-pillow-13.0.0"
if [[ -x "$target/bin/python3.13" ]]; then
  echo "Yuji Python runtime already installed."
  exit 0
fi
mkdir -p "$base"
stage=$(mktemp -d "$base/.install.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
if ! python=$(uv python find --managed-python 3.13.17 2>/dev/null); then
  uv python install --no-bin 3.13.17
  python=$(uv python find --managed-python 3.13.17)
fi
prefix=$(cd "$(dirname "$python")/.." && pwd -P)
mkdir -p "$stage/bin" "$stage/lib/python3.13"
cp "$python" "$stage/bin/python3.13"
rsync -a --exclude 'site-packages' --exclude '__pycache__' --exclude 'ensurepip' \
  "$prefix/lib/python3.13/" "$stage/lib/python3.13/"
uv pip install --only-binary :all: --no-deps --link-mode copy --python "$python" \
  --target "$stage/lib/python3.13" 'Pillow==13.0.0'
"$stage/bin/python3.13" -I -S -B -c 'from PIL import Image; import sys; assert Image.__version__ == "13.0.0" and sys.version_info[:3] == (3,13,17)'
[[ ! -e "$target" ]] || { echo "Runtime location already exists" >&2; exit 1; }
mv "$stage" "$target"
echo "Installed Yuji Python runtime."
