#!/usr/bin/env bash
# Regression test for the morning digest (WP-67, 10.12.2026).
#
# The digest template must print the day frame (Камердинер: «Вводные дня», «Ставка дня»,
# «Сегодня не делаем») and the «Мир ИИ» signals (Визионер) whenever the DayPlan has them.
# On 10.12 an unrelated fix was restored as a whole-file copy, both printers silently
# disappeared from templates/strategist.sh, and the morning message went out as a bare
# table. Rendering the message is the only way to see that: the template diff looked like
# a formatting change, and every command exited 0.
#
# The test plays the reader: it renders the message and runs scripts/check-digest-roles.sh,
# which is also wired into notify.sh before sending.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$SCRIPT_DIR/../.."
TEMPLATE="$ROOT/roles/synchronizer/scripts/templates/strategist.sh"
CHECK="$ROOT/scripts/check-digest-roles.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

FAILED=0
fail() { echo "FAIL: $1"; FAILED=$((FAILED + 1)); }
pass() { echo "ok: $1"; }

[ -f "$TEMPLATE" ] || { echo "FAIL: нет шаблона письма ($TEMPLATE)"; exit 1; }
[ -x "$CHECK" ] || { echo "FAIL: нет проверки ($CHECK)"; exit 1; }

mkdir -p "$TMP/governance/current"
PLAN="$TMP/governance/current/DayPlan 2026-12-10.md"
cat > "$PLAN" <<'EOF'
# Day Plan: 10 декабря 2026 (Четверг)

> **Вводные дня (Камердинер, WP-67):** Доброе утро. Четверг, неделя W50.
> **Ставка дня:** РП-74 — встреча с учредителями.
> **Сегодня не делаем:** резерв не берём.

<details>
<summary><b>План на сегодня</b></summary>

| 🚦 | ТВС | # | РП | h | Статус |
|----|-----|---|-----|---|--------|
| 🔴 | В | 74 | **Среды учредителей** | 8 | in_progress |

</details>

<details>
<summary><b>Мир ИИ (Визионер, WP-67)</b></summary>

- **Сигнал со ссылкой** — [источник](https://example.com/a) → для WP-74.

</details>
EOF

render() { # $1 = template path -> message on stdout
    IWE_WORKSPACE="$TMP" IWE_GOVERNANCE_REPO=governance DAY_OPEN_PLAN_DATE=2026-12-10 \
        bash -c 'source "$1"; build_message day-plan' _ "$1" 2>/dev/null
}

MESSAGE=$(render "$TEMPLATE")

case "$MESSAGE" in
    *"Вводные дня"*) pass "письмо несёт вводные дня" ;;
    *) fail "письмо не несёт вводные дня" ;;
esac
case "$MESSAGE" in
    *"Мир ИИ"*) pass "письмо несёт блок «Мир ИИ»" ;;
    *) fail "письмо не несёт блок «Мир ИИ»" ;;
esac

# A: целое письмо против целого плана — проверка молчит
printf '%s' "$MESSAGE" | bash "$CHECK" --dayplan "$PLAN" --template "$TEMPLATE" 2>/dev/null
[ $? -eq 0 ] && pass "целое письмо проходит проверку" || fail "целое письмо не прошло проверку"

# B: письмо без сигналов (то, что пилот получил 10.12) — проверка обязана поймать
STRIPPED=$(printf '%s' "$MESSAGE" | awk '/🌍 Мир ИИ:/{exit} {print}')
printf '%s' "$STRIPPED" | bash "$CHECK" --dayplan "$PLAN" --template "$TEMPLATE" 2>/dev/null
[ $? -eq 1 ] && pass "пропажа «Мир ИИ» ловится" || fail "пропажа «Мир ИИ» не поймана"

# C: письмо без рамки — проверка обязана поймать
STRIPPED=$(printf '%s' "$MESSAGE" | grep -v 'Вводные дня\|Ставка дня\|Сегодня не делаем')
printf '%s' "$STRIPPED" | bash "$CHECK" --dayplan "$PLAN" --template "$TEMPLATE" 2>/dev/null
[ $? -eq 1 ] && pass "пропажа вводных ловится" || fail "пропажа вводных не поймана"

# D: шаблон без функций (как после возврата правки целым файлом) — проверка обязана
# сказать это вслух, даже если сегодняшний план блоков не содержит: иначе тихий день
# скроет поломку до следующего утра с планом.
MUTATED="$TMP/strategist-mutated.sh"
sed '/^day_frame_lines()/,/^}$/d; /^visioner_lines()/,/^}$/d' "$TEMPLATE" > "$MUTATED"
if grep -qE '^day_frame_lines\(\)|^visioner_lines\(\)' "$MUTATED"; then
    fail "мутация шаблона не удалась — тест проверяет не то"
else
    printf '%s' "$MESSAGE" | bash "$CHECK" --dayplan "$PLAN" --template "$MUTATED" 2>/dev/null
    [ $? -eq 1 ] && pass "пропажа функций шаблона ловится" || fail "пропажа функций шаблона не поймана"
fi

# E: тихий день — план без блоков и письмо без блоков: проверка не выдумывает ошибку
QUIET="$TMP/quiet-plan.md"
printf '# Day Plan\n\n<details>\n<summary><b>План на сегодня</b></summary>\n\n| # | РП |\n|---|---|\n| 74 | Дело |\n\n</details>\n' > "$QUIET"
printf 'План: дело' | bash "$CHECK" --dayplan "$QUIET" --template "$TEMPLATE" 2>/dev/null
[ $? -eq 0 ] && pass "тихий день не даёт ложной ошибки" || fail "тихий день дал ложную ошибку"

if [ "$FAILED" -ne 0 ]; then
    echo "FAILED: $FAILED"
    exit 1
fi
echo "PASS: digest roles delivery"
