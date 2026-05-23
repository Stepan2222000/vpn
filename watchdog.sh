#!/usr/bin/env bash
# watchdog.sh — runs DETACHED after a config reload. If connectivity through the
# tunnel does not stay healthy, it reloads the backup config so the operator
# (and Claude, whose api.anthropic.com traffic is routed via PROXY) comes back.
#
# Usage: watchdog.sh <backup_runtime_yaml> <sock> <window_sec> <log>
set -u
BACKUP="$1"; SOCK="$2"; WINDOW="${3:-45}"; LOG="${4:-/tmp/verge-watchdog.log}"

ts(){ date +%H:%M:%S; }
reload(){ curl -s --unix-socket "$SOCK" -X PUT \
  'http://localhost/configs?force=true' \
  -H 'Content-Type: application/json' -d "{\"path\":\"$1\"}" ; }
# Healthy == we get ANY HTTP response from api.anthropic.com (routed via PROXY).
alive(){ curl -s -m 5 -o /dev/null "https://api.anthropic.com/v1/messages"; }

echo "[$(ts)] watchdog start: guard ${WINDOW}s, backup=$BACKUP" >>"$LOG"
deadline=$((SECONDS + WINDOW)); fails=0
while [ "$SECONDS" -lt "$deadline" ]; do
  sleep 3
  if alive; then
    fails=0
  else
    fails=$((fails + 1))
    echo "[$(ts)] connectivity FAIL #$fails" >>"$LOG"
  fi
  if [ "$fails" -ge 3 ]; then
    echo "[$(ts)] ROLLING BACK -> $BACKUP" >>"$LOG"
    reload "$BACKUP" >>"$LOG" 2>&1
    echo "" >>"$LOG"; echo "[$(ts)] rollback issued, exiting" >>"$LOG"
    exit 1
  fi
done
echo "[$(ts)] stable for ${WINDOW}s, no rollback needed" >>"$LOG"
