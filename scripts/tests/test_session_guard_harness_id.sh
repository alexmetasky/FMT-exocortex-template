#!/usr/bin/env bash
# Regression: a non-Claude harness must be able to close its own housekeeping
# semaphore with --only-own-harness.
#
# Bug observed 02.12.2026 during Day Close under DeepSeek Harness: `open`
# recorded `harness_session_id:` only from CLAUDE_CODE_SESSION_ID, so on DSH the
# field was absent. `close --only-own-harness` then compared against an empty
# variable, concluded "открыл другой разговор" and exited 3 — the protocol could
# not release the mark it had just created (worked around by closing without the
# flag, which defeats the protection).
#
# The fix is _harness_session_id(): IWE_HARNESS_SESSION_ID, then
# CLAUDE_CODE_SESSION_ID, then DSH_SESSION_ID — the same value is written by
# every open path and read by every close path.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

GUARD="$ROOT_DIR/scripts/session-guard.sh"
SESSIONS="$TMP_DIR/.iwe-runtime/sessions"
mkdir -p "$SESSIONS" "$TMP_DIR/DS-strategy"
unset IWE_SESSIONS_ROOT

SEM="$SESSIONS/testagent-housekeeping-day-open.open"

# Bash functions are not executables, so per-call identity is applied by
# assignment prefixes (visible inside the function) instead of `env VAR=… cmd`.
run_guard() {
  IWE_ROOT="$TMP_DIR" IWE_GOVERNANCE_REPO="DS-strategy" bash "$GUARD" "$@"
}

# Each wrapper pins one identity and clears the others, so the ambient
# DSH_SESSION_ID of the machine running the suite cannot leak into a case.
with_dsh()    { local id="$1"; shift; ( unset CLAUDE_CODE_SESSION_ID IWE_HARNESS_SESSION_ID; DSH_SESSION_ID="$id" run_guard "$@" ); }
with_claude() { local id="$1"; shift; ( unset DSH_SESSION_ID IWE_HARNESS_SESSION_ID; CLAUDE_CODE_SESSION_ID="$id" run_guard "$@" ); }
with_generic() { local id="$1"; shift; ( unset DSH_SESSION_ID CLAUDE_CODE_SESSION_ID; IWE_HARNESS_SESSION_ID="$id" run_guard "$@" ); }

fail() { echo "FAIL: $1" >&2; exit 1; }

expect_rc() { # <expected> <actual> <what>
  [ "$2" -eq "$1" ] || fail "$3 exited $2, expected $1"
}

# 1. DeepSeek: the id is written, and the same conversation may close it.
with_dsh "dsh-session-1" open --housekeeping day-open --agent testagent >/dev/null
[ -f "$SEM" ] || fail "open produced no semaphore"
grep -qx "harness_session_id: dsh-session-1" "$SEM" \
  || fail "DSH_SESSION_ID was not recorded as harness_session_id ($(tr '\n' ' ' < "$SEM"))"

set +e; with_dsh "dsh-session-1" close --housekeeping day-open --agent testagent --only-own-harness >/dev/null 2>&1; rc=$?; set -e
expect_rc 0 "$rc" "own close under DSH"
[ -f "$SEM.closed" ] && [ ! -e "$SEM" ] || fail "own close under DSH left the semaphore open"

# 2. A different conversation must still be refused, and the mark must survive.
with_dsh "dsh-session-2" open --housekeeping day-open --agent testagent >/dev/null
set +e; with_dsh "dsh-session-3" close --housekeeping day-open --agent testagent --only-own-harness >/dev/null 2>&1; rc=$?; set -e
expect_rc 3 "$rc" "foreign close"
[ -f "$SEM" ] || fail "foreign close removed a semaphore it did not own"
with_dsh "dsh-session-2" close --housekeeping day-open --agent testagent --only-own-harness >/dev/null \
  || fail "owner could not close after a refused foreign attempt"

# 3. Claude Code keeps working (CLAUDE_CODE_SESSION_ID still recognised).
with_claude "claude-session-9" open --housekeeping day-open --agent testagent >/dev/null
grep -qx "harness_session_id: claude-session-9" "$SEM" \
  || fail "CLAUDE_CODE_SESSION_ID is no longer recorded"
with_claude "claude-session-9" close --housekeeping day-open --agent testagent --only-own-harness >/dev/null \
  || fail "Claude Code own close broke"

# 4. Explicit IWE_HARNESS_SESSION_ID wins for runtimes that export neither.
with_generic "generic-7" open --housekeeping day-open --agent testagent >/dev/null
grep -qx "harness_session_id: generic-7" "$SEM" \
  || fail "IWE_HARNESS_SESSION_ID was not used as the fallback"
with_generic "generic-7" close --housekeeping day-open --agent testagent --only-own-harness >/dev/null \
  || fail "generic harness own close failed"

echo "PASS: harness_session_id — DSH recorded and closable, foreign refused (3), Claude unchanged, explicit override honoured"
