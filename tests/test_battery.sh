#!/bin/bash
set -u

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/render.sh
. "$PROJECT_ROOT/tests/lib/render.sh" battery

RENDER_OS=darwin
cat > "$TEST_BASE/bin/pmset" <<'STUB'
#!/bin/bash
[ "$*" = "-g batt" ] || exit 2
source='AC Power' state=charging
case "$TEST_SAMPLE" in
    normal) percentage=64 ;;
    zero) percentage=0 ;;
    low) percentage=15 ;;
    idle) percentage=80 state='AC attached; not charging' ;;
    charged) percentage=100 state=charged ;;
    discharging) percentage=60 source='Battery Power' state=discharging ;;
    low-unplugged) percentage=15 source='Battery Power' state=discharging ;;
    crit-unplugged) percentage=5 source='Battery Power' state=discharging ;;
    malformed) printf '%s\n' 'battery: %'; exit 0 ;;
    *) exit 1 ;;
esac
printf "Now drawing from '%s'\n -InternalBattery-0 %s%%; %s; 1:00 remaining\n" "$source" "$percentage" "$state"
STUB
chmod +x "$TEST_BASE/bin/pmset"

check_render 'battery shows its measured charge and charging state' 'BAT: 64% CHG' normal
check_render 'battery preserves a measured zero' 'CRIT: 0% CHG' zero
# The parser refuses a mistyped int and says so (#33); only a config sourced
# under the opt-in still hands the module a non-numeric threshold to coerce.
check_render 'battery reports a mistyped low threshold and keeps the default' \
    'Config partly read: run cortado config --show | LOW: 15% CHG' low '' 'BATTERY_LOW_THRESHOLD=20abc'
CORTADO_CONF_ALLOW_BASH=1 check_render 'battery coerces a non-numeric low threshold to its number' 'LOW: 15% CHG' low '' \
    'BATTERY_LOW_THRESHOLD=20abc'
check_render 'battery shows absence when pmset fails' 'BAT: --' failed
check_render 'battery shows absence when the percentage is missing' 'BAT: --' malformed

# The charging mark means "plugged in" (#160): on AC power it shows whether or
# not the battery is filling, and never on battery power.
EMOJI=('COLOR_THEME="default"' 'USE_ICONS="true"')
check_render 'plugged in and charging shows the mark' '🔋 64% ⚡' normal '' "${EMOJI[@]}"
check_render 'plugged in, not charging, shows the mark' '🔋 80% ⚡' idle '' "${EMOJI[@]}"
check_render 'plugged in, not charging, shows CHG' 'BAT: 80% CHG' idle
check_render 'plugged in and charged shows the mark' '🔋 100% ⚡' charged '' "${EMOJI[@]}"
check_render 'plugged in and charged shows CHG' 'BAT: 100% CHG' charged
check_render 'on battery power no mark shows' '🔋 60%' discharging '' "${EMOJI[@]}"
check_render 'on battery power no CHG shows' 'BAT: 60%' discharging
check_render 'low on battery power has no mark' '🪫 15%' low-unplugged '' "${EMOJI[@]}"
check_render 'low on battery power has no CHG' 'LOW: 15%' low-unplugged
check_render 'critical on battery power has no mark' '🔴 5%' crit-unplugged '' "${EMOJI[@]}"
check_render 'critical on battery power has no CHG' 'CRIT: 5%' crit-unplugged

# Exercise standalone module calls with the stdout wrapper disabled.
standalone=$(export PATH="$TEST_BASE/bin:$PATH" TEST_SAMPLE=zero USE_ICONS=false
    # shellcheck source=modules/utils.sh
    . "$PROJECT_ROOT/modules/utils.sh"
    # shellcheck source=modules/battery.sh
    . "$PROJECT_ROOT/modules/battery.sh"
    # Older ShellCheck (CI's Ubuntu) reports this indirectly called body as unreachable (SC2317).
    # shellcheck disable=SC2317,SC2329 # This replaces a helper called by the sourced module.
    safe_int() { return 1; }
    module_battery
)
assert_eq 'standalone battery uses the reply helper for critical charge' 'CRIT: 0% CHG' "$standalone"

printf '\nResults: %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
