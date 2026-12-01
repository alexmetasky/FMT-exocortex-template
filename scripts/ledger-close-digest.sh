#!/usr/bin/env bash
# ledger-close-digest.sh <YYYY-MM-DD> [options]
#
# Writes the Day Close `facts_digest` event into the machine ledger
# (machine/ledger/day/YYYY/MM/day-YYYY-MM-DD.yaml) through ledger-append.sh.
#
# Why the script exists: Day Close has always produced these numbers — commits,
# participation time, closed/opened WPs, flow — but nothing ever wrote them to
# the ledger. The protocol had no step for it, so the event appeared only when a
# human remembered to call ledger-append.sh by hand (30.11 and 01.12 both needed
# a manual backfill). day-open-pipeline.sh reads that event as its "Day Close
# done" signal: without it the next morning's automatic Day Open defers with
# code 7. This script makes the write one deterministic, idempotent call.
#
# Numbers: commits and participation are computed when not passed explicitly;
# flow, opened/closed WPs and the note are the caller's (agent's) numbers,
# because they come from the Day Close synthesis, not from git.
#
# Idempotent: appends with --dedup-by-kind-and-date, so a retry on the same date
# is a no-op instead of a duplicate event.
#
# Usage:
#   ledger-close-digest.sh 2026-12-01 --commits 37 --participation-min 389 \
#       --flow 0.6 --opened 1 --closed 0 --note "сессия W49 проведена"
#   ledger-close-digest.sh 2026-12-01 --dry-run          # print, do not write
#
# Options:
#   --commits N            commits for the day (default: counted in git repos)
#   --participation-min N  participation minutes (default: WakaTime seconds / 60)
#   --flow X               flow multiplier, e.g. 0.6 (default: null = not computed)
#   --opened N             WPs opened that day (default: null)
#   --closed N             WPs closed that day (default: null)
#   --strategy-day         mark the day as a strategy day (no DayPlan)
#   --note TEXT            free-form note stored with the event
#   --dry-run              print the payload and exit without writing
#   -h|--help              this text
#
# Exit: 0 written or already present (dedup), 1 usage/env error, 2 ledger write failed.
set -euo pipefail

SCRIPT_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LEDGER_APPEND="$SCRIPT_HOME/ledger-append.sh"
WORKSPACE="${IWE_WORKSPACE:-$HOME/IWE}"
GOV="${IWE_GOVERNANCE_REPO:-$WORKSPACE/DS-strategy}"
TZ_NAME="${IWE_TIMEZONE:-Europe/Moscow}"

usage() { sed -n '3,40p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

DATE=""
COMMITS=""
PARTICIPATION_MIN=""
FLOW="null"
OPENED="null"
CLOSED="null"
STRATEGY_DAY="false"
NOTE=""
DRY_RUN=0

while [ $# -gt 0 ]; do
  case "$1" in
    --commits)           COMMITS="${2:?--commits needs a value}"; shift 2 ;;
    --participation-min) PARTICIPATION_MIN="${2:?--participation-min needs a value}"; shift 2 ;;
    --flow)              FLOW="${2:?--flow needs a value}"; shift 2 ;;
    --opened)            OPENED="${2:?--opened needs a value}"; shift 2 ;;
    --closed)            CLOSED="${2:?--closed needs a value}"; shift 2 ;;
    --strategy-day)      STRATEGY_DAY="true"; shift ;;
    --note)              NOTE="${2:-}"; shift 2 ;;
    --dry-run)           DRY_RUN=1; shift ;;
    -h|--help)           usage; exit 0 ;;
    -[0-9]*)             ;; # not ours
    -*)                  echo "ERROR: unknown option $1" >&2; usage >&2; exit 1 ;;
    *)                   [ -z "$DATE" ] || { echo "ERROR: date given twice ($DATE, $1)" >&2; exit 1; }; DATE="$1"; shift ;;
  esac
done

[ -n "$DATE" ] || { echo "ERROR: <YYYY-MM-DD> is required" >&2; usage >&2; exit 1; }
case "$DATE" in
  [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;;
  *) echo "ERROR: date must be YYYY-MM-DD, got '$DATE'" >&2; exit 1 ;;
