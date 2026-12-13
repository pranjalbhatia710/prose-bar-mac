#!/bin/bash
# Build on an Apple silicon Mac. Only the maintainer needs developer tools.
set -euo pipefail
unset CDPATH
cd -P -- "$(dirname "$0")/.."
[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] || {
    echo 'Build this image on an Apple silicon Mac.' >&2
    exit 1
}
payload="mac/build/Prose Bar.app"
info="$payload/Contents/Info.plist"
[[ -d "$payload" && ! -L "$payload" && -x "$payload/Contents/MacOS/ProseBar" ]] || {
    echo 'Missing mac/build/Prose Bar.app. Run bash mac/build.sh first.' >&2
    exit 1
}
codesign --verify --strict --deep "$payload"
lipo "$payload/Contents/MacOS/ProseBar" -verify_arch arm64
version=$(plutil -extract CFBundleShortVersionString raw -o - "$info")
build=$(plutil -extract CFBundleVersion raw -o - "$info")
[[ $version =~ ^[0-9]+([.][0-9]+)*$ && $build =~ ^[0-9]+$ ]]
[[ $(plutil -extract CFBundleIdentifier raw -o - "$info") == local.fieldnotes.inputmethod.ProseBar ]]
digest=$(shasum -a 256 "$payload/Contents/MacOS/ProseBar" | awk '{print $1}')
[[ $digest =~ ^[0-9a-f]{64}$ ]]

mkdir -p dist
stage=$(mktemp -d dist/.dmg.XXXXXX)
trap 'rm -rf -- "$stage"' EXIT
app="$stage/image/Install Prose.app"
mkdir -p "$app/Contents/"{MacOS,Resources,Helpers}
ditto "$payload" "$app/Contents/Helpers/Prose Bar.app"
cp "$payload/Contents/Resources/Prose.icns" "$app/Contents/Resources/Prose.icns"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Install Prose</string>
<key>CFBundleIdentifier</key><string>local.fieldnotes.ProseBarInstaller</string>
<key>CFBundleIconFile</key><string>Prose.icns</string>
<key>CFBundleExecutable</key><string>ProseInstaller</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>$build</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>ProseExecutableSHA256</key><string>$digest</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -O -target arm64-apple-macosx14.0 \
    packaging/Installer.swift packaging/Install.swift packaging/Check.swift packaging/LaunchCheck.swift mac/tests/SystemCheck.swift \
    -o "$app/Contents/MacOS/ProseInstaller"
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
hdiutil create -quiet -volname 'Install Prose' -fs HFS+ -format UDZO \
    -srcfolder "$stage/image" "$stage/Prose-Bar.dmg"
(cd "$stage" && shasum -a 256 Prose-Bar.dmg > Prose-Bar.dmg.sha256)
mv "$stage/Prose-Bar.dmg" "$stage/Prose-Bar.dmg.sha256" dist/
echo 'Created dist/Prose-Bar.dmg and dist/Prose-Bar.dmg.sha256 (ad hoc signed apps).'
