#!/bin/bash
set -euo pipefail
app="${1:?usage: sign_app.sh /path/to/语记.app}"
root="$(cd "$(dirname "$0")/.." && pwd)"
identity="${YUJI_SIGN_IDENTITY:--}"
team="${YUJI_DEVELOPER_ID_TEAM_ID:-}"
bundle_id=local.yuji.voice
requirement="anchor apple generic and identifier \"$bundle_id\" and certificate leaf[subject.OU] = \"$team\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"

if [[ -n "$team" ]]; then
  [[ "$team" =~ ^[A-Z0-9]{10}$ && "$identity" != "-" ]]
  # Apple distribution signing applies to the executable helpers first.
  frameworks="$app/Contents/Frameworks"
  sparkle="$frameworks/Sparkle.framework"
  sign=(/usr/bin/codesign --force --sign "$identity" --options runtime --timestamp)
  if [[ -d "$sparkle" ]]; then
    version="$sparkle/Versions/Current"
    "${sign[@]}" "$version/Autoupdate"
    "${sign[@]}" "$version/Updater.app"
    for service in "$version"/XPCServices/*.xpc; do
      if [[ -d "$service" ]]; then "${sign[@]}" "$service"; fi
    done
    "${sign[@]}" "$sparkle"
  fi
  for library in "$frameworks"/*.dylib; do
    if [[ -f "$library" ]]; then "${sign[@]}" "$library"; fi
  done
  "${sign[@]}" --identifier "$bundle_id" --entitlements "$root/Support/Yuji.entitlements" "$app"
  /usr/bin/codesign --verify --strict -R="$requirement" "$app"
else
  /usr/bin/codesign --force --sign "$identity" --identifier "$bundle_id" "$app"
fi
/usr/bin/codesign --verify --deep --strict "$app"
