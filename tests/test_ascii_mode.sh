#!/bin/bash
# ABOUTME: ASCII mode (USE_ICONS=false, or the monochrome theme) prints no
# ABOUTME: character outside ASCII except the progress bar, in any module state.
# Renders run cortado.sh with the packaged cortado.conf, and again without it, as
# an installer's copy runs, so a module or theme that prints a glyph of its own
# fails here. tests/test_themes.sh covers a config that sets every glyph. A
# module added to modules/ is rendered automatically and must list its states
# below.
set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$TEST_DIR/.." && pwd)"
# shellcheck source=tests/lib/assert.sh
. "$TEST_DIR/lib/assert.sh" plain
TEST_BASE=$(mktemp -d) || exit 1
trap 'rm -rf "$TEST_BASE"' EXIT
mkdir "$TEST_BASE/bin" "$TEST_BASE/home" "$TEST_BASE/docker-config" "$TEST_BASE/project" \
    "$TEST_BASE/nvm" || exit 1

# The golden stub answers for every host tool; date stays real so cache ages
# and clocks behave.
cp "$TEST_DIR/golden/tool" "$TEST_BASE/bin/stub" && chmod +x "$TEST_BASE/bin/stub" || exit 1
for tool in brightness curl df docker git iostat ipconfig networksetup node \
    osx-cpu-temp pgrep pmset ps sysctl uptime vm_stat; do
    ln -s stub "$TEST_BASE/bin/$tool"
done

# stubs <name> <tool> <script>: a tool that behaves differently in one state.
stubs() {
    mkdir -p "$TEST_BASE/stubs/$1" || exit 1
    printf '#!/bin/sh\n%s\n' "$3" > "$TEST_BASE/stubs/$1/$2" && chmod +x "$TEST_BASE/stubs/$1/$2" || exit 1
}

battery() { stubs "$1" pmset "printf '%s\\n' \"Now drawing from '$2'\" ' -InternalBattery-0 $3; $4;'"; }
battery batt-low 'Battery Power' '15%' 'discharging'
battery batt-crit 'Battery Power' '5%' 'discharging'
stubs batt-gone pmset 'exit 1'
stubs git-all git 'case "$*" in
    "rev-parse --git-dir") echo .git ;;
    "symbolic-ref --short HEAD") echo main ;;
    "status --porcelain") printf "%s\n" " M a" "?? b" "A  c" ;;
    *) exit 1 ;;
esac'
stubs git-detached git 'case "$*" in
    "rev-parse --git-dir") echo .git ;;
    "rev-parse --short HEAD") echo abc1234 ;;
    "status --porcelain") ;;
    *) exit 1 ;;
esac'
stubs git-broken git 'case "$*" in
    "rev-parse --git-dir") echo .git ;;
    *) exit 1 ;;
esac'
stubs dev pgrep 'case "$*" in *dev*) exit 0 ;; esac; exit 1'
stubs build pgrep 'case "$*" in *dev*) exit 1 ;; esac; exit 0'
for tool in df docker iostat ipconfig networksetup node osx-cpu-temp ps sysctl uptime vm_stat brightness; do
    stubs none "$tool" 'exit 1'
done
# The other temperature tools, where the host has them.
stubs none istats 'exit 1'
stubs none smctemp 'exit 1'
stubs none ioreg 'exit 1'
stubs docker-idle docker 'exit 0'
# weather_is <state> <reading>: what wttr.in answers in one state.
weather_is() { stubs "$1" curl "printf '%s\\n' '$2'"; }

# Project types: <dir> <marker file>...
project() {
    local dir="$TEST_BASE/project/$1" file
    shift
    mkdir -p "$dir" || exit 1
    for file in "$@"; do : > "$dir/$file" || exit 1; done
}
project nuxt package.json nuxt.config.ts
project nextjs package.json next.config.js
project vite package.json vite.config.ts
project svelte package.json svelte.config.js
project astro package.json astro.config.mjs
project remix package.json remix.config.js
project node package.json
project rust Cargo.toml
project go go.mod
project python pyproject.toml
project ruby Gemfile
project php composer.json
project swift Package.swift
project kotlin build.gradle
echo kotlin > "$TEST_BASE/project/kotlin/build.gradle"
project java build.gradle
project kotlin-settings settings.gradle.kts
project elixir mix.exs
project deno deno.json
project bun bun.lockb

# seed <config-dir> <cache-key> <content> [age-seconds]
seed() {
    printf '%s\n' "$3" > "$1/cortado-cache/$2" && chmod 600 "$1/cortado-cache/$2" || exit 1
    if [ "${4:-0}" -gt 0 ]; then
        perl -e 'my $t = time - $ARGV[0]; utime $t, $t, $ARGV[1] or exit 1' "$4" "$1/cortado-cache/$2" || exit 1
    fi
}

