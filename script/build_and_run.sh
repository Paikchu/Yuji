#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${YUJI_BUILD_DIR:-$ROOT/.build-local}"
OUTPUT="${YUJI_OUTPUT_DIR:-$ROOT/dist}"
cd "$ROOT"
mkdir -p "$WORK" "$OUTPUT"
if [[ "${YUJI_USE_CHECKED_PROJECT:-0}" != 1 ]]; then xcodegen generate; fi
xcodebuild -project Yuji.xcodeproj -scheme Yuji -configuration Release -destination 'platform=macOS,arch=arm64' -derivedDataPath "$WORK/build" -clonedSourcePackagesDirPath "$WORK/packages" -onlyUsePackageVersionsFromResolvedFile -jobs "${YUJI_BUILD_JOBS:-6}" build
APP="$OUTPUT/语记.app"
rm -rf "$APP"
ditto "$WORK/build/Build/Products/Release/Yuji.app" "$APP"
if [[ -z "${YUJI_RELEASE_VERSION:-}" ]]; then
  latest="$(git tag --merged HEAD --sort=-version:refname --list 'v[0-9]*' 2>/dev/null | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | head -n 1 || true)"
  YUJI_RELEASE_VERSION="${latest#v}"
fi
if [[ -n "${YUJI_RELEASE_VERSION:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $YUJI_RELEASE_VERSION" "$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $YUJI_RELEASE_VERSION" "$APP/Contents/Info.plist"
fi
RES="$APP/Contents/Resources"
# Exclude obsolete resources even when Xcode reused its build directory.
rm -rf "$RES/Models"
rm -f "$RES/DictationRouter.json"
mkdir -p "$RES/Licenses"
for d in "$WORK"/packages/checkouts/*; do
  for f in "$d"/LICENSE "$d"/LICENSE.txt "$d"/LICENSE.md; do
    if [[ -f "$f" ]]; then cp -f "$f" "$RES/Licenses/$(basename "$d").txt"; break; fi
  done
done
if [[ -d "$ROOT/Support/Notices" ]]; then ditto "$ROOT/Support/Notices" "$RES/Licenses"; fi
/usr/bin/python3 -I -B script/bundle_python.py "$APP" "$WORK/runtime-source"
./script/sign_app.sh "$APP"
"$APP/Contents/MacOS/Yuji" --check-python-runtime
if [[ "${1:-run}" != "--package" ]]; then
  pkill -x Yuji 2>/dev/null || true
  open -n "$APP"
  if [[ "${1:-}" == "--verify" ]]; then sleep 1; pgrep -x Yuji >/dev/null; fi
fi
