#!/usr/bin/env bash
# moodle-sync.sh — daily on zima1 (cron 06:00): every Moodle course's files -> Google Drive.
# moodle.py fetches only files not yet in $LOCAL; `rclone copy` then adds/updates in Drive
# and never deletes on its own — only files moodle.py lists as gone from Moodle get trashed; hand-made ones stay.
# On failure: Telegram DM via ~/bin/tg-notify, but only after 3 failed runs in a row
# (TAU's Moodle/DNS blips for an hour every few days and fixes itself).
set -uo pipefail
cd "$(dirname "$0")"
LOCAL="${MOODLE_LOCAL:-$HOME/tau-cli/data/moodle}"
DEST="${MOODLE_DEST:-gdrive:אוניברסיטה}"
RCLONE="${RCLONE:-$HOME/bin/rclone}"

echo "== $(date '+%F %T')"
fail=""
python3 moodle.py sync "$LOCAL" || fail="moodle.py sync exited $?"
# Upload whatever did arrive, even after a partial failure.
out=$("$RCLONE" copy "$LOCAL" "$DEST" --stats-one-line -v 2>&1) \
  || fail="${fail:+$fail; }rclone copy failed"
grep -E "Copied|ERROR" <<<"$out" || true
# Files the lecturer took off Moodle: moodle.py already moved them out of $LOCAL; drop them in Drive too
# (Drive trash, so 30 days to undo). A line that fails stays for the next run.
pruned="$LOCAL/../moodle-pruned.txt"
if [ -s "$pruned" ]; then
  left=""
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    if "$RCLONE" deletefile "$DEST/$rel" --drive-use-trash 2>/dev/null; then
      echo "trashed in Drive: $rel"
    elif [ -z "$("$RCLONE" lsf "$DEST/$rel" 2>/dev/null)" ]; then
      echo "already gone in Drive: $rel"
    else
      left+="$rel"$'\n'
    fi
  done < "$pruned"
  printf '%s' "$left" > "$pruned"
fi
# Transcripts are made by hand and live only in Drive: copy them down so the course-file tools can read them.
# One way and adds only. Keeps Drive's timestamps, so the upload above sees nothing new.
"$RCLONE" copy "$DEST" "$LOCAL" --include "*תמלול*" 2>&1 | grep -E "ERROR" || true
# Drive file ids, so the homework list can link straight to a sheet. Not worth failing the sync over.
drive_map="$LOCAL/../moodle-drive.json"
if "$RCLONE" lsjson -R --files-only "$DEST" > "$drive_map.tmp" 2>/dev/null; then
  mv "$drive_map.tmp" "$drive_map"
else
  rm -f "$drive_map.tmp"
fi
# Exam + final course grades from the student portal (another site, another login) -> portal-grades.json.
# Never costs the file sync; a failed login blocks itself (portal.py) and is reported once.
if [ -z "$fail" ] && [ ! -e "$HOME/.config/tau/portal-login-blocked" ]; then
  timeout 240 python3 portal.py grades "$LOCAL/../portal-grades.json" || echo "portal grades FAIL"
  if [ -e "$HOME/.config/tau/portal-login-blocked" ]; then
    ~/bin/tg-notify "TAU portal login failed" "Exam grades stopped updating. Fix the password, then rm ~/.config/tau/portal-login-blocked on zima1"
  fi
fi
# Telegram for every new or changed grade (gradebook, posted grade files, portal). The logic is ohad-mcp's
# grade_alert.py; the token goes through the environment, never argv.
mkdir -p "$HOME/logs"
TG_TOKEN="$(cat "$HOME/.telegram_bot_token")" TG_CHAT="${TG_CHAT:-6360233384}" \
  timeout 120 docker exec -e TG_TOKEN -e TG_CHAT ohad-mcp python grade_alert.py >> "$HOME/logs/telegram-sent.jsonl" \
  || echo "grade alert FAIL"
STREAK_FILE="$HOME/tau-cli/data/.moodle-fail-streak"
STREAK_MAX="${MOODLE_ALERT_STREAK:-3}"
if [ -n "$fail" ]; then
  n=$(( $(cat "$STREAK_FILE" 2>/dev/null || echo 0) + 1 ))
  echo "$n" > "$STREAK_FILE"
  echo "FAILED ($n in a row): $fail"
  # Alert once, when the streak first reaches the threshold - not every hour after.
  if [ "$n" -eq "$STREAK_MAX" ]; then
    ~/bin/tg-notify "Moodle → Drive failed" "$n runs in a row. Last: $fail — see ~/tau-cli/data/moodle-sync.log on zima1"
  fi
else
  rm -f "$STREAK_FILE"
fi