new_sandbox() {
    local sb
    sb=$(mktemp -d "$TEST_BASE/render.XXXXXX") && mkdir -m 700 "$sb/cortado-cache" && printf '%s\n' "$sb"
}

payload() {
    local extra="${1:-}"
    [ -n "$extra" ] || extra='{}'
    jq -cn --arg cwd "${PAYLOAD_DIR:-$TEST_BASE/project/node}" --argjson extra "$extra" \
        '{workspace: {current_dir: $cwd}, model: {display_name: "Opus"}, output_style: {name: "default"}} + $extra'
}

# render <config-dir> <stub-state> <payload> <config lines...>
# The platform is forced, so both hosts run the same states: macOS unless
# STATE_OS says linux.
render() {
    local sb="$1" state="$2" input="$3" path="$TEST_BASE/bin:$PATH"
    shift 3
    [ -z "$state" ] || path="$TEST_BASE/stubs/$state:$path"
    printf '%s\n' "$@" > "$sb/cortado.conf" && chmod 600 "$sb/cortado.conf" || return 1
    printf '%s' "$input" | env -i CORTADO_OS="${STATE_OS:-darwin}" PATH="$path" HOME="$TEST_BASE/home" TMPDIR="$sb" LC_ALL=C.UTF-8 TZ=UTC \
        DOCKER_CONFIG="$TEST_BASE/docker-config" CLAUDE_CONFIG_DIR="$sb" \
        APP_SANDBOX_CONTAINER_ID="${SANDBOXED-test}" NVM_DIR="$TEST_BASE/nvm" \
        /bin/bash "${RENDER_ROOT:-$PROJECT_ROOT}/cortado.sh" 2>&1
}

# The non-ASCII characters of a line, ignoring whole progress bars (width 5-8).
beyond_ascii() {
    printf '%s' "$1" | LC_ALL=C perl -0pe 's/(?:\xe2\x96\x88|\xe2\x96\x91){5,8}//g; s/[\x00-\x7f]+/ /g; s/^ +| +$//g'
}

assert_ascii() {
    assert_eq "$1: no character outside ASCII" "" "$(beyond_ascii "$2")"
}

COVERED=" "
# The ways to ask for ASCII. USE_ICONS=false alone keeps STATUS_STYLE=emoji and
# the packaged emoji marks, so it is the mode that must replace them.
MONO='COLOR_THEME="monochrome"'
NOICONS='USE_ICONS="false"'
DOTS=$'USE_ICONS="false"\nSTATUS_STYLE="dots"'
MODES=("$MONO" "$NOICONS")

# Renders are independent, each in its own config dir, so they run side by side;
# settle checks them afterwards, in the order they were asked for.
JOBS=$(getconf _NPROCESSORS_ONLN 2>/dev/null) || JOBS=2
[ "$JOBS" -le 8 ] 2>/dev/null || JOBS=8
mkdir "$TEST_BASE/results" || exit 1
NAMES=()
EXPECTS=()

throttle() {
    while [ "$(jobs -pr | wc -l)" -ge "$JOBS" ]; do sleep 0.02; done
}

# run_state <result-file> <module> <expected text> <stub-state> <payload>
# <config lines...>  SEED runs on the new config dir. A probe module reads "--"
# until its refresh lands, so those renders repeat while it still does.
run_state() {
    local result="$1" module="$2" expect="${3#=}" sb out tries=1
    shift 3
    sb=$(new_sandbox) || exit 1
    [ -z "${SEED:-}" ] || $SEED "$sb"
    case "$module" in cpu|load|brightness|processes|docker|node|weather|network) tries=60 ;; esac
    while :; do
        out=$(render "$sb" "$@")
        tries=$((tries - 1))
        case "$out" in *"$expect"*) break ;; *--*) ;; *) break ;; esac
        [ "$tries" -gt 0 ] || break
        sleep 0.1
    done
    printf '%s' "$out" > "$result"
}

# state <module> <description> <expected text> [stub-state] [payload-json]
# [config line]...  An expected text that starts with "=" is the whole line.
state() {
    local module="$1" name="$2" expect="$3" stub="$4" extra="${5:-}" mode label input flag
    shift 4
    [ "$#" -eq 0 ] || shift
    COVERED="$COVERED$module "
    [ "${STATE_OS:-darwin}" = darwin ] || name="$name, on Linux"
    flag="MODULE_$(printf '%s' "$module" | tr 'a-z-' 'A-Z_')"
    input=$(payload "$extra") || exit 1
    for mode in "${MODES[@]}"; do
        case "$mode" in
            "$MONO") label=monochrome ;;
            "$NOICONS") label=USE_ICONS=false ;;
            *) label='USE_ICONS=false, dots' ;;
        esac
        NAMES+=("$module, $name ($label)")
        EXPECTS+=("$expect")
        throttle
        run_state "$TEST_BASE/results/${#NAMES[@]}" "$module" "$expect" "$stub" "$input" \
            "MODULE_ORDER=\"$module\"" "$flag=\"true\"" "$mode" 'LAYOUT_MODE="none"' 'GIT_CACHE_TTL="0"' "$@" &
    done
}

