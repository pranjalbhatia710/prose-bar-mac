#!/bin/bash
# Compile in isolation. Never install, enable or switch input sources.
set -euo pipefail
if [[ "${GITHUB_ACTIONS:-}" != true || "${RUNNER_OS:-}" != macOS || "${RUNNER_ENVIRONMENT:-}" != github-hosted ]]; then
    echo "Run only in a disposable GitHub-hosted macOS job." >&2
    exit 2
fi
cd "$(dirname "$0")/../.."
umask 077
stage="$(mktemp -d "$RUNNER_TEMP/prose-outside.XXXXXX")"
app="$HOME/Applications/ProseOutside-$(uuidgen).app"
mkdir -p "$HOME/Applications"
mkdir "$app"
trap 'rm -rf -- "$stage" "$app"' EXIT
mkdir -p "$app/Contents/MacOS"
cp tests/outside/Info.plist "$app/Contents/"
flags=(-swift-version 5 -target "$(uname -m)-apple-macosx14.0" -parse-as-library)
xcrun swiftc "${flags[@]}" tests/outside/{Wire,Editor}.swift -o "$app/Contents/MacOS/OutsideEditor"
codesign --force --sign - "$app"
codesign --verify --strict "$app"

# Same Objective-C exception boundary and full Insertion.swift as the release.
cp Boundary.h "$stage/"
echo 'module ClientBoundary { header "Boundary.h" export * }' > "$stage/module.modulemap"
xcrun clang -fobjc-arc -fblocks -mmacosx-version-min=14.0 -c Boundary.m -o "$stage/Boundary.o"
xcrun swiftc "${flags[@]}" -I "$stage" Insertion.swift tests/outside/{Wire,Session}.swift \
    tests/OutsideCheck.swift "$stage/Boundary.o" -o "$stage/OutsideCheck"
"$stage/OutsideCheck" "$app" "$stage"
