#!/bin/bash
# Run from an extracted, trusted Prose source archive. No elevated privileges.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
unset CDPATH
umask 077

stop() { printf 'Prose installation stopped. %s\n' "$*" >&2; exit 1; }
[[ $EUID != 0 ]] || stop "Run this as the signed-in user, without sudo."
[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] ||
    stop "Use an Apple silicon Mac and a native Terminal session."
os=$(sw_vers -productVersion)
[[ ${os%%.*} -ge 14 ]] || stop "This version requires macOS 14 or later."
[[ ! -L "$0" ]] || stop "Open Install.command directly from the extracted archive."
cd -P -- "$(dirname "$0")"

tools_help="Install or update Apple's Command Line Tools with Swift 6.2 or later, the macOS 26 SDK or later, and Python 3. Then reopen Install.command."
if ! xcode-select -p >/dev/null 2>&1; then
    printf "Prose builds on your Mac. macOS will offer to install its developer tools. Run Install.command again when they finish.\n"
    xcode-select --install || stop "$tools_help"
    exit 0
fi
for tool in swiftc clang python3; do
    xcrun --find "$tool" >/dev/null 2>&1 || stop "$tools_help"
done
sdk=$(xcrun --sdk macosx --show-sdk-version) || stop "$tools_help"
[[ ${sdk%%.*} -ge 26 ]] || stop "$tools_help"
swiftc --version | awk '/Swift version/ {
    for (i=1; i<NF; i++) if ($i=="version") {
        split($(i+1),v,"[.]")
        ok = v[1]+0 > 6 || (v[1]+0 == 6 && v[2]+0 >= 2)
    }
} END {exit !ok}' || stop "$tools_help"

library="${HOME:?Missing home directory}/Library"
methods="$library/Input Methods"
target="$methods/Prose Bar.app"
identity=local.fieldnotes.inputmethod.ProseBar
[[ -d "$library" && -O "$library" && $(cd -P "$library" && pwd -P) == "$library" ]] ||
    stop "The user Library must be a real directory owned by this account."
for dir in mac mac/Art mac/tests model; do
    [[ -d "$dir" && ! -L "$dir" ]] || stop "Extract the complete archive. Missing or linked directory: $dir"
done

verify_app() {
    local app="$1" plist="$1/Contents/Info.plist" links
    [[ -d "$app" && ! -L "$app" && -O "$app" ]] || stop "Unexpected app location: $app"
    links=$(find "$app" -type l -print) || stop "Cannot inspect $app"
    [[ -z "$links" && -f "$plist" && -x "$app/Contents/MacOS/ProseBar" &&
       $(plutil -extract CFBundleIdentifier raw -o - "$plist") == "$identity" &&
       $(plutil -extract TISInputSourceID raw -o - "$plist") == "$identity" &&
       $(plutil -extract CFBundleExecutable raw -o - "$plist") == ProseBar ]] ||
        stop "Cannot identify a standalone Prose Bar app at $app. Nothing there was replaced."
    codesign --verify --strict "$app" || stop "Signature verification failed for $app."
}

check_destination() {
    [[ ! -L "$methods" && ( ! -e "$methods" || ( -d "$methods" && -O "$methods" ) ) ]] ||
        stop "Input Methods must be an ordinary directory owned by this account."
    if pgrep -x -u "$UID" ProseBar >/dev/null; then
        stop "Switch away from the Prose keyboard and quit Prose Bar from its menu before installing."
    else
        [[ $? == 1 ]] || stop "Could not check whether Prose Bar is open."
    fi
    upgrade=0
    if [[ -e "$target" || -L "$target" ]]; then
        verify_app "$target"
        upgrade=1
    fi
}
check_destination

# The build replaces its own outputs. Give it a private, source-only workspace.
work=$(mktemp -d /private/tmp/prose-source.XXXXXX) || stop "Cannot create a build directory."
stage=
cleanup() {
    rm -rf -- "$work"
    if [[ -n "$stage" ]] && ! rmdir "$stage" 2>/dev/null; then
        printf 'Preserved app files in %s\n' "$stage"
    fi
}
trap cleanup EXIT
mkdir -p "$work/mac/Art" "$work/mac/tests" "$work/model"
for file in index.html mac/{build.sh,Info.plist,Boundary.m,Boundary.h} mac/*.swift mac/tests/*.swift \
        mac/Art/Mark.{icns,tiff} model/{weights,regression}.json \
        model/{tagger,suggestion,review,repetition,evidence,evidence-plus}.js; do
    [[ -f "$file" && ! -L "$file" ]] || stop "Missing or linked source file: $file"
    cp "$file" "$work/$file"
done
printf 'Building Prose Bar from source. This may take a few minutes.\n'
(cd "$work" && /bin/bash mac/build.sh --package-only) ||
    stop "The build failed. The installed app is unchanged."
built="$work/mac/build/Prose Bar.app"
verify_app "$built"

# Atomic rename keeps the previous app available even if registration fails.
cat >"$work/Register.swift" <<'SWIFT'
import Carbon
import Darwin
import Foundation

let args = CommandLine.arguments
let staged = args[1], destination = args[2], upgrading = args[3] == "1"
let url = URL(fileURLWithPath: destination, isDirectory: true) as CFURL
let mode = UInt32(upgrading ? RENAME_SWAP : RENAME_EXCL)
guard renamex_np(staged, destination, mode) == 0 else {
    perror("Could not install Prose Bar")
    exit(1)
}
let status = TISRegisterInputSource(url)
if status != noErr {
    print("Input source registration failed (OSStatus \(status)).")
    guard renamex_np(destination, staged, mode) == 0 else {
        perror("Rollback failed. Inspect the installed and preserved copies")
        exit(1)
    }
    if upgrading {
        print("The previous app was restored.")
        if TISRegisterInputSource(url) != noErr {
            print("macOS could not re-register it. Sign out and back in before using the input source.")
        }
    }
    exit(1)
}
SWIFT
swiftc -swift-version 5 "$work/Register.swift" -o "$work/register" ||
    stop "Could not build the input source registration helper. The installed app is unchanged."

mkdir -p "$methods"
stage=$(mktemp -d "$library/Prose Backup.XXXXXX") || stop "Cannot stage the app."
candidate="$stage/Prose Bar.app"
ditto "$built" "$candidate"
verify_app "$candidate"
check_destination
if (( upgrade )); then
    old=$(plutil -extract CFBundleVersion raw -o - "$target/Contents/Info.plist")
    new=$(plutil -extract CFBundleVersion raw -o - "$candidate/Contents/Info.plist")
    [[ $old =~ ^[0-9]+$ && $new =~ ^[0-9]+$ && 10#$old -le 10#$new ]] ||
        stop "The installed app is newer or has an unknown build number. It was left in place."
    printf 'Updating Prose Bar. The previous copy will be saved in %s\n' "$stage"
fi
"$work/register" "$candidate" "$target" "$upgrade" || stop "Setup was not launched."
if (( upgrade )); then
    mv "$candidate" "$stage/Prose Bar.previous" || printf 'The previous app remains at %s\n' "$candidate"
fi
printf 'Installed %s\nChoose your keyboard and permissions in System Settings. Opening setup…\n' "$target"
open "$target" --args --setup ||
    stop "Prose Bar is installed and registered. Open it from $methods to finish setup."