settle() {
    local i=0 out
    wait
    while [ "$i" -lt "${#NAMES[@]}" ]; do
        out=$(cat "$TEST_BASE/results/$((i + 1))" 2>/dev/null)
        case "${EXPECTS[$i]}" in
            =*) assert_eq "${NAMES[$i]} is reached" "${EXPECTS[$i]#=}" "$out" ;;
            *) assert_contains "${NAMES[$i]} is reached" "${EXPECTS[$i]}" "$out" ;;
        esac
        assert_ascii "${NAMES[$i]}" "$out"
        i=$((i + 1))
    done
}

ctx() { printf '{"context_window":{"context_window_size":200000,"current_usage":{"input_tokens":%s}}}' "$1"; }
rates() { printf '{"rate_limits":{"five_hour":{"used_percentage":%s},"seven_day":{"used_percentage":%s}}}' "$1" "$2"; }

state sandbox 'inside a sandbox' 'SANDBOX' ''
state version 'a new session' 'Cortado v' '' '{"session_id":"ascii"}'
seed_update() { seed "$1" update_check "$UPDATE_READING"; }
SEED=seed_update
UPDATE_READING=available:99.0.0 state update 'a newer release' 'UPD: v99.0.0' ''
UPDATE_READING=unknown state update 'check failed' 'UPD: --' ''
SEED=
state directory 'a folder' 'DIR: node' ''

state context 'healthy' '[OK] (140k->compact)' '' "$(ctx 20000)"
state context 'warning' '[WARN] (30k->compact)' '' "$(ctx 130000)"
state context 'critical' '[CRIT] (0->compact)' '' "$(ctx 190000)"
state context 'no reading' 'CTX: --' ''

state git 'modified, untracked and staged' 'GIT: main [*+S] 3 files' git-all
state git 'detached head' 'GIT: (abc1234)' git-detached
state git 'status unreadable' '[--]' git-broken

# Every project type and sky condition differs only in its word: one mode each.
MODES=("$NOICONS")
for type in nuxt:Nuxt nextjs:Next.js vite:Vite svelte:Svelte astro:Astro remix:Remix node:Node.js \
    rust:Rust go:Go python:Python ruby:Ruby php:PHP swift:Swift kotlin:Kotlin java:Java \
    kotlin-settings:Kotlin elixir:Elixir deno:Deno bun:Bun; do
    PAYLOAD_DIR="$TEST_BASE/project/${type%%:*}" \
        state project "${type%%:*} with a dev server" "${type#*:} (dev)" dev
done
MODES=("$MONO" "$NOICONS")
state project 'a build running' 'Node.js (build)' build
state project 'icon style' 'Node.js (dev)' dev '' 'PROJECT_STYLE="icon"'

state model 'thinking with effort' 'MODEL: Opus THINK: On (high)' '' \
    '{"thinking":{"enabled":true},"effort":{"level":"high"}}' 'MODEL_SHOW_THINKING="true"'
state model 'thinking without effort' 'MODEL: Opus THINK: On' '' \
    '{"thinking":{"enabled":true}}' 'MODEL_SHOW_THINKING="true"'
state model 'effort without thinking' 'MODEL: Opus THINK: low' '' \
    '{"effort":{"level":"low"}}' 'MODEL_SHOW_THINKING="true"'

# shellcheck disable=SC2016 # the dollar amounts are literal text
state cost 'cost, burn rate and token rate' 'COST: $1.24 @$24.80/h 51ktpm' '' \
    '{"cost":{"total_cost_usd":1.24,"total_duration_ms":180000},"context_window":{"total_input_tokens":150000,"total_output_tokens":4000}}'
state cost 'token rate alone' '51ktpm' '' \
    '{"cost":{"total_duration_ms":180000},"context_window":{"total_input_tokens":150000,"total_output_tokens":4000}}'

state rate-limits 'healthy and medium' '5h:10% [OK] 7d:60% [MED]' '' "$(rates 10 60)"
state rate-limits 'high and critical with bars' '80% [HIGH] 7d:' '' "$(rates 80 96)" 'RATE_SHOW_PROGRESS_BAR="true"'
# shellcheck disable=SC2016 # the dollar amounts are literal text
state rate-limits 'gateway spend' 'spend:$1.00/$10.00 (10% [OK])' '' \
    '{"rate_limits":{"spend_limit":{"used_percentage":10,"used_usd":1,"limit_usd":10}}}'
