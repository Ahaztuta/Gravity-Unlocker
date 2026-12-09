#!/bin/bash
# Reproduces, on this Mac, every failure mode that was reported from the field.
#
# It never touches /Applications: each scenario works on a throwaway copy of a
# pristine Antigravity taken from the verified backups, or from --app PATH.
#
#   Scripts/scenarios.sh                 # use the newest verified backup
#   Scripts/scenarios.sh --app PATH      # use a specific pristine bundle
#   Scripts/scenarios.sh --keep          # leave the work directory for inspection
#
# Exit code 0 means every scenario behaved as designed.
set -uo pipefail

project="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project"

CLI="${GRAVITY_CLI:-$project/.build/debug/gravity}"
source_app=""
keep=0
while [ $# -gt 0 ]; do
    case "$1" in
        --app) source_app="${2:-}"; shift 2 ;;
        --keep) keep=1; shift ;;
        *) echo "usage: Scripts/scenarios.sh [--app PATH] [--keep]" >&2; exit 2 ;;
    esac
done

if [ ! -x "$CLI" ]; then
    echo "Нет $CLI. Соберите: swift build" >&2
    exit 1
fi
if [ -z "$source_app" ]; then
    source_app="$(ls -d "$HOME"/Library/Application\ Support/GravityUnlocker/Backups/*/Original.app 2>/dev/null | head -1)"
fi
if [ -z "$source_app" ] || [ ! -d "$source_app" ]; then
    echo "Нет чистого клиента: не найдена проверенная копия и не указан --app." >&2
    exit 1
fi

work="$(mktemp -d /tmp/gravity-scenarios.XXXXXX)"
cleanup() { [ "$keep" -eq 1 ] && echo "Рабочая папка: $work" || rm -rf "$work"; }
trap cleanup EXIT

pass=0
fail=0
scenario() { printf '\n\033[1m%s\033[0m\n' "$*"; }
ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; pass=$((pass + 1)); }
bad()  { printf '  \033[31m✗\033[0m %s\n' "$*"; fail=$((fail + 1)); }
check() { if [ "$1" = "1" ]; then ok "$2"; else bad "$2"; fi; }

state_of() { # app [profiles]
    if [ -n "${2:-}" ]; then
        "$CLI" status --app "$1" --profiles "$2" --json 2>/dev/null |
            python3 -c 'import json,sys;print(json.load(sys.stdin)["state"])' 2>/dev/null
    else
        "$CLI" status --app "$1" --json 2>/dev/null |
            python3 -c 'import json,sys;print(json.load(sys.stdin)["state"])' 2>/dev/null
    fi
}
signature_of() {
    "$CLI" status --app "$1" --profiles "$2" --json 2>/dev/null |
        python3 -c 'import json,sys;print(json.load(sys.stdin)["signature"]["state"])' 2>/dev/null
}
# `grep -q` closes the pipe early; with `pipefail` that turns a match into a
# failed pipeline (SIGPIPE). Compare on captured text instead.
contains() { case "$1" in *"$2"*) echo 1 ;; *) echo 0 ;; esac; }
contains_ci() {
    local haystack needle
    haystack="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
    needle="$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')"
    case "$haystack" in *"$needle"*) echo 1 ;; *) echo 0 ;; esac
}
entitlement_count() {
    codesign -d --entitlements :- "$1" 2>/dev/null | grep -o '<key>[^<]*</key>' | wc -l | tr -d ' '
}
has_runtime() {
    local text
    text="$(codesign -dv --verbose=2 "$1" 2>&1)"
    case "$text" in *runtime*) echo 1 ;; *) echo 0 ;; esac
}

fresh() { # name -> path
    local target="$work/$1"
    # APFS clone: the copy shares blocks with the source, so five scenarios cost
    # megabytes instead of gigabytes on a full disk.
    cp -cR "$source_app" "$target" >/dev/null 2>&1 || ditto "$source_app" "$target" >/dev/null 2>&1
    echo "$target"
}

echo "Gravity Unlocker: сценарии отказов"
echo "Чистый клиент: $source_app"
echo "Версия: $("$CLI" version)"

# ---------------------------------------------------------------------------
scenario "1. Нормальный цикл: профиль по своей сборке, патч, подпись с entitlements"
app="$(fresh normal)"
profiles="$work/profiles-normal"
mkdir -p "$profiles"
"$CLI" profile derive --app "$app" --out "$profiles" >/dev/null 2>&1
before_state="$(state_of "$app" "$profiles")"
check "$([ "$before_state" = "ProfileAvailable" ] || [ "$before_state" = "Original" ] && echo 1 || echo 0)" "до патча клиент готов к патчу ($before_state)"
"$CLI" apply --app "$app" --profiles "$profiles" --yes --no-relaunch >/dev/null 2>&1
check "$([ "$(state_of "$app" "$profiles")" = "Modified" ] && echo 1 || echo 0)" "после патча состояние Modified"
check "$([ "$(entitlement_count "$app")" -ge 1 ] && echo 1 || echo 0)" "entitlements сохранились ($(entitlement_count "$app") ключей)"
# 1.0.15: hardened runtime must NOT be copied onto an ad-hoc signature — with it
# Electron aborts in task_name_for_pid and the patched app never starts.
check "$([ "$(has_runtime "$app")" = "0" ] && echo 1 || echo 0)" "на ad-hoc подписи нет флага hardened runtime"
check "$([ "$(entitlement_count "$app/Contents/Resources/bin/language_server")" -ge 1 ] && echo 1 || echo 0)" "у language_server тоже есть entitlements"

