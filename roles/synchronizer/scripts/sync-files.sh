#!/bin/bash
# sync-files.sh — targeted update of files from the remote
#
# Usage:
#   sync-files.sh <repo-path> <file1> [file2] ...
#   sync-files.sh --status                    # print recorded sync state
#   sync-files.sh --check [max_age_seconds]   # exit 1 when the last successful
#                                             # sync is older than max_age
#                                             # (default 3600)
#
# Examples:
#   sync-files.sh ~/IWE/DS-strategy inbox/fleeting-notes.md
#   sync-files.sh ~/IWE/DS-strategy inbox/fleeting-notes.md inbox/captures.md
#   sync-files.sh --check 600
#
# The script does a git fetch and updates ONLY the specified files,
# leaving other local changes untouched.
#
# Failure accounting (WP-72): a failed fetch used to be one stderr line that
# nobody reads — the inbox could stay frozen for days without a signal. The
# script now records the outcome in a status file and, after
# IWE_SYNC_ALERT_AFTER consecutive failures (default 3), raises one alert per
# streak (stderr + alert log). Recovery is logged too. `--check` turns the
# same state into an exit code, so Day Open (or any caller) can report a
# stale inbox instead of hoping somebody opens the log.

set -euo pipefail

# Runtime dir: cron does not inherit ~/.iwe-paths (issue #984/#1303), so the
# workspace location is derived here and IWE_RUNTIME only overrides it.
RUNTIME_DIR="${IWE_RUNTIME:-${IWE_WORKSPACE:-$HOME/IWE}/.iwe-runtime}"
STATE_FILE="${IWE_SYNC_STATE_FILE:-$RUNTIME_DIR/sync-files.status}"
ALERT_AFTER="${IWE_SYNC_ALERT_AFTER:-3}"
ALERT_LOG="${IWE_SYNC_ALERT_LOG:-$RUNTIME_DIR/logs/sync-files-alerts.log}"

now_epoch() { date +%s; }

human_age() {
  local age="$1"
  if [ "$age" -lt 120 ]; then
    printf '%s сек' "$age"
  elif [ "$age" -lt 7200 ]; then
    printf '%s мин' "$((age / 60))"
  elif [ "$age" -lt 172800 ]; then
    printf '%s ч' "$((age / 3600))"
  else
    printf '%s дн' "$((age / 86400))"
  fi
}

read_state() {
  STATE="ok"
  FAILS=0
  LAST_OK=""
  LAST_FAIL=""
  LAST_ERROR=""
  [ -f "$STATE_FILE" ] || return 0
  # shellcheck disable=SC1090
  . "$STATE_FILE" 2>/dev/null || true
}

write_state() {
  local dir
  dir=$(dirname "$STATE_FILE")
  if ! mkdir -p "$dir" 2>/dev/null; then
    echo "$(date '+%Y-%m-%d %H:%M:%S') [sync-files] WARNING: каталог состояния недоступен: $dir — состояние не записано" >&2
    return 0
  fi
  # The last_error value is stored quoted so the file stays sourceable even
  # when git's message contains spaces or glob characters.
  if {
    printf 'STATE=%s\n' "$STATE"
    printf 'FAILS=%s\n' "$FAILS"
    printf 'LAST_OK=%s\n' "${LAST_OK:-}"
    printf 'LAST_FAIL=%s\n' "${LAST_FAIL:-}"
    printf 'LAST_ERROR=%s\n' "$(printf '%q' "$LAST_ERROR")"
  } >"$STATE_FILE.tmp" 2>/dev/null && mv "$STATE_FILE.tmp" "$STATE_FILE" 2>/dev/null; then
    return 0
  fi
  rm -f "$STATE_FILE.tmp" 2>/dev/null || true
  echo "$(date '+%Y-%m-%d %H:%M:%S') [sync-files] WARNING: не удалось записать состояние в $STATE_FILE" >&2
  return 0
}

record_failure() {
  local reason="$1"
  read_state
  FAILS=$((FAILS + 1))
  LAST_FAIL=$(now_epoch)
  LAST_ERROR="$reason"
  STATE="failing"
  write_state

  echo "$(date '+%Y-%m-%d %H:%M:%S') [sync-files] fetch failed (${reason}); попытка ${FAILS} подряд" >&2

  if [ "$FAILS" -ge "$ALERT_AFTER" ]; then
    local since="никогда"
    if [ -n "${LAST_OK:-}" ]; then
      since="$(human_age "$(( $(now_epoch) - LAST_OK ))") назад"
    fi
    local message="SYNC-FILES ALERT: файлы inbox не обновляются, ${FAILS} неудачных попыток подряд. Последняя успешная синхронизация: ${since}. Состояние: ${STATE_FILE}"
    echo "$(date '+%Y-%m-%d %H:%M:%S') ${message}" >&2
    mkdir -p "$(dirname "$ALERT_LOG")" 2>/dev/null || true
    echo "$(date '+%Y-%m-%d %H:%M:%S') ${message}" >>"$ALERT_LOG" 2>/dev/null || true
  fi
}