state rate-limits 'no reading' '5h:-- 7d:--' ''
# Dots asks for a glyph ASCII mode cannot print, on both status scales.
MODES=("$DOTS")
state context 'critical with dots' '[CRIT]' '' "$(ctx 190000)"
state rate-limits 'every band with dots' '5h:96% [CRIT] 7d:80% [HIGH]' '' "$(rates 96 80)"
MODES=("$MONO" "$NOICONS")
usage='{"five_hour":{"utilization":42},"seven_day":{"utilization":10}}'
seed_cooldown() { seed "$1" rate_limits_backoff 300; }
SEED=seed_cooldown state rate-limits 'cooldown with nothing cached' 'WAIT: API cooldown' ''
seed_cached_cooldown() {
    seed "$1" rate_limits_backoff 300
    seed "$1" rate_limits_usage "$usage" 600
}
SEED=seed_cached_cooldown state rate-limits 'cached reading in cooldown' '5h:42%~10m [OK] 7d:10%~10m [OK] WAIT' ''
SEED=

# Reset times and projections need a clock: each offset below leaves most of a
# minute before the text it expects changes.
NOW=$(date +%s)
R5=$((NOW + 9055)) R7=$((NOW + 273700))
# limits <5h %> <7d %> <5h reset> <7d reset>
limits() {
    printf '{"rate_limits":{"five_hour":{"used_percentage":%s,"resets_at":%s},"seven_day":{"used_percentage":%s,"resets_at":%s}}}' \
        "$1" "$3" "$2" "$4"
}
state rate-limits 'reset times' '=5h:10% [OK] (2h 30m) 7d:20% [OK] (3d 4h)' '' "$(limits 10 20 "$R5" "$R7")"
state rate-limits 'resets within hours' '=5h:10% [OK] (30m) 7d:20% [OK] (2h 0m)' '' \
    "$(limits 10 20 $((NOW + 1855)) $((NOW + 7255)))"
state rate-limits 'reset times turned off' '=5h:10% [OK] 7d:20% [OK]' '' "$(limits 10 20 "$R5" "$R7")" \
    'RATE_SHOW_TIME_REMAINING="false"'
state rate-limits 'compact module' '=5h:10% [OK] 7d:20% [OK]' '' "$(limits 10 20 "$R5" "$R7")" 'RATE_COMPACT="true"'
state rate-limits 'compact line' '=5h:10%[OK] 7d:20%[OK]' '' "$(limits 10 20 "$R5" "$R7")" 'DISPLAY_MODE="compact"'
state rate-limits 'five-hour window over' '=5h:-- 7d:20% [OK] (3d 4h)' '' "$(limits 10 20 $((NOW - 10)) "$R7")"
state rate-limits 'seven-day window over' '=5h:10% [OK] (2h 30m) 7d:--' '' "$(limits 10 20 "$R5" $((NOW - 10)))"
state rate-limits 'five-hour window alone' '=5h:10% [OK]' '' "$(rates 10 20)" 'RATE_SHOW_7D="false"'
state rate-limits 'seven-day window alone' '=7d:20% [OK]' '' "$(rates 10 20)" 'RATE_SHOW_5H="false"'
# seed_history: the window's first reading, HIST_AGO seconds ago. The render
# adds the second one and projects from the two.
seed_history() {
    printf '%s,%s,%s,%s,%s\n' "$((NOW - HIST_AGO))" "$HIST_5H" "$HIST_7D" \
        "$(jq -rn --argjson t "$R5" '$t | todate')" "$(jq -rn --argjson t "$R7" '$t | todate')" \
        > "$1/.usage_history" && chmod 600 "$1/.usage_history" || exit 1
}
projection=$(limits 60 40 "$R5" "$R7")
SEED=seed_history
HIST_AGO=3600 HIST_5H=50 HIST_7D=40 state rate-limits 'five-hour projection, warning' \
    '=5h:60% [MED] [WARN] (2h 30m) 7d:40% [OK] (3d 4h)' '' "$projection"
HIST_AGO=3600 HIST_5H=30 HIST_7D=40 state rate-limits 'five-hour projection, critical' \
    '=5h:60% [MED] [CRIT] (2h 30m) 7d:40% [OK] (3d 4h)' '' "$projection"
HIST_AGO=50000 HIST_5H=60 HIST_7D=30 state rate-limits 'seven-day projection, warning' \
    '=5h:60% [MED] (2h 30m) 7d:40% [OK] [WARN] (3d 4h)' '' "$projection"
HIST_AGO=50000 HIST_5H=60 HIST_7D=10 state rate-limits 'seven-day projection, critical' \
    '=5h:60% [MED] (2h 30m) 7d:40% [OK] [CRIT] (3d 4h)' '' "$projection"
HIST_AGO=3600 HIST_5H=30 HIST_7D=40 state rate-limits 'projection turned off' \
    '=5h:60% [MED] (2h 30m) 7d:40% [OK] (3d 4h)' '' "$projection" 'RATE_SHOW_PROJECTION="false"'
