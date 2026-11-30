#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${YUJI_BUILD_DIR:-$ROOT/.build-local}"
OUTPUT="${YUJI_OUTPUT_DIR:-$ROOT/dist}"
SPEECH="${YUJI_SPEECH_MODEL:-$ROOT/Models/Speech}"
WRITER="${YUJI_TEXT_MODEL:-$ROOT/Models/Writer}"
cd "$ROOT"
mkdir -p "$WORK" "$OUTPUT"
test -r "$SPEECH/model.safetensors" && test -r "$SPEECH/tokenizer.json" && test -r "$WRITER/model.safetensors" || { echo "Build requires bundled speech and text model directories. See README."; exit 1; }
if [[ "${YUJI_USE_CHECKED_PROJECT:-0}" != 1 ]]; then xcodegen generate; fi
xcodebuild -project Yuji.xcodeproj -scheme Yuji -configuration Release -destination 'platform=macOS,arch=arm64' -derivedDataPath "$WORK/build" -clonedSourcePackagesDirPath "$WORK/packages" -onlyUsePackageVersionsFromResolvedFile -jobs "${YUJI_BUILD_JOBS:-6}" build
APP="$OUTPUT/语记.app"
mkdir -p "$APP"
ditto "$WORK/build/Build/Products/Release/Yuji.app" "$APP"
if [[ -n "${YUJI_RELEASE_VERSION:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $YUJI_RELEASE_VERSION" "$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $YUJI_RELEASE_VERSION" "$APP/Contents/Info.plist"
fi
RES="$APP/Contents/Resources"
mkdir -p "$RES/Models/Speech" "$RES/Models/Writer" "$RES/Licenses"
clone_file(){ cp -cL "$1" "$2" 2>/dev/null || cp -L "$1" "$2"; }
for kind in Speech Writer; do
  src="$WRITER"
  if [[ "$kind" == Speech ]]; then src="$SPEECH"; fi
  for f in "$src"/*; do
    if [[ -f "$f" ]]; then
      dest="$RES/Models/$kind/$(basename "$f")"
      if ! cmp -s "$f" "$dest"; then clone_file "$f" "$dest"; fi
    fi
  done
done
python3 script/model_inventory.py "$RES/Models" "$RES/YujiModels.json"
cp Support/Yuji.icns "$RES/Yuji.icns"
for d in "$WORK"/packages/checkouts/*; do
  for f in "$d"/LICENSE "$d"/LICENSE.txt "$d"/LICENSE.md; do
    if [[ -f "$f" ]]; then cp -f "$f" "$RES/Licenses/$(basename "$d").txt"; break; fi
  done
done
if [[ -d "$ROOT/Support/Notices" ]]; then ditto "$ROOT/Support/Notices" "$RES/Licenses"; fi
codesign --force --sign "${YUJI_SIGN_IDENTITY:--}" --identifier local.yuji.voice "$APP"
codesign --verify --deep --strict "$APP"
if [[ "${1:-run}" != "--package" ]]; then
  pkill -x Yuji 2>/dev/null || true
  open -n "$APP"
  if [[ "${1:-}" == "--verify" ]]; then sleep 1; pgrep -x Yuji >/dev/null; fi
fi
