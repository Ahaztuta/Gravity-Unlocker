#!/bin/bash
# Full pre-release check: build, unit tests, release artefacts, launch check and
# a matrix of command-line scenarios with fault injection.
#
# It writes dist/qa/QA-REPORT.md and dist/qa/qa-report.json. A non-zero exit means
# at least one check failed; the report says which one and why.
#
# Usage: Scripts/qa.sh [--no-build] [--quick]
#   --no-build  reuse dist/ artefacts instead of rebuilding them
#   --quick     skip the slower network diagnosis
set -uo pipefail

project="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project"

build=1
quick=0
for argument in "$@"; do
    case "$argument" in
        --no-build) build=0 ;;
        --quick) quick=1 ;;
        *) echo "usage: Scripts/qa.sh [--no-build] [--quick]" >&2; exit 2 ;;
    esac
done

stamp="$(date +%Y%m%d-%H%M%S)"
out="$project/dist/qa"
logs="$out/logs-$stamp"
mkdir -p "$out"
rm -rf "$logs"
mkdir -p "$logs"
results="$logs/results.tsv"
: > "$results"
work="$(mktemp -d /tmp/gravity-qa.XXXXXX)"
fixture_root=""
cleanup() { rm -rf "$work" "${fixture_root:-/nonexistent}"; }
trap cleanup EXIT

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
app="$project/dist/GravityUnlocker.app"
cli=".build/debug/gravity"
ship="$project/dist/gravity"
profiles="$project/Sources/GravityCore/Resources/Profiles"
counter=0

now() { perl -MTime::HiRes=time -e 'printf "%.0f\n", time*1000'; }

record() { # name status milliseconds detail phase
    printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "${4//$'\t'/ }" "$5" >> "$results"
}

verdict() { # phase name status milliseconds detail
    record "$2" "$3" "$4" "$5" "$1"
    printf '[%-6s] %s — %s\n' "$3" "$2" "$5"
    if [ "$3" != "passed" ]; then failures=$((failures + 1)); fi
}
failures=0

check() { # phase name expected command...
    local phase="$1" name="$2" expected="$3"
    shift 3
    counter=$((counter + 1))
    local slug log start code ms status detail
    slug="$(printf '%s' "$name" | tr -c 'A-Za-z0-9' '-' | cut -c1-60)"
    log="$logs/$(printf '%02d' "$counter")-$slug.log"
    start="$(now)"
    "$@" >"$log" 2>&1
    code=$?
    ms=$(( $(now) - start ))
    if [ "$code" = "$expected" ]; then status=passed; else status=failed; fi
    detail="exit $code, ожидался $expected"
    verdict "$phase" "$name" "$status" "$ms" "$detail"
    if [ "$status" = "failed" ]; then
        # The tail matters: a build prints its error at the end, not the start.
        tail -n 40 "$log" | sed 's/^/         /'
        echo "         log: $log"
    fi
}

check_contains() { # phase name expected needle command...
    local phase="$1" name="$2" expected="$3" needle="$4"
    shift 4
    counter=$((counter + 1))
    local slug log start code ms status detail
    slug="$(printf '%s' "$name" | tr -c 'A-Za-z0-9' '-' | cut -c1-60)"
    log="$logs/$(printf '%02d' "$counter")-$slug.log"
    start="$(now)"
    "$@" >"$log" 2>&1
    code=$?
    ms=$(( $(now) - start ))
    if [ "$code" = "$expected" ] && grep -qF -- "$needle" "$log"; then
        status=passed; detail="exit $code, найдено «${needle}»"
    else
        status=failed; detail="exit $code (ожидался $expected), «${needle}» не найдено"
    fi
    verdict "$phase" "$name" "$status" "$ms" "$detail"
    if [ "$status" = "failed" ]; then
        tail -n 40 "$log" | sed 's/^/         /'
        echo "         log: $log"
    fi
}

echo "Gravity Unlocker QA $version"
echo "Workspace: $work"
echo

# ---------------------------------------------------------------- build / unit

