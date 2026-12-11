#!/bin/bash
# Build a Finder-mountable release image from a complete, signed app bundle.
set -euo pipefail
app="${1:?usage: make_dmg.sh /path/to/语记.app output-directory}"
output="${2:?missing output directory}"
mkdir -p "$output"
output="$(cd "$output" && pwd)"
work="$(mktemp -d "$output/.image.XXXXXX")"
mountpoint="$work/mounted"
mounted=0
cleanup() {
  if [[ "$mounted" == 1 ]]; then hdiutil detach "$mountpoint" -force >/dev/null || return; fi
  rm -rf "$work"
}
trap cleanup EXIT
mkdir -p "$work/payload" "$work/assets" "$mountpoint"
codesign --verify --deep --strict "$app"
cp -cR "$app" "$work/payload/语记.app" 2>/dev/null || ditto "$app" "$work/payload/语记.app"
ln -s /Applications "$work/payload/Applications"
name=Yuji-arm64
# ULMO uses LZMA and is supported by every macOS release Yuji targets.
hdiutil create -fs HFS+ -volname '语记 Yuji' -srcfolder "$work/payload" -format ULMO \
  "$work/assets/$name.dmg"
hdiutil verify "$work/assets/$name.dmg"
hdiutil attach -nobrowse -readonly -mountpoint "$mountpoint" "$work/assets/$name.dmg"
mounted=1
[[ "$(readlink "$mountpoint/Applications")" == /Applications ]]
codesign --verify --deep --strict "$mountpoint/语记.app"
if [[ "${YUJI_REQUIRE_STAPLED_APP:-0}" == 1 ]]; then
  xcrun stapler validate "$mountpoint/语记.app"
fi
/usr/bin/lipo "$mountpoint/语记.app/Contents/MacOS/Yuji" -verify_arch arm64
env -i PATH=/nonexistent "$mountpoint/语记.app/Contents/MacOS/Yuji" --check-python-runtime
resources="$mountpoint/语记.app/Contents/Resources"
test -s "$resources/ModelCatalog.json"
test -s "$resources/YujiModels.json"
[[ -z "$(find "$resources" -name '*.safetensors' -print -quit)" ]]

hdiutil detach "$mountpoint"
mounted=0
(
  cd "$work/assets"
  for file in "$name".*; do
    (( $(stat -f %z "$file") < 2147483648 )) || { echo "Oversize release part: $file" >&2; exit 1; }
  done
  shasum -a 256 "$name".* > SHA256SUMS.txt
)
# Publish only this invocation's verified set; discard obsolete parts on reruns.
find "$output" -maxdepth 1 -type f \( -name "$name.dmg" -o -name "$name.*.dmgpart" -o -name SHA256SUMS.txt \) -delete
mv "$work/assets/"* "$output/"
