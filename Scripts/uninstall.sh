#!/bin/bash
# Removes Gravity Unlocker and every file it created.
#
# Without --apply it only reports what would be deleted.
set -euo pipefail

apply=0
[[ "${1:-}" == "--apply" ]] && apply=1

app="/Applications/GravityUnlocker.app"
support="$HOME/Library/Application Support/GravityUnlocker"
logs="$HOME/Library/Logs/GravityUnlocker"
prefs="$HOME/Library/Preferences/local.gravityunlocker.plist"

# Backups may live outside the default location; report the configured one.
configured="$(defaults read local.gravityunlocker backupPath 2>/dev/null || true)"

echo "Gravity Unlocker removal plan:"
for path in "$app" "$support" "$logs" "$prefs"; do
    if [[ -e "$path" ]]; then
        echo "  remove  $path"
    else
        echo "  absent  $path"
    fi
done
if [[ -n "$configured" ]]; then
    echo "  backups $configured  (not deleted automatically: it may hold other files)"
else
    echo "  backups $HOME/Library/Application Support/GravityUnlocker/Backups"
fi
echo "  note    The login item may remain listed in System Settings until the app unregisters it."

if [[ "$apply" -ne 1 ]]; then
    echo
    echo "Dry run. Re-run with --apply to delete the items marked 'remove'."
    exit 0
fi

if pgrep -f "GravityUnlocker.app/Contents/MacOS/GravityUnlocker" >/dev/null 2>&1; then
    echo "Quitting Gravity Unlocker…"
    osascript -e 'tell application "GravityUnlocker" to quit' 2>/dev/null || true
    sleep 2
fi

# The login item is registered through SMAppService; a stale registration is
# removed from the GUI domain when present.
launchctl bootout "gui/$(id -u)/local.gravityunlocker" 2>/dev/null || true

for path in "$app" "$support" "$logs" "$prefs"; do
    [[ -e "$path" ]] && rm -rf "$path" && echo "removed $path"
done

echo "Done. Check System Settings → General → Login Items for a leftover entry."
