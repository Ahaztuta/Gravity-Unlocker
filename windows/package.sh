#!/bin/bash
# Builds the ready-to-run Windows folder and its archive.
#
# File names are ASCII on purpose: a Cyrillic name in a zip is a needless risk on
# a machine we cannot test. Russian lives in the instructions and the launchers.
set -euo pipefail
cd "$(dirname "$0")"
./build.sh

NAME="GravityUnlocker-Windows"
OUT="dist/$NAME"
rm -rf "$OUT" "dist/$NAME.zip"
mkdir -p "$OUT/Profiles"

cp dist/windows/gravity-windows-amd64.exe "$OUT/gravity.exe"
cp dist/windows/gravity-windows-arm64.exe "$OUT/gravity-arm64.exe"
cp ../Sources/GravityCore/Resources/Profiles/*.json "$OUT/Profiles/" 2>/dev/null || true
cp dist/windows/SHA256SUMS "$OUT/SHA256SUMS.txt" 2>/dev/null || true
cp READ-ME.txt "$OUT/READ-ME.txt"

# The launchers live in launchers/ so CI and this script ship the same files.
cp launchers/*.bat "$OUT/"

python3 - "$OUT" "dist/$NAME.zip" <<'PY'
import os, sys, zipfile
source, target = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(target, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
    for root, dirs, files in os.walk(source):
        dirs.sort(); files.sort()
        for name in files:
            path = os.path.join(root, name)
            arcname = os.path.relpath(path, os.path.dirname(source))
            info = zipfile.ZipInfo.from_file(path, arcname)
            info.compress_type = zipfile.ZIP_DEFLATED
            with open(path, 'rb') as handle:
                archive.writestr(info, handle.read())
print("zip written:", target)
PY

( cd dist && shasum -a 256 "$NAME.zip" > "$NAME.zip.sha256" )
echo
echo "Готово: dist/$NAME.zip"
cat "dist/$NAME.zip.sha256"
ls -1 "$OUT"
