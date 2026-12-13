#!/bin/bash
# Run once on the manually requested, disposable macOS session. Never answer
# permission dialogs, change system settings files or post any key events.
set -euo pipefail
[[ "$GITHUB_ACTIONS" == true && "$RUNNER_ENVIRONMENT" == github-hosted && "$RUNNER_OS" == macOS &&
   "$GITHUB_REPOSITORY" == pranjalbhatia710/prose-bar-mac && "$GITHUB_EVENT_NAME" == workflow_dispatch ]]
cd "$(dirname "$0")/../.."
sw_vers
umask 077
stage=$(mktemp -d "$RUNNER_TEMP/prose-keyboard.XXXXXX")
fixture="$HOME/Applications/ProseOutside-$(uuidgen).app"
source="$HOME/Library/Input Methods/Prose System Test.app"
mkdir -p "$HOME/Applications" "$HOME/Library/Input Methods"
mkdir "$source" "$fixture"
trap 'rm -rf -- "$source" "$fixture" "$stage"' EXIT
mkdir -p "$source/Contents/MacOS" "$source/Contents/Resources" "$fixture/Contents/MacOS"
cp tests/outside/Info.plist "$fixture/Contents/"
flags=(-swift-version 5 -parse-as-library -target arm64-apple-macosx14.0)
xcrun swiftc "${flags[@]}" tests/outside/{Editor,Wire}.swift -o "$fixture/Contents/MacOS/OutsideEditor"
codesign --force --sign - "$fixture"
# Production input method metadata and controller, isolated identity and entry
# point. This executable is not part of either downloadable application.
sed -e 's/local.fieldnotes.inputmethod.ProseBar/local.fieldnotes.inputmethod.ProseSystemTest/g' \
    -e 's/>Prose Bar</>Prose System Test</g' Info.plist > "$source/Contents/Info.plist"
cp Art/Mark.tiff "$source/Contents/Resources/Prose.tiff"
cp Art/Mark.icns "$source/Contents/Resources/Prose.icns"
cp Boundary.h "$stage/"
echo 'module ClientBoundary { header "Boundary.h" export * }' > "$stage/module.modulemap"
xcrun clang -fobjc-arc -fblocks -mmacosx-version-min=14.0 -c Boundary.m -o "$stage/Boundary.o"
xcrun swiftc "${flags[@]}" -I "$stage" KeyboardChoice.swift Insertion.swift tests/outside/{Wire,Session}.swift \
    tests/system/LiveProbe.swift "$stage/Boundary.o" -o "$source/Contents/MacOS/ProseBar"
codesign --force --sign - "$source"
codesign --verify --strict "$source"
"$source/Contents/MacOS/ProseBar" "$fixture" "$stage"
