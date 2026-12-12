#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/yuji-python-test.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
app="${1:-dist/语记.app}"
helper="$(cd "$app/Contents/Helpers" && pwd -P)/YujiPython.app"
test -x "$helper/Contents/MacOS/YujiPython"
contents="$work/Check.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Helpers"
ln -s "$helper" "$contents/Helpers/YujiPython.app"
swiftc -parse-as-library Sources/{ImageSkill,FileRequirements,OfficeDocument,ScriptPackage,ScriptPackageManager,PythonSkill}.swift Verification/PythonSkillChecks.swift -o "$contents/MacOS/check"
"$contents/MacOS/check"
swiftc -parse-as-library Sources/{ImageSkill,FileRequirements,OfficeDocument,ScriptPackage,ScriptPackageManager,PythonSkill,FileAutomation}.swift Verification/FileAutomationChecks.swift -o "$contents/MacOS/batch-check"
"$contents/MacOS/batch-check"
swiftc -parse-as-library Sources/ScriptPackage.swift Verification/ScriptPackageChecks.swift -o "$contents/MacOS/package-check"
"$contents/MacOS/package-check"
swiftc -parse-as-library Sources/{ImageSkill,FileRequirements,OfficeDocument,ScriptPackage,ScriptPackageManager,PythonSkill}.swift Verification/ScriptPackageRuntimeChecks.swift -o "$contents/MacOS/package-runtime-check"
"$contents/MacOS/package-runtime-check"
swiftc -parse-as-library Sources/{ImageSkill,FileRequirements,OfficeDocument,ScriptPackage,ScriptPackageManager,PythonSkill}.swift Verification/OfficeDocumentChecks.swift -o "$contents/MacOS/office-check"
"$contents/MacOS/office-check"