MODES=("$DOTS")
HIST_AGO=3600 HIST_5H=30 HIST_7D=40 state rate-limits 'projection with dots' \
    '=5h:60% [MED] [CRIT] (2h 30m) 7d:40% [OK] (3d 4h)' '' "$projection"
MODES=("$MONO" "$NOICONS")
SEED=

# Gateway spend with only some of its readings.
spend() { printf '{"rate_limits":{"spend_limit":%s}}' "$1"; }
# shellcheck disable=SC2016 # the dollar amounts are literal text
state rate-limits 'spend amounts without a percentage' '=5h:-- 7d:-- spend:$1.00/$10.00' '' \
    "$(spend '{"used_usd":1,"limit_usd":10}')"
state rate-limits 'spend percentage alone' '=5h:-- 7d:-- spend:90% [HIGH]' '' "$(spend '{"used_percentage":90}')"
state rate-limits 'spend against a limit under a cent' '=5h:-- 7d:-- spend:50% [MED]' '' \
    "$(spend '{"used_percentage":50,"used_usd":1,"limit_usd":0.001}')"
# shellcheck disable=SC2016 # the dollar amounts are literal text
state rate-limits 'usage status turned off' '=5h:10% 7d:60% spend:$1.00/$10.00 (10%)' '' \
    '{"rate_limits":{"five_hour":{"used_percentage":10},"seven_day":{"used_percentage":60},"spend_limit":{"used_percentage":10,"used_usd":1,"limit_usd":10}}}' \
    'RATE_SHOW_USAGE_STATUS="false"'
# shellcheck disable=SC2016 # the dollar amounts are literal text
SEED=seed_cooldown state rate-limits 'cooldown with spend' 'm spend:$1.00/$10.00' '' \
    "$(spend '{"used_usd":1,"limit_usd":10}')"

# Readings from the usage API: cached, stale and freshly fetched.
seed_cached() { seed "$1" rate_limits_usage "$CACHED" "${CACHED_AGE:-0}"; }
SEED=seed_cached
CACHED=$usage CACHED_AGE=600 state rate-limits 'stale cached reading' '=5h:42%~10m [OK] 7d:10%~10m [OK]' ''
CACHED='{"five_hour":{"utilization":42,"resets_at":"2099-01-01T00:00:00Z"},"seven_day":{"utilization":10,"resets_at":"2099-01-01T00:00:00Z"}}' \
    state rate-limits 'cached reset times' '=5h:42% [OK] (5h 0m) 7d:10% [OK] (7d 0h)' ''
CACHED='{"five_hour":{"utilization":42,"resets_at":"2000-01-01T00:00:00Z"},"seven_day":{"utilization":10}}' \
    state rate-limits 'cached window over' '=5h:-- 7d:10% [OK]' ''
CACHED='not json' state rate-limits 'unreadable cache' '=5h:-- 7d:--' ''
# The token is a placeholder and curl is a stub: nothing leaves the machine.
seed_credentials() {
    printf '{"claudeAiOauth":{"accessToken":"placeholder"}}\n' > "$1/.credentials.json" &&
        chmod 600 "$1/.credentials.json" || exit 1
}
# shellcheck disable=SC2016 # expanded by the stub
stubs api-ok curl 'while [ $# -gt 0 ]; do [ "$1" = -o ] && out=$2; shift; done; cat > /dev/null
echo "{\"five_hour\":{\"utilization\":42},\"seven_day\":{\"utilization\":10}}" > "$out"; printf 200'
stubs api-limited curl 'cat > /dev/null; printf 429'
SEED=seed_credentials
state rate-limits 'fetched reading' '=5h:42% [OK] 7d:10% [OK]' api-ok
state rate-limits 'refused by the API' '=5h:-- 7d:--' api-limited
SEED=

# skip <what> <reason>: a state this host cannot run.
skip() { printf 'SKIP: %s (%s)\n' "$1" "$2"; }

state time 'date and time' 'DATE: ' ''
state time 'compact' 'TIME: ' '' '' 'DISPLAY_MODE="compact"'

state battery 'charging' 'BAT: 73% AC' ''
state battery 'low, on battery power' '=LOW: 15%' batt-low
state battery 'critical, on battery power' '=CRIT: 5%' batt-crit
state battery 'charging without a number' 'BAT: AC' '' '' 'BATTERY_SHOW_PERCENTAGE="false"'
state battery 'no reading' 'BAT: --' batt-gone

