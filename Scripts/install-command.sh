#!/bin/bash
# Gravity Unlocker installer.
#
# Double-click this file. It copies the application into /Applications, clears
# the quarantine flag, checks the signature and opens the app.
set -euo pipefail

SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="GravityUnlocker.app"
SOURCE="$SELF_DIR/$APP_NAME"
DEST_DIR="${GRAVITY_INSTALL_DIR:-/Applications}"
DEST="$DEST_DIR/$APP_NAME"

say() { printf '%s\n' "$*"; }
fail() {
    say ""
    say "Не удалось установить: $*"
    say ""
    say "Нажмите Enter, чтобы закрыть окно."
    read -r _ || true
    exit 1
}

say "Gravity Unlocker — установка"
say "Проприетарная лицензия: копировать и распространять нельзя."
say "Условия: LICENSE.txt рядом с установщиком."
say ""
say "============================"
say ""

# 1. macOS version
major="$(sw_vers -productVersion | cut -d. -f1)"
if [ "${major:-0}" -lt 14 ]; then
    fail "нужна macOS 14 или новее (у вас $(sw_vers -productVersion))."
fi
say "1/5  macOS $(sw_vers -productVersion) — подходит"

# 2. Source bundle
[ -d "$SOURCE" ] || fail "рядом с установщиком нет $APP_NAME."

# 3. Antigravity presence is a warning, not a blocker: the app can point to it later.
ANTIGRAVITY="/Applications/Antigravity.app"
if [ -d "$ANTIGRAVITY" ]; then
    say "2/5  Antigravity найден"
else
    say "2/5  Antigravity не найден — установите его с сайта Google и откройте Gravity Unlocker снова"
fi

# 4. Quit a running copy so the bundle can be replaced.
if pgrep -f "$APP_NAME/Contents/MacOS/GravityUnlocker" >/dev/null 2>&1; then
    say "3/5  Закрываю запущенную копию"
    osascript -e 'tell application "GravityUnlocker" to quit' >/dev/null 2>&1 || true
    sleep 2
    pkill -f "$APP_NAME/Contents/MacOS/GravityUnlocker" >/dev/null 2>&1 || true
else
    say "3/5  Запущенной копии нет"
fi

# 5. Copy. /Applications is writable for administrators; otherwise ask once.
install_app() {
    rm -rf "$DEST"
    /usr/bin/ditto "$SOURCE" "$DEST"
}
if [ -w "$DEST_DIR" ]; then
    install_app
else
    say "     Нужны права администратора для записи в $DEST_DIR"
    osascript -e "do shell script \"/usr/bin/ditto '$(printf '%s' "$SOURCE" | sed "s/'/'\\\\''/g")' '$(printf '%s' "$DEST" | sed "s/'/'\\\\''/g")'\" with administrator privileges" >/dev/null
fi
[ -d "$DEST" ] || fail "копия не появилась в $DEST_DIR."
say "4/5  Скопировано в $DEST"

# 6. Clear quarantine so Gatekeeper does not block the first launch.
/usr/bin/xattr -dr com.apple.quarantine "$DEST" >/dev/null 2>&1 || true

# 7. Signature: ad hoc by design, but it must be internally consistent.
if /usr/bin/codesign --verify --deep --strict "$DEST" >/dev/null 2>&1; then
    say "5/5  Подпись приложения в порядке"
else
    say "5/5  Предупреждение: проверка подписи не прошла"
fi

say ""
say "Готово. Открываю Gravity Unlocker."
say "Внутри: если кнопки «Пропатчить» нет — нажмите «Подготовить патч для этой версии»."
say ""
/usr/bin/open "$DEST" || fail "приложение установлено, но не открылось. Откройте его из папки «Программы»."

say "Установка завершена. Это окно можно закрыть."