check "Сборка" "swift build" 0 swift build
check "Сборка" "plutil -lint Info.plist" 0 plutil -lint Resources/Info.plist
check "Сборка" "синтаксис скриптов" 0 bash -n Scripts/qa.sh Scripts/build-release.sh Scripts/check-restore.sh Scripts/install-command.sh

counter=$((counter + 1))
unit_log="$logs/$(printf '%02d' "$counter")-swift-test.log"
unit_start="$(now)"
swift test >"$unit_log" 2>&1
unit_code=$?
unit_ms=$(( $(now) - unit_start ))
unit_count="$(grep -oE 'Test run with [0-9]+ tests passed' "$unit_log" | tail -1 | grep -oE '[0-9]+' || true)"
if [ "$unit_code" -eq 0 ] && [ -n "${unit_count:-}" ] && [ "$unit_count" -gt 0 ]; then
    verdict "Тесты" "модульные тесты ($unit_count)" passed "$unit_ms" "exit 0"
else
    verdict "Тесты" "swift test" failed "$unit_ms" "exit $unit_code; пройдено тестов: ${unit_count:-0}"
    grep -E 'failed|error:' "$unit_log" | head -5 | sed 's/^/         /'
fi

# -------------------------------------------------------------------- release

if [ "$build" -eq 1 ]; then
    check "Релиз" "сборка релиза" 0 Scripts/build-release.sh
else
    verdict "Релиз" "сборка релиза" passed 0 "пропущена (--no-build)"
fi

if [ -d "$app" ]; then
    check "Релиз" "универсальный бинарник (arm64+x86_64)" 0 \
        lipo "$app/Contents/MacOS/GravityUnlocker" -verify_arch arm64 x86_64
    check "Релиз" "подпись приложения проверяется" 0 \
        codesign --verify --deep --strict "$app"
    check "Релиз" "каталог профилей внутри пакета" 0 \
        test -f "$app/Contents/Resources/Profiles/synthetic-desktop-demo.json"
else
    verdict "Релиз" "пакет dist/GravityUnlocker.app" failed 0 "пакет не найден"
fi

dmg="$(ls "$project"/dist/GravityUnlocker-*.dmg 2>/dev/null | tail -1)"
if [ -n "${dmg:-}" ]; then
    check "Релиз" "целостность DMG" 0 hdiutil verify -quiet "$dmg"
fi
zip_file="$(ls "$project"/dist/GravityUnlocker-*-macOS.zip 2>/dev/null | tail -1)"
if [ -n "${zip_file:-}" ]; then
    check "Релиз" "целостность ZIP" 0 unzip -tq "$zip_file"
fi
tarball="$(ls "$project"/dist/GravityUnlocker-*-macOS.tar.gz 2>/dev/null | tail -1)"
if [ -n "${tarball:-}" ]; then
    check "Релиз" "содержимое TAR" 0 bash -c "tar -tzf '$tarball' | grep -q 'GravityUnlocker.app/Contents/MacOS/GravityUnlocker'"
fi

# --------------------------------------------------------------- launch check

if [ -x "$app/Contents/MacOS/GravityUnlocker" ]; then
    counter=$((counter + 1))
    launch_log="$logs/$(printf '%02d' "$counter")-launch-self-check.log"
    launch_start="$(now)"
    "$app/Contents/MacOS/GravityUnlocker" --self-check >"$launch_log" 2>&1
    launch_code=$?
    launch_ms=$(( $(now) - launch_start ))
    launch_json="$(python3 - "$launch_log" <<'PY'
import json, sys
try:
    data = json.load(open(sys.argv[1]))
except Exception:
    print("no-json"); raise SystemExit
print("ok" if data.get("passed") else "failed:" + ",".join(
    c["id"] for c in data.get("checks", []) if c["status"] == "failed"))
PY
)"
    if [ "$launch_code" -eq 0 ] && [ "$launch_json" = "ok" ]; then
        verdict "Запуск" "самопроверка запуска .app" passed "$launch_ms" "все проверки пакета пройдены"
    else
        verdict "Запуск" "самопроверка запуска .app" failed "$launch_ms" "exit $launch_code; $launch_json"
        sed -n '1,20p' "$launch_log" | sed 's/^/         /'
    fi