esac
[ -x "$LEDGER_APPEND" ] || [ -f "$LEDGER_APPEND" ] || { echo "ERROR: ledger-append.sh not found next to this script" >&2; exit 1; }

# Day window in the installation timezone, so a Close after midnight still counts
# the day it closes rather than the wall-clock day it runs in.
day_start=$(TZ="$TZ_NAME" date -d "$DATE 00:00:00" +%Y-%m-%dT%H:%M:%S%z)
next_date=$(TZ="$TZ_NAME" date -d "$DATE +1 day" +%Y-%m-%d)
day_end=$(TZ="$TZ_NAME" date -d "$next_date 00:00:00" +%Y-%m-%dT%H:%M:%S%z)

if [ -z "$COMMITS" ]; then
  COMMITS=0
  gov_real=$(cd "$GOV" 2>/dev/null && pwd -P || true)
  # The governance repo is both $GOV and one of $WORKSPACE/*/ — dedupe by real
  # path, otherwise every governance commit is counted twice (verified: 22
  # commits appeared as 44 in the first live run).
  counted=" "
  for repo in "$GOV" "$WORKSPACE"/*/; do
    [ -d "${repo%/}/.git" ] || continue
    real=$(cd "${repo%/}" && pwd -P) || continue
    case "$counted" in *" $real "*) continue ;; esac
    counted="$counted$real "
    n=$(git -C "$real" log --since="$day_start" --until="$day_end" --oneline 2>/dev/null | wc -l | tr -d ' ')
    COMMITS=$((COMMITS + n))
  done
  unset counted gov_real
fi

if [ -z "$PARTICIPATION_MIN" ]; then
  seconds=""
  # The summaries endpoint needs the personal oauth token: the plugin API key is
  # write-only since 01.11.2026 and is rejected for past days (extension
  # day-close.before.md). Read it from the file the local helpers also use when
  # the caller has not exported it.
  if [ -z "${WAKATIME_OAUTH_TOKEN:-}" ] && [ -r "$HOME/.wakatime/oauth_token" ]; then
    WAKATIME_OAUTH_TOKEN=$(tr -d '[:space:]' < "$HOME/.wakatime/oauth_token")
    export WAKATIME_OAUTH_TOKEN
  fi
  if [ -f "$SCRIPT_HOME/wakatime-day-total.py" ]; then
    seconds=$(python3 "$SCRIPT_HOME/wakatime-day-total.py" "$DATE" 2>/dev/null || true)
  fi
  case "$seconds" in
    ''|*[!0-9]*) PARTICIPATION_MIN="null" ;;
    *) PARTICIPATION_MIN=$((seconds / 60)) ;;
  esac
fi

payload=$(python3 - "$DATE" "$COMMITS" "$PARTICIPATION_MIN" "$FLOW" "$OPENED" "$CLOSED" "$STRATEGY_DAY" "$NOTE" <<'PY'
import json, sys
date, commits, part, flow, opened, closed, strategy, note = sys.argv[1:9]

def num(value, cast):
    if value == "null":
        return None
    return cast(value)

data = {
    "for_date": date,
    "commits": num(commits, int),
    "participation_minutes": num(part, int),
    "wp_closed": num(closed, int),
    "wp_opened": num(opened, int),
    "flow": num(flow, float),
    "strategy_day": strategy == "true",
}
if note:
    data["note"] = note
print(json.dumps(data, ensure_ascii=False))
PY
)

if [ "$DRY_RUN" = "1" ]; then
  echo "DRY-RUN: would append facts_digest for $DATE"
  echo "$payload"
  exit 0
fi

set +e
out=$(bash "$LEDGER_APPEND" day "$DATE" facts_digest "$payload" day-close --dedup-by-kind-and-date 2>&1)
rc=$?
set -e
printf '%s\n' "$out"

if [ "$rc" -ne 0 ]; then
  echo "ERROR: ledger write failed (exit $rc) for $DATE" >&2
  exit 2
fi
case "$out" in
  *"already exists"*) echo "ALREADY-PRESENT: facts_digest for $DATE already in ledger — nothing changed" ;;
  *) echo "OK: facts_digest for $DATE written to the ledger" ;;
esac
