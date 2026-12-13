#!/bin/bash
# Default check mode does not install for the current user. Only --host-check
# on a disposable hosted machine exercises a real per-user install and launch.
set -euo pipefail
unset CDPATH
cd -P -- "$(dirname "$0")/.."
image="$PWD/dist/Prose-Bar.dmg"
(cd dist && shasum -a 256 -c Prose-Bar.dmg.sha256)
hdiutil verify -quiet "$image"
mount=$(mktemp -d /private/tmp/ProseMount.XXXXXX)
attached=0
cleanup() {
    if (( attached )); then hdiutil detach -quiet "$mount"; fi
    if [[ -d "$mount" ]]; then rmdir "$mount"; fi
}
trap cleanup EXIT
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mount" "$image"
attached=1
app="$mount/Install Prose.app"
payload="$app/Contents/Helpers/Prose Bar.app"
[[ -x "$app/Contents/MacOS/ProseInstaller" && -x "$payload/Contents/MacOS/ProseBar" ]]
[[ $(plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist") == local.fieldnotes.ProseBarInstaller ]]
codesign --verify --strict --deep "$app"
codesign --verify --strict --deep "$payload"
if [[ -d 'mac/build/Prose Bar.app' ]]; then
    diff -qr 'mac/build/Prose Bar.app' "$payload"
fi
echo 'PASS  Mounted read-only disk image, verified both signatures.'
"$app/Contents/MacOS/ProseInstaller" --check
if [[ "${1:-}" = --host-check && "${RUNNER_ENVIRONMENT:-}" = github-hosted ]]; then
    if [[ "${2:-}" == --check-speech ]]; then
        "$app/Contents/MacOS/ProseInstaller" --host-check --keep-for-speech
        installed="$HOME/Library/Input Methods/Prose Bar.app"
        test -d "$installed" && test ! -L "$installed" || exit 2
        diff -qr "$payload" "$installed"
        codesign --verify --strict "$installed"
        payload="$installed"
        echo 'PASS  Installed copy identical to mounted payload. Running speech from the installed path.'
        "$payload/Contents/MacOS/ProseBar" --layout-check
        "$payload/Contents/MacOS/ProseBar" --input-check
        "$payload/Contents/MacOS/ProseBar" --stream-check
        "$payload/Contents/MacOS/ProseBar" --resume-check
    else
        "$app/Contents/MacOS/ProseInstaller" --host-check
    fi
fi
