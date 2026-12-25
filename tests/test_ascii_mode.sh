#!/bin/bash
# ABOUTME: ASCII mode (USE_ICONS=false, or the monochrome theme) prints no
# ABOUTME: character outside ASCII except the progress bar, in any module state.
# Renders run cortado.sh with the packaged cortado.conf, which sets every glyph,
# so a module that prints a configured symbol unchanged fails here, and again
# without it, as an installer's copy runs, so a theme's own glyphs do too. A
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
render() {
    local sb="$1" state="$2" input="$3" path="$TEST_BASE/bin:$PATH"
    shift 3
    [ -z "$state" ] || path="$TEST_BASE/stubs/$state:$path"
    printf '%s\n' "$@" > "$sb/cortado.conf" && chmod 600 "$sb/cortado.conf" || return 1
    printf '%s' "$input" | env -i PATH="$path" HOME="$TEST_BASE/home" TMPDIR="$sb" LC_ALL=C.UTF-8 TZ=UTC \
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

# state <module> <description> <expected text> [stub-state] [payload-json]
# [config line]...  SEED runs on each new config dir. A probe module reads "--"
# until its refresh lands, so those renders repeat while it still does.
state() {
    local module="$1" name="$2" expect="$3" stub="$4" extra="${5:-}" mode label sb input out tries flag
    shift 4
    [ "$#" -eq 0 ] || shift
    COVERED="$COVERED$module "
    flag="MODULE_$(printf '%s' "$module" | tr 'a-z-' 'A-Z_')"
    input=$(payload "$extra") || exit 1
    for mode in "${MODES[@]}"; do
        case "$mode" in
            "$MONO") label=monochrome ;;
            "$NOICONS") label=USE_ICONS=false ;;
            *) label='USE_ICONS=false, dots' ;;
        esac
        sb=$(new_sandbox) || exit 1
        [ -z "${SEED:-}" ] || $SEED "$sb"
        tries=1
        case "$module" in cpu|load|brightness|processes|docker|node|weather|network) tries=30 ;; esac
        while :; do
            out=$(render "$sb" "$stub" "$input" "MODULE_ORDER=\"$module\"" "$flag=\"true\"" \
                "$mode" 'LAYOUT_MODE="none"' 'GIT_CACHE_TTL="0"' "$@")
            tries=$((tries - 1))
            case "$out" in *"$expect"*) break ;; *--*) ;; *) break ;; esac
            [ "$tries" -gt 0 ] || break
            sleep 0.1
        done
        assert_contains "$module, $name ($label) is reached" "$expect" "$out"
        assert_ascii "$module, $name ($label)" "$out"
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

state time 'date and time' 'DATE: ' ''
state time 'compact' 'TIME: ' '' '' 'DISPLAY_MODE="compact"'

state battery 'charging' 'BAT: 73% CHG' ''
state battery 'low' 'LOW: 15%' batt-low
state battery 'critical' 'CRIT: 5%' batt-crit
state battery 'charging without a number' 'BAT: CHG' '' '' 'BATTERY_SHOW_PERCENTAGE="false"'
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
state weather 'no reading' '--' none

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
everything() {
    local sb="$1" tries=60 out
    shift
    while :; do
        out=$(render "$sb" '' "$(payload "$full")" "${FLAGS[@]}" "$@")
        tries=$((tries - 1))
        case "$out" in *'CPU: --'*|*'DOCKER: --'*|*'NODE: --'*|*'LOAD: --'*|*'BRT: --'*|*'PROC: --'*|*'NET: --'*) ;; *) break ;; esac
        [ "$tries" -gt 0 ] || break
        sleep 0.1
    done
    # The clock, the session notice and the update check differ between renders.
    printf '%s\n' "$out" | sed -E 's/(DATE|TIME): [0-9/]+( [AP]M)?/\1: -/g; s/[0-9]{2}:[0-9]{2}( [AP]M)?/--:--/g'
}
# An installer writes its own cortado.conf with no glyph settings, so a theme
# fills them there.
mkdir "$TEST_BASE/installed" || exit 1
cp -R "$PROJECT_ROOT/cortado.sh" "$PROJECT_ROOT/VERSION" "$PROJECT_ROOT/lib" "$PROJECT_ROOT/modules" \
    "$TEST_BASE/installed/" || exit 1
for install in packaged:"$PROJECT_ROOT" installed:"$TEST_BASE/installed"; do
    RENDER_ROOT=${install#*:}
    for display in normal compact; do
        label="all modules, ${install%%:*}, $display"
        sb=$(new_sandbox) || exit 1
        seed "$sb" update_check available:99.0.0
        base=$(everything "$sb" 'USE_ICONS="false"' "DISPLAY_MODE=\"$display\"")
        assert_contains "$label: the whole line renders" 'BAT: ' "$base"
        assert_ascii "$label" "$base"
        for theme in minimal vibrant nerd; do
            assert_eq "$label: USE_ICONS=false looks the same under $theme" "$base" \
                "$(everything "$sb" 'USE_ICONS="false"' "DISPLAY_MODE=\"$display\"" "COLOR_THEME=\"$theme\"")"
        done
        assert_ascii "$label, monochrome" \
            "$(everything "$sb" 'COLOR_THEME="monochrome"' "DISPLAY_MODE=\"$display\"")"
    done
done
RENDER_ROOT=

# A project config may ask for ASCII too.
mkdir "$TEST_BASE/ascii-project" && : > "$TEST_BASE/ascii-project/package.json" || exit 1
printf '%s\n' 'COLOR_THEME="monochrome"' > "$TEST_BASE/ascii-project/.cortado.conf"
sb=$(new_sandbox) || exit 1
out=$(render "$sb" dev "$(PAYLOAD_DIR="$TEST_BASE/ascii-project" payload "$(ctx 150000)")" \
    'MODULE_ORDER="context,project,battery"' 'LAYOUT_MODE="none"')
assert_contains 'a project theme renders ASCII marks' '(10k->compact) | Node.js (dev) | BAT: 73% CHG' "$out"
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
