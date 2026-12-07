#!/bin/bash
# Builds the universal Gravity Unlocker.app and gravity CLI, a DMG, and the
# SHA-256 of every release artefact.
#
# Signing: uses $GRAVITY_CODESIGN_IDENTITY when it is set. Without it every
# binary is signed ad hoc, and the build is explicitly marked as a test build
# that is not ready for public distribution.
set -euo pipefail

project="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project"

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
dist="$project/dist"
app="$dist/GravityUnlocker.app"
image="$dist/GravityUnlocker-$version.dmg"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT

echo "Gravity Unlocker $version"

for arch in arm64 x86_64; do
    for target in GravityUnlocker gravity antipatch; do
        swift build -c release --arch "$arch" --product "$target"
    done
done

mkdir -p "$stage/GravityUnlocker.app/Contents/MacOS" "$stage/GravityUnlocker.app/Contents/Resources" "$dist"
contents="$stage/GravityUnlocker.app/Contents"
cp Resources/Info.plist "$contents/Info.plist"
cp Resources/Icon/GravityUnlocker.icns "$contents/Resources/GravityUnlocker.icns"

for target in GravityUnlocker gravity antipatch; do
    lipo -create ".build/arm64-apple-macosx/release/$target" \
        ".build/x86_64-apple-macosx/release/$target" -output "$contents/MacOS/$target"
    lipo "$contents/MacOS/$target" -verify_arch arm64 x86_64
done

# The compatibility catalogue ships twice on purpose: the SwiftPM resource
# bundle is what `Bundle.module` looks for, and the plain folder is what an
# administrator can inspect or point `--profiles` at.
cp -R ".build/arm64-apple-macosx/release/GravityUnlocker_GravityCore.bundle" "$contents/Resources/"
cp -R Sources/GravityCore/Resources/Profiles "$contents/Resources/Profiles"
if [[ ! -d "$contents/Resources/GravityUnlocker_GravityCore.bundle/Profiles" ]]; then
    echo "The SwiftPM resource bundle is missing from the app; refusing to build." >&2
    exit 1
fi
count="$(find "$contents/Resources/Profiles" -name '*.json' | wc -l | tr -d ' ')"
if [[ "$count" == "0" ]]; then
    echo "The compatibility catalogue is empty; refusing to build a release." >&2
    exit 1
fi
echo "Profiles in the bundle: $count"

identity="${GRAVITY_CODESIGN_IDENTITY:--}"
if [[ "$identity" == "-" ]]; then
    echo "WARNING: no Developer ID configured. Signing ad hoc; this build is a TEST BUILD." >&2
fi
codesign --force --options runtime --sign "$identity" "$contents/MacOS/gravity"
codesign --force --options runtime --sign "$identity" "$contents/MacOS/antipatch"
codesign --force --options runtime --sign "$identity" "$stage/GravityUnlocker.app"
codesign --verify --deep --strict "$stage/GravityUnlocker.app"

mkdir -p "$stage/image"
ditto "$stage/GravityUnlocker.app" "$stage/image/GravityUnlocker.app"
ln -s /Applications "$stage/image/Applications"
installer="Установить Gravity Unlocker.command"
cp Scripts/install-command.sh "$stage/image/$installer"
chmod 0755 "$stage/image/$installer"
cp Scripts/install-command.sh "$dist/$installer"
chmod 0755 "$dist/$installer"
cp "КАК-УСТАНОВИТЬ.md" "$stage/image/КАК-УСТАНОВИТЬ.md"
cp "КАК-УСТАНОВИТЬ.md" "$dist/КАК-УСТАНОВИТЬ.md"
# The licence travels with the build: a recipient must be able to read the terms
# they are accepting without visiting the repository.
cp LICENSE "$stage/image/LICENSE.txt"
cp LICENSE "$dist/LICENSE.txt"
cp "ЛИЦЕНЗИЯ.md" "$stage/image/ЛИЦЕНЗИЯ.md"
cp "ЛИЦЕНЗИЯ.md" "$dist/ЛИЦЕНЗИЯ.md"
hdiutil create -quiet -volname "Gravity Unlocker" -srcfolder "$stage/image" -format UDZO "$stage/GravityUnlocker.dmg"
hdiutil verify -quiet "$stage/GravityUnlocker.dmg"

