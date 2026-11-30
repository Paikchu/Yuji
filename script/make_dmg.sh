#!/bin/bash
# Build a Finder-mountable release image from a complete, signed app bundle.
set -euo pipefail
app="${1:?usage: make_dmg.sh /path/to/语记.app output-directory}"
output="${2:?missing output directory}"
root="$(cd "$(dirname "$0")/.." && pwd)"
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
hdiutil create -fs HFS+ -volname '语记 Yuji' -srcfolder "$work/payload" -format UDZO \
  -imagekey zlib-level=9 "$work/full.dmg"
if (( $(stat -f %z "$work/full.dmg") >= 2147483648 )); then
  hdiutil segment -segmentSize 1850m -o "$work/assets/$name.dmg" "$work/full.dmg"
  rm "$work/full.dmg"
else
  mv "$work/full.dmg" "$work/assets/$name.dmg"
fi
hdiutil verify "$work/assets/$name.dmg"
hdiutil attach -nobrowse -readonly -mountpoint "$mountpoint" "$work/assets/$name.dmg"
mounted=1
[[ "$(readlink "$mountpoint/Applications")" == /Applications ]]
codesign --verify --deep --strict "$mountpoint/语记.app"
/usr/bin/lipo "$mountpoint/语记.app/Contents/MacOS/Yuji" -verify_arch arm64
python3 "$root/script/fetch_models.py" --verify-only --directory "$mountpoint/语记.app/Contents/Resources/Models"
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
