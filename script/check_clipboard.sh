#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/yuji-clipboard-check.XXXXXX")
trap 'rm -rf "$work"' EXIT
swiftc Sources/{Shortcut,ClipboardStore,ClipboardPlatform,ClipboardManager}.swift Verification/ClipboardChecks.swift -o "$work/clipboard-checks"
"$work/clipboard-checks"
swiftc Sources/{Shortcut,Hotkeys,VoiceSkills}.swift Verification/ShortcutChecks.swift -o "$work/shortcut-checks"
"$work/shortcut-checks"