else
    verdict "Запуск" "самопроверка запуска .app" failed 0 "нет исполняемого файла в пакете"
fi

# ----------------------------------------------------------------- CLI matrix

if [ ! -x "$cli" ]; then
    verdict "CLI" "отладочный gravity" failed 0 "нет $cli"
else
    check_contains "CLI" "gravity version" 0 "Gravity Unlocker $version" "$cli" version

    counter=$((counter + 1))
    fixture_log="$logs/$(printf '%02d' "$counter")-selftest-fixture.log"
    fixture_start="$(now)"
    "$cli" selftest --json --keep >"$fixture_log" 2>&1
    fixture_code=$?
    fixture_ms=$(( $(now) - fixture_start ))
    fixture_root="$(python3 - "$fixture_log" <<'PY'
import json, sys
try:
    print(json.load(open(sys.argv[1])).get("workspace", ""))
except Exception:
    print("")
PY
)"
    fixture="$fixture_root/Fixture.app"
    if [ "$fixture_code" -eq 0 ] && [ -d "$fixture" ]; then
        verdict "CLI" "selftest создаёт эталонную копию" passed "$fixture_ms" "$fixture"
    else
        verdict "CLI" "selftest создаёт эталонную копию" failed "$fixture_ms" "exit $fixture_code"
        sed -n '1,15p' "$fixture_log" | sed 's/^/         /'
        fixture="$work/Fixture.app"
    fi

    backups="$work/backups"
    mkdir -p "$backups"
    if [ -d "$fixture" ]; then
        check "CLI" "scan --app" 0 "$cli" scan --app "$fixture" --json
        check "CLI" "status --app" 0 "$cli" status --app "$fixture" --profiles "$profiles" --backups "$backups" --json
        check_contains "CLI" "profiles: эталонный профиль" 0 "synthetic-desktop-demo" \
            "$cli" profiles --profiles "$profiles" --json
        check "CLI" "preflight (без опроса)" 0 "$cli" preflight --app "$fixture" --passive --json
        check "CLI" "preflight (с опросом записи)" 0 "$cli" preflight --app "$fixture" --json
        check "CLI" "apply --dry-run ничего не пишет" 0 \
            "$cli" apply --app "$fixture" --profiles "$profiles" --backups "$backups" --dry-run --json
        before="$(shasum -a 256 "$fixture/Contents/Resources/bin/language_server" | awk '{print $1}')"
        check_contains "CLI" "apply без подписи Google отказывает" 1 "Google-signed" \
            "$cli" apply --app "$fixture" --profiles "$profiles" --backups "$backups" --yes --no-relaunch

        if [ "$(shasum -a 256 "$fixture/Contents/Resources/bin/language_server" | awk '{print $1}')" = "$before" ]; then
            verdict "CLI" "после отказа файлы не изменены" passed 0 "SHA-256 совпадает"
        else
            verdict "CLI" "после отказа файлы не изменены" failed 0 "файл изменился"
        fi

        # Unknown version: same bytes, a version no profile covers.
        cp -R "$fixture" "$work/Unsupported.app"
        /usr/libexec/PlistBuddy -c 'Set :CFBundleShortVersionString 9.9.9' "$work/Unsupported.app/Contents/Info.plist" >/dev/null
        check "CLI" "нет профиля для версии → 4" 4 "$cli" preflight --app "$work/Unsupported.app" \
            --profiles "$profiles" --backups "$backups" --passive

        # Corrupted bytes: neither original nor expected checksum.
        cp -R "$fixture" "$work/Corrupt.app"
        perl -pi -e 's/gate=ineligible/gate=eligiblexx/' "$work/Corrupt.app/Contents/Resources/bin/language_server"
        check "CLI" "повреждённые файлы → 5" 5 "$cli" verify --app "$work/Corrupt.app" \
            --profiles "$profiles" --backups "$backups" --json

        # Not a bundle at all.
        cp -R "$fixture" "$work/Broken.app"
        rm "$work/Broken.app/Contents/Info.plist"
        check "CLI" "пакет без Info.plist → 1" 1 "$cli" scan --app "$work/Broken.app" --json

        # Read-only parent directory: POSIX permission, not TCC.
        mkdir -p "$work/readonly"
        cp -R "$fixture" "$work/readonly/Apply.app"
        chmod 500 "$work/readonly"
        check "CLI" "каталог только для чтения → 8" 8 "$cli" preflight --app "$work/readonly/Apply.app" \
            --profiles "$profiles" --backups "$backups" --passive
        before="$(shasum -a 256 "$work/readonly/Apply.app/Contents/Resources/bin/language_server" | awk '{print $1}')"
        check "CLI" "apply в read-only каталог → 8" 8 "$cli" apply --app "$work/readonly/Apply.app" \
            --profiles "$profiles" --backups "$backups" --yes --no-relaunch
        after="$(shasum -a 256 "$work/readonly/Apply.app/Contents/Resources/bin/language_server" | awk '{print $1}')"
        if [ "$before" = "$after" ]; then
            verdict "CLI" "read-only: файл не изменён" passed 0 "SHA-256 совпадает"
        else
            verdict "CLI" "read-only: файл не изменён" failed 0 "файл изменился"
        fi
        chmod 700 "$work/readonly"

        # Another process holds the installation lock.
        lock="$(python3 - "$fixture" <<'PY'
