#!/bin/bash
# Remove only the current user's verified bundle. Leave preferences and drafts alone.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
unset CDPATH
umask 077

stop() { printf 'Prose removal stopped. %s\n' "$*" >&2; exit 1; }
[[ $EUID != 0 && $(uname -s) == Darwin ]] || stop "Run this on the Mac as the signed-in user, without sudo."
[[ ! -L "$0" ]] || stop "Open Uninstall.command directly from the extracted archive."
library="${HOME:?Missing home directory}/Library"
methods="$library/Input Methods"
app="$methods/Prose Bar.app"
plist="$app/Contents/Info.plist"
identity=local.fieldnotes.inputmethod.ProseBar
[[ -d "$library" && -O "$library" && $(cd -P "$library" && pwd -P) == "$library" &&
   ! -L "$methods" && ( ! -e "$methods" || ( -d "$methods" && -O "$methods" ) ) ]] ||
    stop "The Library and Input Methods folders must be ordinary directories owned by this account."
if [[ ! -e "$app" && ! -L "$app" ]]; then
    printf 'No Prose Bar installation found in %s\n' "$methods"
    exit 0
fi
[[ -d "$app" && ! -L "$app" && -O "$app" ]] || stop "Unexpected app location: $app"
links=$(find "$app" -type l -print) || stop "Cannot inspect $app"
[[ -z "$links" && -f "$plist" && -x "$app/Contents/MacOS/ProseBar" &&
   $(plutil -extract CFBundleIdentifier raw -o - "$plist") == "$identity" &&
   $(plutil -extract TISInputSourceID raw -o - "$plist") == "$identity" &&
   $(plutil -extract CFBundleExecutable raw -o - "$plist") == ProseBar ]] ||
    stop "Cannot identify a standalone Prose Bar app. Nothing was moved."
codesign --verify --strict "$app" || stop "The signature did not verify. Nothing was moved."
if pgrep -x -u "$UID" ProseBar >/dev/null; then
    stop "Switch away from the Prose keyboard and quit Prose Bar from its menu. Then reopen Uninstall.command."
else
    [[ $? == 1 ]] || stop "Could not check whether Prose Bar is open."
fi

# A private recovery folder avoids Trash access and never overwrites another copy.
backup=$(mktemp -d "$library/Prose Removed.XXXXXX") || stop "Cannot create a recovery folder."
mv "$app" "$backup/Prose Bar.removed" || stop "Could not move the app to $backup"
shortcuts="$HOME/Applications"
link="$shortcuts/Prose Bar.app"
if [[ -d "$shortcuts" && ! -L "$shortcuts" && -O "$shortcuts" && -L "$link" &&
      $(stat -f '%u' "$link") == "$UID" && $(readlink "$link") == "$app" ]]; then
    mv "$link" "$backup/Shortcut.removed" || printf 'The Applications shortcut could not be moved.\n' >&2
fi
printf 'Removed Prose Bar from Input Methods. Your saved preferences and drafts remain.\n'
printf 'A recoverable copy is in %s\nMove this folder to Trash when you no longer need it.\n' "$backup"
printf 'If Prose Bar still appears in Keyboard settings, remove it under Text Input → Edit.\n'
