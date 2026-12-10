#!/usr/bin/env bash
# check-digest-roles.sh — the morning digest must carry what the DayPlan has.
#
# WHY (10.12.2026): an unrelated fix was restored as a whole-file copy, and the copy
# silently dropped the two block printers of the digest template (the day frame of
# Камердинер and the «Мир ИИ» signals of Визионер, WP-67). The morning message went out
# as a bare table; nothing failed, nothing warned. A static grep of the template would
# not have caught it either — the defect is visible only in what a reader receives.
#
# Contract: reads the RENDERED message on stdin, compares it with the DayPlan.
#   digest has block  <- plan has block      ok
#   digest has block  <- plan has no block   fail: the reader gets a phantom header
#   digest lost block <- plan has block      fail: this is the 10.12 regression
#
# Usage: check-digest-roles.sh [--dayplan PATH] [--template PATH] < rendered-message
# Exit:  0 — message matches the plan (or there is no plan: nothing to check)
#        1 — mismatch, with a line per block on stderr
#        2 — plan file not found
set -uo pipefail

PLAN=""
TEMPLATE=""

while [ $# -gt 0 ]; do
    case "$1" in
        --dayplan) PLAN="${2:-}"; shift 2 ;;
        --template) TEMPLATE="${2:-}"; shift 2 ;;
        -h|--help)
            sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
            exit 0 ;;
        *) echo "check-digest-roles: неизвестный аргумент: $1" >&2; exit 2 ;;
    esac
done

IWE="${IWE_WORKSPACE:-$HOME/IWE}"
GOV="${IWE_GOVERNANCE_REPO:-DS-strategy}"
DATE="${DAY_OPEN_PLAN_DATE:-$(date +%F)}"

if [ -z "$PLAN" ]; then
    PLAN="$IWE/$GOV/current/DayPlan $DATE.md"
fi
if [ ! -f "$PLAN" ]; then
    echo "check-digest-roles: плана нет ($PLAN) — проверять нечего" >&2
    exit 2
fi

MESSAGE=$(cat)
if [ -z "$MESSAGE" ]; then
    echo "check-digest-roles: на вход пришло пустое письмо" >&2
    exit 1
fi

# Same marker the template prints for each block. Keep the two in one place mentally:
# template <b>📋 …</b> + frame blockquote + «🌍 Мир ИИ:» — see templates/strategist.sh.
has_block() { # $1 = file, $2 = grep pattern for the marker
    grep -qE "$2" "$1" 2>/dev/null
}

have_in_plan_frame=0
have_in_plan_vision=0
has_block "$PLAN" '^> \*\*(Вводные дня|Ставка дня|Сегодня не делаем)' && have_in_plan_frame=1
has_block "$PLAN" '<summary><b>Мир ИИ' && have_in_plan_vision=1

have_in_message_frame=0
have_in_message_vision=0
printf '%s' "$MESSAGE" | grep -q 'Вводные дня\|Ставка дня' && have_in_message_frame=1
printf '%s' "$MESSAGE" | grep -q 'Мир ИИ' && have_in_message_vision=1

rc=0
report() { echo "check-digest-roles: $1" >&2; rc=1; }

if [ "$have_in_plan_frame" -eq 1 ] && [ "$have_in_message_frame" -eq 0 ]; then
    report "в плане есть вводные дня, в письме их нет — шаблон потерял блок «Вводные дня» (Камердинер)"
elif [ "$have_in_plan_frame" -eq 0 ] && [ "$have_in_message_frame" -eq 1 ]; then
    report "в письме есть вводные дня, в плане их нет — шаблон дописал блок из пустоты"
fi

if [ "$have_in_plan_vision" -eq 1 ] && [ "$have_in_message_vision" -eq 0 ]; then
    report "в плане есть «Мир ИИ», в письме его нет — шаблон потерял блок сигналов (Визионер)"
elif [ "$have_in_plan_vision" -eq 0 ] && [ "$have_in_message_vision" -eq 1 ]; then
    report "в письме есть «Мир ИИ», в плане его нет — шаблон дописал блок из пустоты"
fi

# The template itself must still know how to print both blocks: an update or a whole-file
# restore can strip them while today's plan happens to have neither (a quiet day), and the
# next morning would deliver the bare table again.
if [ -z "$TEMPLATE" ]; then
    for candidate in \
        "${IWE_RUNTIME:-$IWE/.iwe-runtime}/roles/synchronizer/scripts/templates/strategist.sh" \
        "${IWE_TEMPLATE:-$IWE/FMT-exocortex-template}/roles/synchronizer/scripts/templates/strategist.sh"
    do
        [ -f "$candidate" ] && { TEMPLATE="$candidate"; break; }
    done
fi
if [ -n "$TEMPLATE" ] && [ -f "$TEMPLATE" ]; then
    # The definition, not the bare name: call sites survive a partial restore and would
    # hide the loss (that is exactly how 10.12 looked — calls left, bodies gone).
    grep -qE '^day_frame_lines\(\)' "$TEMPLATE" || report "в шаблоне письма нет функции рамки дня (day_frame_lines) — сравните с работой 26.11 (WP-67)"
    grep -qE '^visioner_lines\(\)' "$TEMPLATE" || report "в шаблоне письма нет функции сигналов (visioner_lines) — сравните с работой 26.11 (WP-67)"
fi

exit "$rc"