# The CLI is also published on its own, outside the bundle.
cp "$contents/MacOS/gravity" "$dist/gravity"
chmod 0755 "$dist/gravity"
cp "$contents/MacOS/antipatch" "$dist/antipatch"
chmod 0755 "$dist/antipatch"
cp -R Sources/GravityCore/Resources/Profiles "$dist/Profiles"

if [[ -d "$app" ]]; then mv "$app" "$stage/PreviousGravityUnlocker.app"; fi
mv "$stage/GravityUnlocker.app" "$app"
mv -f "$stage/GravityUnlocker.dmg" "$image"

notes="$dist/SIGNING.txt"
{
    echo "Gravity Unlocker $version"
    echo "Identity: $identity"
    if [[ "$identity" == "-" ]]; then
        echo "Status: ad hoc signature. NOT notarised and NOT ready for public distribution."
        echo "Universal binary: arm64 + x86_64."
    else
        echo "Status: signed with $identity."
        echo "Notarisation is performed separately with: xcrun notarytool submit"
    fi
} > "$notes"

# A single folder, zipped, is what a person actually forwards to someone else.
folder="$stage/package/GravityUnlocker-$version"
mkdir -p "$folder"
ditto "$app" "$folder/GravityUnlocker.app"
cp "$dist/Установить Gravity Unlocker.command" "$folder/"
chmod 0755 "$folder/Установить Gravity Unlocker.command"
cp "$dist/antipatch" "$folder/antipatch"
chmod 0755 "$folder/antipatch"
cp "КАК-УСТАНОВИТЬ.md" "$folder/"
chmod 0644 "$folder/КАК-УСТАНОВИТЬ.md"
cp LICENSE "$folder/LICENSE.txt"
chmod 0644 "$folder/LICENSE.txt"
cp "ЛИЦЕНЗИЯ.md" "$folder/ЛИЦЕНЗИЯ.md"
chmod 0644 "$folder/ЛИЦЕНЗИЯ.md"
rm -f "$dist/GravityUnlocker-$version-macOS.zip" "$dist/GravityUnlocker-$version-macOS.tar.gz"
# `ditto -c -k` writes raw non-UTF-8 names and a __MACOSX sidecar, which turns
# the Russian file names into mojibake in every non-Apple unarchiver. Python's
# zipfile sets the UTF-8 flag and keeps the executable bit on the installer.
python3 - "$folder" "$dist/GravityUnlocker-$version-macOS.zip" <<'PY'
import os, stat, sys, zipfile

source, destination = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(destination, "w", zipfile.ZIP_DEFLATED) as archive:
    for root, directories, files in os.walk(source):
        directories.sort()
        for name in sorted(files):
            path = os.path.join(root, name)
            relative = os.path.relpath(path, os.path.dirname(source))
            info = zipfile.ZipInfo.from_file(path, relative)
            mode = os.stat(path).st_mode & 0xFFFF
            info.external_attr = mode << 16
            info.compress_type = zipfile.ZIP_DEFLATED
            with open(path, "rb") as handle:
                archive.writestr(info, handle.read())
PY
# tar keeps the executables' permission bits and the bundle layout; it is the
# format that survives every mail client and chat without question.
( cd "$stage/package" && tar -czf "$dist/GravityUnlocker-$version-macOS.tar.gz" "GravityUnlocker-$version" )

(
    cd "$dist"
    shasum -a 256 "GravityUnlocker-$version.dmg" "GravityUnlocker-$version-macOS.zip" \
        "GravityUnlocker-$version-macOS.tar.gz" gravity antipatch > SHA256SUMS
)
cat "$notes"
echo
cat "$dist/SHA256SUMS"
