#!/usr/bin/env bash
# Regression: Day Close must be able to record its `facts_digest` in one call,
# safely on retry.
#
# Bug observed 30.11 and 01.12.2026: Day Close produced commits, participation,
# flow and WP counts, but no protocol step wrote them to the machine ledger.
# day-open-pipeline.sh reads that event as its "Day Close done" signal, so the
# next automatic Day Open deferred with code 7 both times and the record had to
# be appended by hand. ledger-close-digest.sh is that missing step.
#
# What this test pins:
# 1) explicit numbers land in the ledger file unchanged;
# 2) a retry on the same date adds nothing (dedup by for_date);
# 3) --dry-run writes nothing;
# 4) a missing date is refused instead of writing garbage.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

SCRIPT="$ROOT_DIR/scripts/ledger-close-digest.sh"
LEDGER_DIR="$TMP_DIR/ledger"
LEDGER_FILE="$LEDGER_DIR/day/2026/12/day-2026-12-01.yaml"

fail() { echo "FAIL: $1" >&2; exit 1; }

[ -f "$SCRIPT" ] || fail "ledger-close-digest.sh not found"
cd "$TMP_DIR" && git init -q . && git config user.email test@example.com && git config user.name test

# 4) usage guard first: no date must not write anything.
set +e
IWE_LEDGER_DIR="$LEDGER_DIR" bash "$SCRIPT" >/dev/null 2>&1
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "missing date exited 0, expected a usage error"
[ -e "$LEDGER_FILE" ] && fail "a failed run still created a ledger file"

# 3) dry-run prints but writes nothing.
out=$(IWE_LEDGER_DIR="$LEDGER_DIR" bash "$SCRIPT" 2026-12-01 --commits 37 --participation-min 389 --flow 0.6 --opened 1 --closed 0 --dry-run)
case "$out" in *'"commits": 37'*) ;; *) fail "dry-run payload lost --commits 37 ($out)" ;; esac
[ -e "$LEDGER_FILE" ] && fail "dry-run created a ledger file"

# 1) the real write carries every explicit number.
IWE_LEDGER_DIR="$LEDGER_DIR" bash "$SCRIPT" 2026-12-01 \
  --commits 37 --participation-min 389 --flow 0.6 --opened 1 --closed 0 \
  --note "идемпотентность проверяется здесь" >/dev/null 2>&1 \
  || fail "append run failed"
[ -f "$LEDGER_FILE" ] || fail "no ledger file after append"
grep -q "kind: facts_digest" "$LEDGER_FILE" || fail "facts_digest event missing"
grep -q "for_date: '2026-12-01'" "$LEDGER_FILE" || fail "for_date missing"
grep -q "commits: 37" "$LEDGER_FILE" || fail "commits 37 not written"
grep -q "participation_minutes: 389" "$LEDGER_FILE" || fail "participation_minutes 389 not written"
grep -q "flow: 0.6" "$LEDGER_FILE" || fail "flow 0.6 not written"
grep -q "wp_opened: 1" "$LEDGER_FILE" || fail "wp_opened 1 not written"
grep -q "wp_closed: 0" "$LEDGER_FILE" || fail "wp_closed 0 not written"
grep -q "идемпотентность проверяется здесь" "$LEDGER_FILE" || fail "note not written"

# 2) the retry is a no-op, not a second event.
out=$(IWE_LEDGER_DIR="$LEDGER_DIR" bash "$SCRIPT" 2026-12-01 --commits 37 2>&1) || fail "retry exited non-zero"
case "$out" in *ALREADY-PRESENT*) ;; *) fail "retry did not report ALREADY-PRESENT ($out)" ;; esac
events=$(grep -c "kind: facts_digest" "$LEDGER_FILE")
[ "$events" -eq 1 ] || fail "retry duplicated the event ($events facts_digest entries)"

echo "PASS: ledger-close-digest — numbers written, retry deduplicated, dry-run and usage guard clean"
