#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "$TMPDIR/yuji-python-test.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
swiftc -parse-as-library Sources/{ImageSkill,PythonSkill}.swift Verification/PythonSkillChecks.swift -o "$work/check"
"$work/check"