state cpu 'reading' 'CPU: 25% [OK]' ''
state cpu 'no reading' 'CPU: --' none
state memory 'reading' 'MEM: 25% [OK]' ''
state memory 'used and total' 'MEM: 2G/8G' '' '' 'MEMORY_SHOW_USED="true"'
state memory 'no reading' 'MEM: --' none
state disk 'reading' 'DISK: 50% [OK]' ''
state disk 'free space' 'DISK: 40G free' '' '' 'DISK_SHOW_FREE="true"'
state disk 'no reading' 'DISK: --' none
state network 'address and SSID' 'NET: 192.0.2.4 (Golden Wi-Fi)' '' '' 'NETWORK_SHOW_SSID="true"'
state network 'no reading' 'NET: --' none
state uptime 'uptime and load' 'UP: ' '' '' 'UPTIME_SHOW_LOAD="true"'
state uptime 'no reading' 'UP: --' none
state load 'reading' 'LOAD: 0.50 0.35 0.20 [OK]' '' '' 'LOAD_SHOW_ALL="true"'
state load 'no reading' 'LOAD: --' none
state temperature 'celsius' 'TEMP: 62C [OK]' ''
state temperature 'fahrenheit' 'TEMP: 143F' '' '' 'TEMP_UNITS="F"'
state temperature 'no reading' 'TEMP: --' none
state brightness 'reading with a bar' 'BRT: 50% ' '' '' 'BRIGHTNESS_SHOW_BAR="true"'
state brightness 'no reading' 'BRT: --' none
state processes 'count with status' 'PROC: 1 [OK]' '' '' 'PROC_SHOW_STATUS="true"'
state processes 'no reading' 'PROC: --' none
state docker 'containers running' 'DOCKER: 1 running [OK]' ''
state docker 'idle' 'DOCKER: 0 running [-]' docker-idle
state docker 'no reading' 'DOCKER: --' none
state node 'version and nvm' 'NODE: 20.0.0 (nvm)' '' '' 'NODE_SHOW_NVM="true"'
state node 'no reading' 'NODE: --' none
state timezone 'two zones' 'TOK: ' '' '' 'TIMEZONE_ZONES="UTC,Asia/Tokyo"'

# The Linux branches. /proc and /sys are not there to fake on every host, so
# the tools that read them answer for them, and pass everything else through.
real_grep=$(type -P grep) real_cut=$(type -P cut) real_cat=$(type -P cat)
stubs linux grep "case \"\$*\" in
    *MemTotal*) echo 'MemTotal: 8388608 kB' ;;
    *MemAvailable*) echo 'MemAvailable: 6291456 kB' ;;
    */proc/stat*)
        if [ -f \"\$TMPDIR/stat-read\" ]; then echo 'cpu 125 0 100 875'
        else : > \"\$TMPDIR/stat-read\"; echo 'cpu 100 0 100 800'; fi ;;
    *) exec $real_grep \"\$@\" ;;
esac"
stubs linux cut "case \"\$*\" in */proc/uptime) echo 90000 ;; *) exec $real_cut \"\$@\" ;; esac"
stubs linux cat "case \"\$*\" in */sys/class/thermal/*) echo 62000 ;; *) exec $real_cat \"\$@\" ;; esac"
stubs linux sensors "echo 'Core 0:       +62.0°C  (high = +80.0°C)'"
stubs linux nproc 'echo 4'
stubs linux hostname 'echo 192.0.2.4'
stubs linux xbacklight 'echo 50'
stubs linux-none grep "case \"\$*\" in */proc/*) exit 1 ;; *) exec $real_grep \"\$@\" ;; esac"
stubs linux-none cut "case \"\$*\" in */proc/*) exit 1 ;; *) exec $real_cut \"\$@\" ;; esac"
stubs linux-none cat "case \"\$*\" in */sys/class/thermal/*) exit 1 ;; *) exec $real_cat \"\$@\" ;; esac"
for tool in sensors nproc hostname uptime xbacklight; do stubs linux-none "$tool" 'exit 1'; done

STATE_OS=linux
state cpu 'reading' 'CPU: 25% [OK]' linux
state cpu 'no reading' 'CPU: --' linux-none
state memory 'reading' 'MEM: 25% [OK]' linux
state memory 'used and total' 'MEM: 2G/8G' linux '' 'MEMORY_SHOW_USED="true"'
state memory 'no reading' 'MEM: --' linux-none
state uptime 'uptime and load' 'UP: 1d 1h [0.50]' linux '' 'UPTIME_SHOW_LOAD="true"'
state uptime 'no reading' 'UP: --' linux-none
state load 'reading' 'LOAD: 0.50 0.35 0.20 [OK]' linux '' 'LOAD_SHOW_ALL="true"'
state load 'no reading' 'LOAD: --' linux-none
state temperature 'celsius' 'TEMP: 62C [OK]' linux
state temperature 'fahrenheit' 'TEMP: 143F' linux '' 'TEMP_UNITS="F"'
state temperature 'no reading' 'TEMP: --' linux-none
state network 'address' '=NET: 192.0.2.4' linux '' 'NETWORK_SHOW_SSID="true"'
state network 'no reading' 'NET: --' linux-none
# A host's own backlight files and /proc cannot be replaced.
if compgen -G '/sys/class/backlight/*/brightness' > /dev/null; then
    skip 'brightness on Linux' "this host's own backlight would be read"