record_success() {
  local recovered_from=0
  read_state
  recovered_from="$FAILS"
  STATE="ok"
  FAILS=0
  LAST_OK=$(now_epoch)
  LAST_ERROR=""
  write_state
  if [ "$recovered_from" -gt 0 ]; then
    echo "$(date '+%Y-%m-%d %H:%M:%S') [sync-files] recovered after ${recovered_from} failed attempt(s)"
  fi
}

print_status() {
  read_state
  echo "state:    ${STATE}"
  echo "fails:    ${FAILS}"
  if [ -n "${LAST_OK:-}" ]; then
    echo "last_ok:  $(date -d "@${LAST_OK}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date -r "${LAST_OK}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo "${LAST_OK}") ($(human_age "$(( $(now_epoch) - LAST_OK ))") назад)"
  else
    echo "last_ok:  (нет записи)"
  fi
  if [ -n "${LAST_FAIL:-}" ]; then
    echo "last_fail: $(date -d "@${LAST_FAIL}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date -r "${LAST_FAIL}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo "${LAST_FAIL}")"
  fi
  if [ -n "${LAST_ERROR:-}" ]; then
    echo "last_error: ${LAST_ERROR}"
  fi
  echo "file:     ${STATE_FILE}"
}

check_freshness() {
  local max_age="${1:-3600}"
  read_state
  if [ -z "${LAST_OK:-}" ]; then
    echo "[sync-files] STALE: успешной синхронизации ещё не было (${LAST_ERROR:-нет данных})" >&2
    return 1
  fi
  local age
  age=$(( $(now_epoch) - LAST_OK ))
  if [ "$age" -gt "$max_age" ]; then
    echo "[sync-files] STALE: последняя успешная синхронизация $(human_age "$age") назад (порог $(human_age "$max_age")), неудачных попыток подряд: ${FAILS}${LAST_ERROR:+, причина: ${LAST_ERROR}}" >&2
    return 1
  fi
  echo "[sync-files] ok: последняя успешная синхронизация $(human_age "$age") назад"
  return 0
}

case "${1:-}" in
  --status)
    print_status
    exit 0
    ;;
  --check)
    check_freshness "${2:-3600}" || exit 1
    exit 0
    ;;
  --help | -h)
    sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'
    exit 0
    ;;
esac

REPO_PATH="${1:?Ошибка: укажи путь к репозиторию}"
shift

if [ $# -eq 0 ]; then
  echo "Ошибка: укажи хотя бы один файл для синхронизации" >&2
  exit 1
fi

cd "$REPO_PATH"

BRANCH=$(git rev-parse --abbrev-ref HEAD)
REMOTE="origin"

# Fetch only (no merge, no pull)
if ! FETCH_ERROR=$(git fetch "$REMOTE" "$BRANCH" --quiet 2>&1); then
  FETCH_ERROR=$(printf '%s' "${FETCH_ERROR:-offline}" | tr '\n' ' ' | cut -c1-200)
  record_failure "${FETCH_ERROR:-offline}"
  exit 0
fi

SYNCED=0
for FILE in "$@"; do
  if git cat-file -e "${REMOTE}/${BRANCH}:${FILE}" 2>/dev/null; then
    LOCAL_HASH=$(git hash-object "$FILE" 2>/dev/null || echo "none")
    REMOTE_HASH=$(git rev-parse "${REMOTE}/${BRANCH}:${FILE}" 2>/dev/null || echo "none")

    if [ "$LOCAL_HASH" != "$REMOTE_HASH" ]; then
      git checkout "${REMOTE}/${BRANCH}" -- "$FILE"
      SYNCED=$((SYNCED + 1))
      echo "$(date '+%Y-%m-%d %H:%M:%S') [sync-files] updated: $FILE"
    fi
  else
    echo "$(date '+%Y-%m-%d %H:%M:%S') [sync-files] skip: $FILE (not in remote)" >&2
  fi
done

record_success

if [ "$SYNCED" -gt 0 ]; then
  echo "$(date '+%Y-%m-%d %H:%M:%S') [sync-files] synced $SYNCED file(s)"
fi