import hashlib, os, sys
path = os.path.abspath(sys.argv[1])
print(os.path.expanduser("~/Library/Application Support/GravityUnlocker") + "/" + hashlib.sha256(path.encode()).hexdigest() + ".lock")
PY
)"
        mkdir -p "$(dirname "$lock")"
        python3 - "$lock" <<'PY' &
import fcntl, sys, time
handle = open(sys.argv[1], "a")
fcntl.flock(handle, fcntl.LOCK_EX)
time.sleep(4)
PY
        holder=$!
        sleep 0.5
        check "CLI" "занятая блокировка → 9" 9 "$cli" apply --app "$fixture" \
            --profiles "$profiles" --backups "$backups" --yes --no-relaunch
        kill "$holder" 2>/dev/null
        wait "$holder" 2>/dev/null

        # A shell with no inherited environment behaves like a first run.
        check "CLI" "чистое окружение (env -i)" 0 \
            env -i HOME="$HOME" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
            "$project/$cli" status --app "$fixture" --profiles "$profiles" --backups "$backups" --json
    fi

    check "CLI" "logs --json" 0 "$cli" logs --json
    if [ "$quick" -eq 0 ]; then
        check "CLI" "diagnose --json" 0 "$cli" diagnose --json
    fi

    if [ -x "$ship" ]; then
        check_contains "Поставка" "dist/gravity находит свои профили" 0 "synthetic-desktop-demo" \
            "$ship" profiles --json
    else
        verdict "Поставка" "dist/gravity" failed 0 "нет $ship"
    fi
fi

# -------------------------------------------------------------------- report

if [ "$failures" -eq 0 ]; then overall="passed"; else overall="failed"; fi
QA_OS="$(sw_vers -productVersion) ($(sw_vers -buildVersion))"
QA_ARCH="$(uname -m)"
QA_CPU="$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo unknown)"
QA_SWIFT="$(swift --version 2>/dev/null | head -1)"
QA_DISK="$(df -h "$project" | tail -1 | awk '{print $4}')"
QA_VERSION="$version"
QA_STAMP="$stamp"
QA_RESULTS="$results"
QA_OUT="$out"
QA_OVERALL="$overall"
QA_FAILURES="$failures"
QA_TOTAL="$(wc -l < "$results" | tr -d ' ')"
export QA_OS QA_ARCH QA_CPU QA_SWIFT QA_DISK QA_VERSION QA_STAMP QA_RESULTS QA_OUT QA_OVERALL QA_FAILURES QA_TOTAL

python3 - <<'PY'
import json, os

