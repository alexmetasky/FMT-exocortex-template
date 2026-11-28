#!/bin/bash
# test_sync_files_status.sh — WP-72: sync-files.sh must not fail silently.
#
# Observable results (not "script exited 0"):
#   1. A failed fetch records the attempt in the status file and makes
#      `--check` return failure, so a caller can report a stale inbox.
#   2. After IWE_SYNC_ALERT_AFTER failures one alert line reaches the alert
#      log — the old script produced a stderr line per run and nothing else.
#   3. A successful fetch after failures clears the streak, updates the file
#      from the remote, and logs the recovery.
#
# Runs with the system bash (3.2 on macOS): no associative arrays, no ${x,,}.

set -uo pipefail

TEMPLATE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$TEMPLATE_ROOT/roles/synchronizer/scripts/sync-files.sh"
[ -f "$SCRIPT" ] || { echo "FAIL: нет $SCRIPT" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

export IWE_SYNC_STATE_FILE="$WORK/sync-files.status"
export IWE_SYNC_ALERT_LOG="$WORK/logs/sync-files-alerts.log"
export IWE_SYNC_ALERT_AFTER=3

fail() { echo "FAIL: $*" >&2; [ -f "$WORK/err" ] && sed 's/^/  | /' "$WORK/err" >&2; exit 1; }

# --- fixture: repo with one tracked inbox file -------------------------------
mkdir -p "$WORK/repo/inbox"
(
  cd "$WORK/repo" || exit 1
  git init -q .
  git config user.email test@example.com
  git config user.name test
  git branch -m main 2>/dev/null || true
  printf 'first note\n' >inbox/fleeting-notes.md
  git add inbox/fleeting-notes.md
  git commit -qm "init"
) >/dev/null 2>&1 || fail "не удалось создать тестовый репозиторий"

# --- 1-2. unreachable remote: streak grows, alert fires once -----------------
(
  cd "$WORK/repo" || exit 1
  git remote add origin "$WORK/nowhere.git"
) >/dev/null 2>&1 || fail "не удалось добавить недоступный remote"

for attempt in 1 2 3; do
  bash "$SCRIPT" "$WORK/repo" inbox/fleeting-notes.md 2>"$WORK/err" \
    || fail "прогон $attempt: скрипт завершился ошибкой вместо мягкого выхода"
done

grep -q '^FAILS=3$' "$IWE_SYNC_STATE_FILE" 2>/dev/null \
  || fail "в статусе не 3 неудачных попытки: $(cat "$IWE_SYNC_STATE_FILE" 2>/dev/null)"
grep -q '^STATE=failing$' "$IWE_SYNC_STATE_FILE" 2>/dev/null \
  || fail "статус не помечен как failing: $(cat "$IWE_SYNC_STATE_FILE" 2>/dev/null)"

[ -f "$IWE_SYNC_ALERT_LOG" ] || fail "алерт не записан: файл $IWE_SYNC_ALERT_LOG отсутствует"
grep -q 'SYNC-FILES ALERT' "$IWE_SYNC_ALERT_LOG" \
  || fail "в алерт-логе нет строки SYNC-FILES ALERT: $(cat "$IWE_SYNC_ALERT_LOG")"

bash "$SCRIPT" --check 60 >"$WORK/check_out" 2>&1 \
  && fail "--check вернул успех при отсутствии успешной синхронизации: $(cat "$WORK/check_out")"

# --- 3. reachable remote: file updated, streak cleared, recovery logged ------
(
  cd "$WORK" || exit 1
  git init -q --bare remote.git
) >/dev/null 2>&1 || fail "не удалось создать bare-репозиторий"

(
  cd "$WORK" || exit 1
  git clone -q remote.git publisher
  cd publisher || exit 1
  git config user.email test@example.com
  git config user.name test
  git checkout -q -b main 2>/dev/null || true
  mkdir -p inbox
  printf 'second note from the bot\n' >inbox/fleeting-notes.md
  git add inbox/fleeting-notes.md
  git commit -qm "note: второе"
  git push -q origin main 2>/dev/null || git push -q -u origin main
) >/dev/null 2>&1 || fail "не удалось наполнить bare-репозиторий"

(
  cd "$WORK/repo" || exit 1
  git remote set-url origin "$WORK/remote.git"
) >/dev/null 2>&1 || fail "не удалось переключить remote на рабочий"

bash "$SCRIPT" "$WORK/repo" inbox/fleeting-notes.md >"$WORK/ok_out" 2>"$WORK/err" \
  || fail "успешный прогон завершился ошибкой"

grep -q 'second note from the bot' "$WORK/repo/inbox/fleeting-notes.md" \
  || fail "файл не обновился из remote: $(cat "$WORK/repo/inbox/fleeting-notes.md")"
grep -q '^FAILS=0$' "$IWE_SYNC_STATE_FILE" 2>/dev/null \
  || fail "счётчик неудач не сброшен: $(cat "$IWE_SYNC_STATE_FILE" 2>/dev/null)"
grep -q '^STATE=ok$' "$IWE_SYNC_STATE_FILE" 2>/dev/null \
  || fail "статус не вернулся в ok: $(cat "$IWE_SYNC_STATE_FILE" 2>/dev/null)"
grep -q 'recovered after 3 failed attempt' "$WORK/ok_out" \
  || fail "нет строки о восстановлении: $(cat "$WORK/ok_out")"

bash "$SCRIPT" --check 600 >"$WORK/check_ok" 2>&1 \
  || fail "--check не подтвердил свежесть после успешной синхронизации: $(cat "$WORK/check_ok")"

echo "PASS: sync-files.sh записывает статус, поднимает алерт после $IWE_SYNC_ALERT_AFTER сбоев и восстанавливается"
