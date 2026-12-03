#!/bin/bash
# Builds the ready-to-run Windows folder and its archive.
set -euo pipefail
cd "$(dirname "$0")"
./build.sh

NAME="GravityUnlocker-Windows"
OUT="dist/$NAME"
rm -rf "$OUT"
mkdir -p "$OUT/Profiles"

cp dist/windows/gravity-windows-amd64.exe "$OUT/gravity.exe"
cp dist/windows/gravity-windows-arm64.exe "$OUT/gravity-arm64.exe"
cp ../Sources/GravityCore/Resources/Profiles/*.json "$OUT/Profiles/" 2>/dev/null || true
cp dist/windows/SHA256SUMS "$OUT/SHA256SUMS.txt" 2>/dev/null || true

# Launchers. CRLF line endings, code page 65001 so Cyrillic text is readable.
write_bat() {
    local file="$1"; shift
    printf '%s\r\n' "$@" > "$OUT/$file"
}
write_bat "Запустить панель.bat" \
    '@echo off' \
    'chcp 65001 >nul' \
    'cd /d "%~dp0"' \
    'echo Gravity Unlocker для Windows' \
    'echo.' \
    'if not "%~1"=="" (' \
    '  echo Дополнительный путь: %~1' \
    '  gravity.exe ui --roots "%~1"' \
    ') else (' \
    '  gravity.exe ui' \
    ')' \
    'if errorlevel 1 pause'

write_bat "Запустить панель от администратора.bat" \
    '@echo off' \
    'chcp 65001 >nul' \
    'cd /d "%~dp0"' \
    'powershell -NoProfile -Command "Start-Process -FilePath ''%~dp0gravity.exe'' -ArgumentList ''ui'' -Verb RunAs"' \
    'if errorlevel 1 pause'

write_bat "Диагностика.bat" \
    '@echo off' \
    'chcp 65001 >nul' \
    'cd /d "%~dp0"' \
    'set REPORT=%~dp0diagnostics.txt' \
    'echo Gravity Unlocker: самопроверка > "%REPORT%"' \
    'gravity.exe selftest >> "%REPORT%" 2>&1' \
    'echo. >> "%REPORT%"' \
    'echo ---- профили ---- >> "%REPORT%"' \
    'gravity.exe profiles >> "%REPORT%" 2>&1' \
    'echo. >> "%REPORT%"' \
    'echo ---- установки ---- >> "%REPORT%"' \
    'gravity.exe scan >> "%REPORT%" 2>&1' \
    'notepad "%REPORT%"'

cp "ПРОЧТИ-МЕНЯ.txt" "$OUT/" 2>/dev/null || true

( cd dist && rm -f "$NAME.zip" && ditto -c -k --sequesterRsrc --keepParent "$NAME" "$NAME.zip" \
  && shasum -a 256 "$NAME.zip" > "$NAME.zip.sha256" )

echo
echo "Готово: dist/$NAME.zip"
cat "dist/$NAME.zip.sha256"
ls -1 "$OUT"
