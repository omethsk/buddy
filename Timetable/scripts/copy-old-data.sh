#!/bin/zsh
# Copies Timetable's data (tasks, timetable, birthdays, settings, Brain notes) from its old sandbox
# folder into ~/Library/Application Support/Timetable, which the app now uses. The old folder is left untouched.
# If macOS asks whether Terminal may access data from other apps, click Allow.
set -euo pipefail
OLD="$HOME/Library/Containers/com.osk.timetable/Data/Library/Application Support/Timetable"
OLDPREFS="$HOME/Library/Containers/com.osk.timetable/Data/Library/Preferences/com.osk.timetable.plist"
NEW="$HOME/Library/Application Support/Timetable"

pkill -x Timetable 2>/dev/null; pkill -x Buddy 2>/dev/null || true
sleep 1
if ! ls "$OLD" >/dev/null 2>&1; then
  echo "✗ Can't read the old folder yet. Click Allow if macOS asked, or run this again."
  exit 1
fi
mkdir -p "$NEW"
cp -Rp "$OLD/." "$NEW/"
# Settings: copy keys the app hasn't set yet.
if [ -f "$OLDPREFS" ]; then
  defaults import com.osk.timetable "$OLDPREFS"
fi
echo "✓ Copied $(ls "$NEW" | wc -l | tr -d ' ') items into $NEW"
python3 -c "import json;d=json.load(open('$NEW/schedule.json'));print('  tasks:',len(d.get('tasks',[])),' timetable blocks:',len(d.get('blocks',[])),' birthdays:',len(d.get('birthdays',[])))"
