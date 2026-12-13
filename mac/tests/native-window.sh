#!/bin/bash
# Launch Services brings the real window forward on the disposable desktop.
# open -W reports a launch, not the child's exit code. Require its own receipt.
set -euo pipefail
[[ "${RUNNER_ENVIRONMENT:-}" == github-hosted && "${RUNNER_OS:-}" == macOS ]]
case "${1:-}" in --pad-check|--record-check) ;; *) exit 2 ;; esac
base="$(mktemp -d "$RUNNER_TEMP/window-check.XXXXXX")"
trap 'rm -rf "$base"' EXIT
touch "$base/out" "$base/err"
helper="$base/Focus Host.app"
mkdir -p "$helper/Contents/MacOS"
cat > "$helper/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.fieldnotes.FocusHost</string>
<key>CFBundleName</key><string>Prose window check</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleExecutable</key><string>FocusHost</string>
</dict></plist>
PLIST
xcrun swiftc -swift-version 5 -parse-as-library -target arm64-apple-macosx14.0 mac/tests/FocusHost.swift -o "$helper/Contents/MacOS/FocusHost"
codesign --force --sign - "$helper"
open -n -W --stdout "$base/host.out" --stderr "$base/host.err" --env RUNNER_ENVIRONMENT=github-hosted \
    "$helper" --args "$PWD/mac/build/Prose Bar.app" "$1" "$base" "$RUNNER_TEMP"
cat "$base/host.out" "$base/out"
tail -10 "$base/host.err"
if ! grep -q '^PASS  Window check complete$' "$base/out"; then
    tail -30 "$base/err" >&2
    exit 1
fi