else
    state brightness 'reading with a bar' 'BRT: 50% ' linux '' 'BRIGHTNESS_SHOW_BAR="true"'
    state brightness 'no reading' 'BRT: --' linux-none
fi
if [ -d /proc/self ]; then
    state processes 'count with status' ' [OK]' '' '' 'PROC_SHOW_STATUS="true"' \
        'PROC_WARNING_THRESHOLD="1000000"' 'PROC_CRITICAL_THRESHOLD="1000000"'
else
    skip 'processes on Linux' 'no /proc on this host, so the ps branch above is all there is'
fi
STATE_OS=

# Every symbol wttr.in's %c prints, and the words that stand for them.
index=0
MODES=("$NOICONS")
for pair in '☀️:clear' '⛅️:partly cloudy' '☁️:cloudy' '🌫:fog' '🌧:rain' '🌦:light rain' \
    '❄️:heavy snow' '🌨:light snow' '🌩:storm' '⛈:storm' '✨:--' '🌪:--'; do
    index=$((index + 1))
    weather_is "sky-$index" "${pair%%:*}+72°F"
    state weather "condition $index reads ${pair#*:}" "${pair#*:} 72F" "sky-$index"
done
MODES=("$MONO" "$NOICONS")
state weather 'condition alone' 'clear' '' '' 'WEATHER_SHOW_TEMP="false"'
state weather 'temperature alone' '=72F' sky-1 '' 'WEATHER_SHOW_COND="false"'
state weather 'no reading' '--' none

settle