rm -rf "$app"
# ---------------------------------------------------------------------------
scenario "2. Профиль от другой сборки той же версии (случай из поля)"
app="$(fresh stale)"
profiles="$work/profiles-stale"
mkdir -p "$profiles"
"$CLI" profile derive --app "$app" --out "$profiles" >/dev/null 2>&1
python3 - "$profiles" <<'PY'
import glob, json, sys
path = glob.glob(sys.argv[1] + "/*.json")[0]
data = json.load(open(path))
data["targets"][0]["originalSHA256"] = "a" * 64
json.dump(data, open(path, "w"), ensure_ascii=False, indent=2)
PY
check "$([ "$(state_of "$app" "$profiles")" = "IntegrityMismatch" ] && echo 1 || echo 0)" "состояние IntegrityMismatch"
check "$([ "$(signature_of "$app" "$profiles")" = "originalGoogle" ] && echo 1 || echo 0)" "подпись клиента при этом оригинальная"
out="$("$CLI" apply --app "$app" --profiles "$profiles" --dry-run 2>&1)"
check "$(contains "$out" 'Пересобран')" "apply сам пересобрал профиль"
# The rebuilt profile is saved to the user catalogue, which is where the app
# reads it from — not to the throwaway --profiles directory.
after_state="$(state_of "$app")"
check "$([ "$after_state" = "ProfileAvailable" ] || [ "$after_state" = "Original" ] && echo 1 || echo 0)" "после пересборки клиент снова готов к патчу ($after_state)"
preflight="$("$CLI" preflight --app "$app" --profiles "$profiles" --passive 2>&1)"
check "$(contains "$preflight" 'другую сборку')" "проверка готовности объясняет причину словами"

rm -rf "$app"
# ---------------------------------------------------------------------------
scenario "3. Патч старой версией (подпись без entitlements), затем новая"
app="$(fresh oldsign)"
python3 - "$app" <<'PY'
import sys
path = sys.argv[1] + "/Contents/Resources/bin/language_server"
data = open(path, "rb").read()
open(path, "wb").write(data.replace(b"ineligible", b"inexigible"))
PY
codesign --force --sign - "$app/Contents/Resources/bin/language_server" >/dev/null 2>&1
codesign --force --sign - "$app" >/dev/null 2>&1
profiles="$work/profiles-old"
mkdir -p "$profiles"
"$CLI" profile derive --app "$app" --out "$profiles" >/dev/null 2>&1 || true
state="$(state_of "$app" "$profiles")"
check "$([ "$state" = "IntegrityMismatch" ] || [ "$state" = "Modified" ] || [ "$state" = "NoProfile" ] && echo 1 || echo 0)" "состояние распознано как изменённое ($state)"
check "$([ "$(entitlement_count "$app")" = "0" ] && echo 1 || echo 0)" "у старой подписи entitlements действительно нет"

rm -rf "$app"
# ---------------------------------------------------------------------------
scenario "4. Клиент изменён чужой программой — автоматической пересборки быть не должно"
app="$(fresh foreign)"
profiles="$work/profiles-foreign"
mkdir -p "$profiles"
# Derive from the pristine client first, then alter it — otherwise the derive
# would simply describe the alteration and the scenario would prove nothing.
"$CLI" profile derive --app "$app" --out "$profiles" >/dev/null 2>&1
python3 - "$app" <<'PY'
import sys
path = sys.argv[1] + "/Contents/Resources/bin/language_server"
data = bytearray(open(path, "rb").read())
index = data.find(b"ineligible")
data[index:index + 10] = b"eligiblxxx"
open(path, "wb").write(bytes(data))
PY
codesign --force --sign - "$app/Contents/Resources/bin/language_server" >/dev/null 2>&1
codesign --force --sign - "$app" >/dev/null 2>&1
state="$(state_of "$app" "$profiles")"
check "$([ "$state" = "IntegrityMismatch" ] || [ "$state" = "NoProfile" ] && echo 1 || echo 0)" "состояние не выдаёт изменённый клиент за оригинал ($state)"
out="$("$CLI" apply --app "$app" --profiles "$profiles" --yes --no-relaunch 2>&1)"
check "$([ "$(contains_ci "$out" 'пересобран')" = "0" ] && echo 1 || echo 0)" "пересборка не запускается для не-Google подписи"

rm -rf "$app"
# ---------------------------------------------------------------------------
scenario "5. Повторное применение не пишет ничего"
app="$(fresh idempotent)"
profiles="$work/profiles-idem"
mkdir -p "$profiles"
"$CLI" profile derive --app "$app" --out "$profiles" >/dev/null 2>&1
"$CLI" apply --app "$app" --profiles "$profiles" --yes --no-relaunch >/dev/null 2>&1
before="$(shasum -a 256 "$app/Contents/Resources/bin/language_server" | cut -d' ' -f1)"
out="$("$CLI" apply --app "$app" --profiles "$profiles" --yes --no-relaunch 2>&1)"
after="$(shasum -a 256 "$app/Contents/Resources/bin/language_server" | cut -d' ' -f1)"
check "$([ "$before" = "$after" ] && echo 1 || echo 0)" "файл не изменился"
check "$(contains_ci "$out" 'already applied')" "второй запуск сообщает, что патч уже активен"

# ---------------------------------------------------------------------------
printf '\nИтого: \033[32m%d пройдено\033[0m, ' "$pass"
if [ "$fail" -gt 0 ]; then
    printf '\033[31m%d провалено\033[0m\n' "$fail"
    exit 1
fi
printf '0 провалено\n'
