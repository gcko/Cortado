#!/bin/bash
set -u

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/render.sh
. "$PROJECT_ROOT/tests/lib/render.sh" time

cat > "$TEST_BASE/bin/date" <<'STUB'
#!/bin/bash
case "$*" in
    '+%m/%d'|'+%I:%M %p'|'+%m/%d %I:%M %p') ;;
    $'+%m/%d\037%I:%M %p') printf '%s\n' "$*" >> "$0.joined" ;;
    *) exec /bin/date "$@" ;;
esac
case "$TEST_SAMPLE:$*" in
    normal:*|date-only:+%m/%d) ;;
    empty:*) exit 0 ;;
    *) exit 1 ;;
esac
case "$*" in
    '+%m/%d') printf '%s\n' 11/25 ;;
    '+%I:%M %p') printf '%s\n' '09:42 AM' ;;
    '+%m/%d %I:%M %p') printf '%s\n' '11/25 09:42 AM' ;;
    $'+%m/%d\037%I:%M %p') printf '%s\037%s\n' 11/25 '09:42 AM' ;;
esac
STUB
chmod +x "$TEST_BASE/bin/date"

check_render 'time shows the measured date and clock' 'DATE: 11/25 TIME: 09:42 AM' normal
check_render 'time asked for both fields in one call' 'DATE: 11/25 TIME: 09:42 AM' normal
if [ -s "$TEST_BASE/bin/date.joined" ]; then
    pass 'the two fields came from one date call'
else
    fail 'the two fields did not come from one date call'
fi
check_render 'time shows absence when both date reads fail' 'DATE: -- TIME: --' failed
check_render 'time keeps the date when the clock is unavailable' 'DATE: 11/25 TIME: --' date-only
check_render 'time shows absence when date returns empty output' 'DATE: -- TIME: --' empty
check_render 'time shows one placeholder for a failed compact clock' 'TIME: --' failed '' 'TIME_COMPACT=true'

check_render 'time keeps the rendered label for an echo-style icon' ' 11/25' normal '' \
    'COLOR_THEME=default' 'LAYOUT_MODE=none' 'TIME_DATE_ICON=-n' 'TIME_SHOW_TIME=false'


# One call must read as the two calls did, whatever the formats hold (#121).
# The stub passes other formats to the real date.
rm "$TEST_BASE/bin/date"
check_fields() {
    local desc="$1" date_fmt="$2" time_fmt="$3" expected='' part fmt
    for fmt in "$date_fmt" "$time_fmt"; do
        part=$(TZ=UTC /bin/date "+$fmt")
        [[ "$part" == *[![:space:]]* ]] || part=--
        expected="${expected:+$expected }$part"
    done
    # Without icons, a leading "--" is named.
    case "$expected" in --*) expected="time $expected" ;; esac
    expected=$(
        # shellcheck source=modules/utils.sh
        . "$PROJECT_ROOT/modules/utils.sh"
        printf '%s.' "$expected"
    )
    actual=$(
        # shellcheck source=modules/utils.sh
        . "$PROJECT_ROOT/modules/utils.sh"
        # shellcheck source=modules/time.sh
        . "$PROJECT_ROOT/modules/time.sh"
        export TZ=UTC
        USE_ICONS=false TIME_DATE_ICON='' TIME_CLOCK_ICON='' _THEME_NO_ICON=
        TIME_DATE_FORMAT=$date_fmt TIME_TIME_FORMAT=$time_fmt
        printf '%s.' "$(module_time)"
    )
    assert_eq "$desc" "$expected" "$actual"
}
check_fields 'literal formats' 'day' 'hour'
check_fields 'a date ending in a lone percent sign' '%Y %' '%Y'
check_fields 'a date ending in a modifier' '%Y %E' '%Y'
check_fields 'a date ending in a flag' '%Y %-' '%Y'
check_fields 'a literal percent sign' '%Y %%' '%%'
check_fields 'a date that is only a newline' '%n' '%Y'
check_fields 'newlines around both fields' '%Y%n%n' '%n%Y%n'
check_fields 'a blank time' '%Y' '   '
check_fields 'an empty field between two others' '%n%n' '%n'
check_fields 'formats holding the separator' $'a\037b' $'c\037d'

printf '\nResults: %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
