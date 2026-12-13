#!/bin/bash
# This script is only for a disposable runner immediately after verify-dmg.
# Reuse the public recording and verified, already installed model files.
set -euo pipefail
[[ "$RUNNER_ENVIRONMENT" == github-hosted && "$RUNNER_OS" == macOS ]]
[[ "$GITHUB_REPOSITORY" == pranjalbhatia710/prose-bar-mac && "$PROSE_PRECISION" == 1 ]]
base="$RUNNER_TEMP/baseline"
next="$HOME/Library/Input Methods/Prose Bar.app"
control="$base/Prose Bar.app"
cd "$base"
echo '16f6d4a91d385e5be38a5a763bff17f95813f9295f3463952bd7e585038ff2ad  Prose-Bar.dmg' | shasum -a 256 -c -
mount=$(mktemp -d /private/tmp/ProseBaseline.XXXXXX)
hdiutil attach -quiet -nobrowse -noautoopen -readonly -mountpoint "$mount" Prose-Bar.dmg
trap 'hdiutil detach -quiet "$mount"; rmdir "$mount"' EXIT
source="$mount/Install Prose.app/Contents/Helpers/Prose Bar.app"
test ! -e "$control"
ditto "$source" "$control"
diff -qr "$source" "$control"
codesign --verify --strict "$control"
codesign --verify --strict "$next"
test "$(plutil -extract CFBundleShortVersionString raw -o - "$control/Contents/Info.plist")" = 0.6.1
test "$(plutil -extract CFBundleShortVersionString raw -o - "$next/Contents/Info.plist")" = 0.6.2
# Balance the order and predeclare all six observations. No taking the
# minimum and no skipping a cold, failed or slow attempt.
cd "$GITHUB_WORKSPACE"
i=0
for take in old new new old old new; do
    i=$((i+1))
    app="$next"
    if [[ "$take" = old ]]; then app="$control"; fi
    printf 'PAIR %s %s\n' "$i" "$take"
    "$app/Contents/MacOS/ProseBar" --resume-check | tee "dist/paired-$i-$take.log"
done