rows = []
with open(os.environ["QA_RESULTS"]) as handle:
    for line in handle:
        line = line.rstrip("\n")
        if not line:
            continue
        name, status, milliseconds, detail, phase = line.split("\t")
        rows.append({"name": name, "status": status,
                     "milliseconds": int(milliseconds or 0),
                     "detail": detail, "phase": phase})

summary = {
    "total": int(os.environ["QA_TOTAL"]),
    "passed": sum(1 for row in rows if row["status"] == "passed"),
    "failed": sum(1 for row in rows if row["status"] != "passed"),
}
report = {
    "generatedAt": os.environ["QA_STAMP"],
    "product": "Gravity Unlocker",
    "version": os.environ["QA_VERSION"],
    "overall": os.environ["QA_OVERALL"],
    "machine": {
        "macOS": os.environ["QA_OS"],
        "architecture": os.environ["QA_ARCH"],
        "cpu": os.environ["QA_CPU"],
        "swift": os.environ["QA_SWIFT"],
        "freeDisk": os.environ["QA_DISK"],
    },
    "summary": summary,
    "results": rows,
    "notCovered": [
        "Применение патча к настоящему Antigravity не выполнялось: полный цикл движка проверен на синтетической копии (gravity selftest), потому что подходящего проверенного профиля для реальной сборки нет.",
        "Системный диалог TCC («Управление приложениями») нельзя нажать из скрипта: проверены логика опроса записи, текст и переход в нужную панель; сам диалог проверяется вручную.",
        "Другая машина, другой пользователь и чистая установка macOS не воспроизводятся локально; это покрывают CI-раннеры (macos-15, macos-15-intel).",
        "Полный доступ к диску намеренно не запрашивается, поэтому его отсутствие не проверяется.",
    ],
}

out = os.environ["QA_OUT"]
with open(os.path.join(out, "qa-report.json"), "w") as handle:
    json.dump(report, handle, ensure_ascii=False, indent=2)

lines = []
lines.append("# Отчёт о проверке Gravity Unlocker " + report["version"])
lines.append("")
lines.append("Сформирован: " + report["generatedAt"] + " · Итог: **" +
             ("пройдено" if report["overall"] == "passed" else "есть ошибки") + "**")
lines.append("")
lines.append("| Параметр | Значение |")
lines.append("|---|---|")
for key, value in [("macOS", "macOS"), ("architecture", "Архитектура"), ("cpu", "Процессор"),
                   ("swift", "Swift"), ("freeDisk", "Свободно на диске")]:
    lines.append("| " + value + " | " + report["machine"][key].replace("|", "\\|") + " |")
lines.append("")
lines.append("Пройдено **%d** из **%d** проверок." % (summary["passed"], summary["total"]))
lines.append("")
current = None
for row in rows:
    if row["phase"] != current:
        current = row["phase"]
        lines.append("")
        lines.append("## " + current)
        lines.append("")
        lines.append("| Проверка | Результат | мс | Комментарий |")
        lines.append("|---|---|---|---|")
    mark = "✅" if row["status"] == "passed" else "❌"
    detail = row["detail"].replace("|", "\\|")
    lines.append("| " + row["name"].replace("|", "\\|") + " | " + mark + " " + row["status"] + " | " +
                 str(row["milliseconds"]) + " | " + detail + " |")
lines.append("")
lines.append("## Что этот прогон не покрывает")
lines.append("")
for item in report["notCovered"]:
    lines.append("- " + item)
lines.append("")

with open(os.path.join(out, "QA-REPORT.md"), "w") as handle:
    handle.write("\n".join(lines) + "\n")

print("Отчёт: " + os.path.join(out, "QA-REPORT.md"))
print("JSON:  " + os.path.join(out, "qa-report.json"))
PY

echo
if [ "$failures" -eq 0 ]; then
    echo "QA: все проверки пройдены ($QA_TOTAL)."
    exit 0
else
    echo "QA: ошибок — $failures из $QA_TOTAL. Подробности в dist/qa/QA-REPORT.md."
    exit 1
fi