# A module missing from the states above fails here, so a new one cannot skip
# the rule.
ALL=
for file in "$PROJECT_ROOT"/modules/*.sh; do
    id=$(sed -n 's/^# @cortado-module //p' "$file")
    [ -n "$id" ] || continue
    ALL="$ALL${ALL:+,}$id"
    case "$COVERED" in
        *" $id "*) pass "$id lists its ASCII states" ;;
        *) fail "$id has no ASCII states here: add one for each thing it can print" ;;
    esac
done

# Everything at once, which also renders any module not listed yet.
FLAGS=("MODULE_ORDER=\"$ALL\"" 'LAYOUT_MODE="none"' 'MODEL_SHOW_THINKING="true"')
for id in $(printf '%s' "$ALL" | tr ',a-z-' ' A-Z_'); do FLAGS+=("MODULE_$id=\"true\""); done
full='{"session_id":"ascii","thinking":{"enabled":true},"context_window":{"context_window_size":200000,"current_usage":{"input_tokens":150000}},"rate_limits":{"five_hour":{"used_percentage":96},"seven_day":{"used_percentage":63}},"cost":{"total_cost_usd":1,"total_duration_ms":60000}}'
mask_clock() {
    sed -E 's/[0-9]{2}:[0-9]{2}( [AP]M)?/--:--/g; s/DATE: [0-9/]+/DATE: -/g; s/UP: [0-9]+d( [0-9]+h)?/UP: -/g'
}
assert_eq 'the clock mask hides a minute, a day and an hour of uptime passing' \
    "$(echo 'DATE: 12/25 TIME: 11:59 PM | UTC: 23:59 | UP: 328d 7h | 5h:96% 7d:63%' | mask_clock)" \
    "$(echo 'DATE: 12/26 TIME: 12:00 AM | UTC: 00:00 | UP: 328d 8h | 5h:96% 7d:63%' | mask_clock)"
everything() {
    local sb="$1" tries=60 out
    shift
    while :; do
        out=$(render "$sb" '' "$(payload "$full")" "${FLAGS[@]}" "$@")
        tries=$((tries - 1))
        # Every tool answers, so an absent reading is a probe that has not
        # landed. The monochrome progress bar has "-" cells of its own.
        case "$out" in *': --'*|*'| --'*|*'|--'*) ;; *) break ;; esac
        [ "$tries" -gt 0 ] || break
        sleep 0.1
    done
    # The date, the clocks and the uptime can move on between two renders.
    printf '%s\n' "$out" | mask_clock
}
# An installer writes its own cortado.conf with no glyph settings, so a theme
# fills them there.
mkdir "$TEST_BASE/installed" || exit 1
cp -R "$PROJECT_ROOT/cortado.sh" "$PROJECT_ROOT/VERSION" "$PROJECT_ROOT/lib" "$PROJECT_ROOT/modules" \
    "$TEST_BASE/installed/" || exit 1
# Each install and display mode shares one config dir, so its renders run in turn.
looks() {
    local out="$1" display="$2" theme sb
    sb=$(new_sandbox) || exit 1
    seed "$sb" update_check available:99.0.0
    everything "$sb" 'USE_ICONS="false"' "DISPLAY_MODE=\"$display\"" > "$out.base"
    for theme in minimal vibrant nerd; do
        everything "$sb" 'USE_ICONS="false"' "DISPLAY_MODE=\"$display\"" "COLOR_THEME=\"$theme\"" > "$out.$theme"
    done
    everything "$sb" 'COLOR_THEME="monochrome"' "DISPLAY_MODE=\"$display\"" > "$out.monochrome"
}
for install in packaged:"$PROJECT_ROOT" installed:"$TEST_BASE/installed"; do
    for display in normal compact; do
        throttle
        RENDER_ROOT=${install#*:} looks "$TEST_BASE/results/${install%%:*}-$display" "$display" &
    done
done
wait
for install in packaged installed; do
    for display in normal compact; do
        label="all modules, $install, $display"
        base=$(cat "$TEST_BASE/results/$install-$display.base")
        assert_contains "$label: the whole line renders" 'BAT: ' "$base"
        assert_ascii "$label" "$base"
        for theme in minimal vibrant nerd; do
            assert_eq "$label: USE_ICONS=false looks the same under $theme" "$base" \
                "$(cat "$TEST_BASE/results/$install-$display.$theme")"
        done
        assert_ascii "$label, monochrome" "$(cat "$TEST_BASE/results/$install-$display.monochrome")"
    done
done
RENDER_ROOT=

# A project config may ask for ASCII too.
mkdir "$TEST_BASE/ascii-project" && : > "$TEST_BASE/ascii-project/package.json" || exit 1
printf '%s\n' 'COLOR_THEME="monochrome"' > "$TEST_BASE/ascii-project/.cortado.conf"
sb=$(new_sandbox) || exit 1
out=$(render "$sb" dev "$(PAYLOAD_DIR="$TEST_BASE/ascii-project" payload "$(ctx 150000)")" \
    'MODULE_ORDER="context,project,battery"' 'LAYOUT_MODE="none"')
assert_contains 'a project theme renders ASCII marks' '(10k->compact) | Node.js (dev) | BAT: 73% AC' "$out"
assert_ascii 'a project monochrome theme' "$out"

# Text that is data, and glyphs the user chose, are printed as they are.
mkdir "$TEST_BASE/café" || exit 1
sb=$(new_sandbox) || exit 1
out=$(PAYLOAD_DIR="$TEST_BASE/café" render "$sb" '' "$(PAYLOAD_DIR="$TEST_BASE/café" payload \
    '{"model":{"display_name":"Opus ✳"}}')" 'MODULE_ORDER="directory,model"' 'USE_ICONS="false"' \
    'LAYOUT_MODE="none"' 'SEPARATOR=" • "')
assert_eq 'folder names, model names and the separator are kept' 'DIR: café • MODEL: Opus ✳' "$out"

sb=$(new_sandbox) || exit 1
out=$(render "$sb" git-all "$(payload "$(ctx 150000)")" 'MODULE_ORDER="context,git,project,battery"' \
    'USE_ICONS="false"' 'LAYOUT_MODE="none"' 'GIT_CACHE_TTL="0"' 'CONTEXT_COMPACT_ICON="✂"' \
    'GIT_SYMBOL_MODIFIED="M"' 'GIT_SYMBOL_STAGED="✔"' 'PROJECT_DEV_ICON="srv"' \
    'BATTERY_CHARGING_ICON="⌁"' 'STATUS_RED="‼"')
assert_contains 'a chosen compact mark is kept' '->✂)' "$out"
assert_contains 'chosen git symbols are kept' '[M+✔]' "$out"
assert_contains 'a chosen charging mark is kept' 'BAT: 73% ⌁' "$out"
assert_contains 'a chosen status mark is kept' '75% ‼' "$out"

sb=$(new_sandbox) || exit 1
out=$(render "$sb" dev "$(payload)" 'MODULE_ORDER="project"' 'USE_ICONS="false"' 'PROJECT_DEV_ICON="srv"')
assert_eq 'a chosen dev mark is kept' 'Node.js srv' "$out"

# The preview helpers follow the line.
preview=$(
    # shellcheck source=modules/utils.sh
    . "$PROJECT_ROOT/modules/utils.sh"
    USE_ICONS=false STATUS_STYLE=emoji
    for theme in default minimal vibrant nerd; do
        printf '%s:%s:%s ' "$theme" "$(theme_default_icon model "$theme")" "$(theme_status_glyph "$theme")"
    done
)
assert_eq 'the config preview shows the ASCII labels' \
    'default:MODEL::[OK] minimal:MODEL::[OK] vibrant:MODEL::[OK] nerd:MODEL::[OK] ' "$preview"

printf '\nResults: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
