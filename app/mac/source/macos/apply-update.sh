#!/bin/bash
# Replaces the installed MiniServe.app with a new build in place (VS Code-style
# "restart to update"), then checks that the new build really starts.
# If it does not confirm startup in time, the previous app is put back and reopened.
#
# Usage: apply-update.sh <old-pid> <installed-app> <new-app> <support-dir> <new-build-id>
# Started by MiniServe just before it quits; runs on its own after the app exits.
set -u
pid="$1" cur="$2" new="$3" support="$4" build="$5"
wait_steps="${MINISERVE_UPDATE_WAIT:-120}"   # × 0.5 s for the startup confirmation
mkdir -p "$support/previous"
exec >>"$support/update.log" 2>&1
echo "$(date '+%F %T') update to $build"

# 1. Wait for the running app to quit (up to 60 s).
for _ in $(seq 1 300); do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
if kill -0 "$pid" 2>/dev/null; then echo "old app did not quit; update cancelled"; exit 1; fi

stage="$(dirname "$cur")/.MiniServe-update-$$.app"
previous="$support/previous/MiniServe.app"
reopen() { open "$cur"; }

# 2. Verify and stage the new build next to the installed app.
if ! codesign --verify --deep --strict "$new"; then echo "signature check failed"; reopen; exit 1; fi
rm -rf "$stage"
if ! ditto "$new" "$stage"; then echo "copy failed"; rm -rf "$stage"; reopen; exit 1; fi

# 3. Swap: installed app -> previous/, staged build -> installed path.
rm -rf "$previous.old"
[ -e "$previous" ] && mv "$previous" "$previous.old"
if ! mv "$cur" "$previous"; then
  echo "cannot move installed app (permissions?)"
  rm -rf "$stage"; [ -e "$previous.old" ] && mv "$previous.old" "$previous"; reopen; exit 1
fi
mv "$stage" "$cur"
rm -rf "$previous.old"

# 4. Open the new build and wait for its startup receipt.
receipt="$support/receipt-$$.json"; token="$(uuidgen)"; rm -f "$receipt"
open --env "MINISERVE_LAUNCH_RECEIPT=$receipt" --env "MINISERVE_LAUNCH_TOKEN=$token" "$cur"
for _ in $(seq 1 "$wait_steps"); do
  if grep -q "$token" "$receipt" 2>/dev/null; then echo "update ok"; rm -f "$receipt"; exit 0; fi
  sleep 0.5
done

# 5. No confirmation: roll back and remember not to offer this build again.
echo "new build did not confirm startup; rolling back"
echo "$build" >> "$support/blocked-builds.txt"
osascript -e 'tell application id "local.miniserve.app" to quit' >/dev/null 2>&1
sleep 2
pkill -f "$cur/Contents/MacOS/MiniServe" >/dev/null 2>&1
sleep 1
failed="$support/failed-$$.app"
mv "$cur" "$failed" && mv "$previous" "$cur"
rm -rf "$failed" "$receipt"
reopen
exit 1
