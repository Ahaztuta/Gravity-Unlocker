#!/bin/bash
set -euo pipefail

if [[ "$#" -ne 2 ]]; then
    echo "Usage: $0 PATH_TO_GRAVITY PATH_TO_GOOGLE_SIGNED_ANTIGRAVITY_APP" >&2
    exit 2
fi

gravity="$1"
source_app="$2"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
app="$work/Antigravity.app"
backups="$work/Backups"
ditto "$source_app" "$app"

"$gravity" scan --app "$app" > "$work/scan.json"
"$gravity" backup --app "$app" --backups "$backups" > "$work/backup.json"
id="$(plutil -extract id raw -o - "$work/backup.json")"
"$gravity" backup --app "$app" --backups "$backups" > "$work/again.json"
cmp "$work/backup.json" "$work/again.json"
"$gravity" verify "$id" --backups "$backups" > "$work/verify.json"
cmp "$work/backup.json" "$work/verify.json"

if "$gravity" restore "$id" --app "$app" --backups "$backups" >/dev/null 2>&1; then
    echo "Restore unexpectedly succeeded without confirmation." >&2
    exit 1
fi

"$gravity" restore "$id" --app "$app" --backups "$backups" --yes > "$work/unchanged.json"
[[ "$(plutil -extract changed raw -o - "$work/unchanged.json")" == false ]]

printf '%s\n' 'Temporary recovery test' > "$app/Contents/temporary-recovery-test"
"$gravity" restore "$id" --app "$app" --backups "$backups" --yes > "$work/restore.json"
[[ "$(plutil -extract changed raw -o - "$work/restore.json")" == true ]]
[[ ! -e "$app/Contents/temporary-recovery-test" ]]
shopt -s nullglob
recovered=("$work"/.gravity-recovery-*/Antigravity.app/Contents/temporary-recovery-test)
[[ "${#recovered[@]}" -eq 1 && -f "${recovered[0]}" ]]
codesign --verify --deep --strict "$app"

printf '%s\n' 'Temporary corruption test' > "$backups/$id/Original.app/Contents/temporary-corruption-test"
if "$gravity" verify "$id" --backups "$backups" >/dev/null 2>&1; then
    echo "Verification unexpectedly accepted a corrupted backup." >&2
    exit 1
fi
echo "Backup, confirmation, idempotency, atomic restoration and corruption detection passed."
