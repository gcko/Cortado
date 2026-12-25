#!/bin/bash
# ABOUTME: What the default, minimal, vibrant and nerd themes print for healthy,
# ABOUTME: critical and missing readings, and which settings win over a theme.
# Whole lines are compared, with the packaged cortado.conf and with a config as
# install.sh writes it. monochrome belongs to tests/test_ascii_mode.sh.
set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$TEST_DIR/.." && pwd)"
# shellcheck source=tests/lib/assert.sh
. "$TEST_DIR/lib/assert.sh" plain
TEST_BASE=$(mktemp -d) || exit 1
trap 'rm -rf "$TEST_BASE"' EXIT
mkdir -p "$TEST_BASE/bin" "$TEST_BASE/none" "$TEST_BASE/busy" "$TEST_BASE/home" "$TEST_BASE/docker-config" \
    "$TEST_BASE/ws/cortado" "$TEST_BASE/installed" || exit 1
: > "$TEST_BASE/ws/cortado/package.json"

# The golden stub answers for every host tool; date stays real, so the clock
# text comes from the date formats in the config.
cp "$TEST_DIR/golden/tool" "$TEST_BASE/bin/stub" && chmod +x "$TEST_BASE/bin/stub" || exit 1
for tool in brightness curl df iostat ipconfig networksetup node osx-cpu-temp ps sysctl uptime vm_stat; do
    ln -s stub "$TEST_BASE/bin/$tool"
done
stub() { printf '#!/bin/sh\n%s\n' "$3" > "$TEST_BASE/$1/$2" && chmod +x "$TEST_BASE/$1/$2" || exit 1; }
# shellcheck disable=SC2016 # The stub expands these.
stub bin pgrep 'case "${FAKE_SERVER:-}:$*" in dev:*dev*|build:*build*) exit 0 ;; esac; exit 1'
# shellcheck disable=SC2016 # The stub expands these.
stub bin pmset '[ -n "${FAKE_BATTERY:-}" ] || exit 1; printf "%s\n" "Now drawing from '\''${FAKE_POWER:-Battery} Power'\''" " -InternalBattery-0 $FAKE_BATTERY%; x;"'
stub bin git 'case "$*" in
    "rev-parse --git-dir") echo .git ;;
    "symbolic-ref --short HEAD") echo main ;;
    "status --porcelain") printf "%s\n" " M a" " M b" " M c" ;;
    *) exit 1 ;;
esac'
# shellcheck disable=SC2016 # The stub expands these.
stub bin docker '[ "$1" = info ] || [ -z "${FAKE_CONTAINER:-}" ] || echo "$FAKE_CONTAINER"'
for tool in brightness curl df docker iostat ioreg ipconfig istats networksetup node osx-cpu-temp ps smctemp \
    sysctl uptime vm_stat; do
    stub none "$tool" 'exit 1'
done

# An installed copy has no packaged cortado.conf; install.sh writes this one.
cp -R "$PROJECT_ROOT/cortado.sh" "$PROJECT_ROOT/VERSION" "$PROJECT_ROOT/lib" "$PROJECT_ROOT/modules" \
    "$TEST_BASE/installed/" || exit 1
INSTALLER_CONFIG=('USE_ICONS="true"' 'DISPLAY_MODE="normal"' 'STATUS_STYLE="emoji"' \
    'PROGRESS_BAR_FILLED="█"' 'PROGRESS_BAR_EMPTY="░"' 'SEPARATOR=" | "' 'PROGRESS_BAR_WIDTH=8')

# render <payload> <config line>...
# TREE picks the copy, STUBS goes before the usual stubs on PATH, and SB reuses
# a config directory.
render() {
    local input="$1" sb="${SB:-}" BOUNDED
    shift
    if [ -z "$sb" ]; then
        sb=$(mktemp -d "$TEST_BASE/render.XXXXXX") && mkdir -m 700 "$sb/cortado-cache" || return 1
    fi
    printf '%s\n' 'LAYOUT_MODE="none"' 'TIME_DATE_FORMAT="12/25"' 'TIME_TIME_FORMAT="02:30 PM"' "$@" \
        > "$sb/cortado.conf" && chmod 600 "$sb/cortado.conf" || return 1
    bounded_prefix
    printf '%s' "$input" | env -i CORTADO_OS=darwin RENDER_TIMEOUT=60 HOME="$TEST_BASE/home" TMPDIR="$sb" \
        PATH="${STUBS:+$STUBS:}$TEST_BASE/bin:$PATH" LC_ALL=C.UTF-8 TZ=UTC CLAUDE_CONFIG_DIR="$sb" \
        DOCKER_CONFIG="$TEST_BASE/docker-config" FAKE_BATTERY="${FAKE_BATTERY:-}" FAKE_POWER="${FAKE_POWER:-}" \
        FAKE_SERVER="${FAKE_SERVER:-}" FAKE_CONTAINER="${FAKE_CONTAINER:-}" \
        APP_SANDBOX_CONTAINER_ID="${SANDBOXED:-}" \
        "${BOUNDED[@]}" /bin/bash "${TREE:-$PROJECT_ROOT}/cortado.sh" 2>&1
}

# payload <used %> <five-hour %> <seven-day %> <cost>
# The spare half minute keeps the time left from ticking over during a render.
payload() {
    local now
    now=$(date +%s)
    jq -cn --arg cwd "$TEST_BASE/ws/cortado" --argjson used "$1" --argjson five "$2" --argjson seven "$3" \
        --argjson cost "$4" --argjson now "$now" '{
            workspace: {current_dir: $cwd}, model: {display_name: "Opus 5.6"}, output_style: {name: "default"},
            cost: {total_cost_usd: $cost, total_duration_ms: 2126000},
            context_window: {context_window_size: 200000, used_percentage: $used,
                total_input_tokens: 400000, total_output_tokens: 25000,
                current_usage: {input_tokens: (2000 * $used)}},
            rate_limits: {five_hour: {used_percentage: $five, resets_at: ($now + 8130)},
                seven_day: {used_percentage: $seven, resets_at: ($now + 273630)}}}'
}
MISSING=$(jq -cn --arg cwd "$TEST_BASE/ws/cortado" '{workspace: {current_dir: $cwd},
    model: {display_name: "Opus 5.6"}, output_style: {name: "default"},
    context_window: {context_window_size: 200000}}') || exit 1

# Nerd Font glyphs, by name. An editor may not show them.
DIR=$'\xef\x81\xbc' TACHO=$'\xef\x83\xa4' SQUEEZE=$'\xef\x81\xa6' BRANCH=$'\xee\x82\xa0' FILE=$'\xef\x83\xb6'
CUBE=$'\xef\x86\xb2' HUBOT=$'\xef\x91\xb7' MONEY=$'\xef\x83\x96' BOLT=$'\xef\x83\xa7' CAL=$'\xef\x81\xb3'
CLOCK=$'\xef\x80\x97' FULL=$'\xef\x89\x80' QUARTER=$'\xef\x89\x83' EMPTY=$'\xef\x89\x84'

# shellcheck disable=SC2016 # The dollar amounts are literal text.
expected() {
    case "$1" in
        default-healthy) echo '📁 cortado | 📊 ███░░░░░ 42% 🟢 (76k→⚡) | 🌿 main [●] 📝 3 | 📦 Node.js | 🤖 Opus 5.6 | 💰 $1.24 @$2.09/h ⚡11ktpm | 5h:23% 🟢 (2h 15m) 7d:41% 🟢 (3d 4h) | 📅 12/25 🕐 02:30 PM | 🔋 87%' ;;
        default-critical) echo '📁 cortado | 📊 ██████░░ 78% 🔴 (4k→⚡) | 🌿 main [●] 📝 3 | 📦 Node.js | 🤖 Opus 5.6 | 💰 $9.80 @$16.59/h ⚡11ktpm | 5h:96% 🔴 (2h 15m) 7d:63% 🟡 (3d 4h) | 📅 12/25 🕐 02:30 PM | 🔴 8%' ;;
        default-missing) echo '📁 cortado | 📊 -- | 🌿 main [●] 📝 3 | 📦 Node.js | 🤖 Opus 5.6 | 5h:-- 7d:-- | 📅 12/25 🕐 02:30 PM | 🔋 --' ;;
        default-nothing) echo '📁 -- | 📊 -- | 🤖 Unknown | 5h:-- 7d:-- | 📅 12/25 🕐 02:30 PM | 🪫 15%' ;;
        minimal-healthy) echo 'cortado | ctx ━━━───── 42% · (76k→↻) | main [●] 3 | Node.js | Opus 5.6 | $1.24 @$2.09/h 11ktpm | 5h:23% · (2h 15m) 7d:41% · (3d 4h) | 12/25 02:30 PM | bat 87%' ;;
        minimal-critical) echo 'cortado | ctx ━━━━━━── 78% !!! (4k→↻) | main [●] 3 | Node.js | Opus 5.6 | $9.80 @$16.59/h 11ktpm | 5h:96% !!! (2h 15m) 7d:63% ! (3d 4h) | 12/25 02:30 PM | bat crit 8%' ;;
        minimal-missing) echo 'cortado | ctx -- | main [●] 3 | Node.js | Opus 5.6 | 5h:-- 7d:-- | 12/25 02:30 PM | bat --' ;;
        minimal-nothing) echo 'directory -- | ctx -- | model Unknown | 5h:-- 7d:-- | 12/25 02:30 PM | bat low 15%' ;;
        vibrant-healthy) echo '📂 cortado | 🎯 🟪🟪⬜⬜⬜ 42% ✅ (76k→🧹) | 🔀 main [●] 📝 3 | 📦 Node.js | 🧠 Opus 5.6 | 💸 $1.24 @$2.09/h ⚡11ktpm | 5h:23% ✅ (2h 15m) 7d:41% ✅ (3d 4h) | 📆 12/25 ⏰ 02:30 PM | 🔋 87%' ;;
        vibrant-critical) echo '📂 cortado | 🎯 🟪🟪🟪⬜⬜ 78% 🚨 (4k→🧹) | 🔀 main [●] 📝 3 | 📦 Node.js | 🧠 Opus 5.6 | 💸 $9.80 @$16.59/h ⚡11ktpm | 5h:96% 🚨 (2h 15m) 7d:63% 🔔 (3d 4h) | 📆 12/25 ⏰ 02:30 PM | 🚨 8%' ;;
        vibrant-missing) echo '📂 cortado | 🎯 -- | 🔀 main [●] 📝 3 | 📦 Node.js | 🧠 Opus 5.6 | 5h:-- 7d:-- | 📆 12/25 ⏰ 02:30 PM | 🔋 --' ;;
        vibrant-nothing) echo '📂 -- | 🎯 -- | 🧠 Unknown | 5h:-- 7d:-- | 📆 12/25 ⏰ 02:30 PM | 🪫 15%' ;;
        nerd-healthy) echo "$DIR cortado | $TACHO ▰▰▰▱▱▱▱▱ 42% ✓ (76k→$SQUEEZE) | $BRANCH main [●] $FILE 3 | $CUBE Node.js | $HUBOT Opus 5.6 | $MONEY \$1.24 @\$2.09/h $BOLT 11ktpm | 5h:23% ✓ (2h 15m) 7d:41% ✓ (3d 4h) | $CAL 12/25 $CLOCK 02:30 PM | $FULL 87%" ;;
        nerd-critical) echo "$DIR cortado | $TACHO ▰▰▰▰▰▰▱▱ 78% ✗ (4k→$SQUEEZE) | $BRANCH main [●] $FILE 3 | $CUBE Node.js | $HUBOT Opus 5.6 | $MONEY \$9.80 @\$16.59/h $BOLT 11ktpm | 5h:96% ✗ (2h 15m) 7d:63% ▲ (3d 4h) | $CAL 12/25 $CLOCK 02:30 PM | $EMPTY 8%" ;;
        nerd-missing) echo "$DIR cortado | $TACHO -- | $BRANCH main [●] $FILE 3 | $CUBE Node.js | $HUBOT Opus 5.6 | 5h:-- 7d:-- | $CAL 12/25 $CLOCK 02:30 PM | $FULL --" ;;
        nerd-nothing) echo "$DIR -- | $TACHO -- | $HUBOT Unknown | 5h:-- 7d:-- | $CAL 12/25 $CLOCK 02:30 PM | $QUARTER 15%" ;;
    esac
}

echo '=== the approved looks ==='
# look <theme> <state> [config line]...
look() {
    local theme="$1" input battery
    case "$2" in
        healthy) input=$(payload 42 23 41 1.24) battery=87 ;;
        critical) input=$(payload 78 96 63 9.80) battery=8 ;;
        missing) input=$MISSING battery= ;;
        nothing) input='{"model":{}}' battery=15 ;;
    esac
    shift 2
    FAKE_BATTERY=$battery render "$input" "$@" "COLOR_THEME=\"$theme\""
}
for theme in default minimal vibrant nerd; do
    for state in healthy critical missing nothing; do
        want=$(expected "$theme-$state")
        assert_eq "$theme, $state, packaged config" "$want" "$(look "$theme" "$state")"
        [ "$state" != nothing ] || continue
        assert_eq "$theme, $state, installer config" "$want" \
            "$(TREE="$TEST_BASE/installed" look "$theme" "$state" "${INSTALLER_CONFIG[@]}" \
                'MODULE_ORDER="sandbox,directory,context,git,project,model,cost,rate-limits,time,battery"')"
    done
done

echo '=== the other states ==='
RATES='MODULE_ORDER="rate-limits"'
levels() { render "$(payload 1 "$2" "$3" 0)" "COLOR_THEME=\"$1\"" "$RATES" 'RATE_SHOW_TIME_REMAINING="false"'; }
assert_eq 'minimal gets louder with each of four levels' '5h:10% · 7d:60% ! 5h:80% !! 7d:97% !!!' \
    "$(levels minimal 10 60) $(levels minimal 80 97)"
assert_eq 'vibrant has a shape for each of four levels' '5h:10% ✅ 7d:60% 🔔 5h:80% 🔥 7d:97% 🚨' \
    "$(levels vibrant 10 60) $(levels vibrant 80 97)"
assert_eq 'nerd marks each of four levels in plain Unicode' '5h:10% ✓ 7d:60% ▲ 5h:80% ▲▲ 7d:97% ✗' \
    "$(levels nerd 10 60) $(levels nerd 80 97)"

THINK='{"model":{"display_name":"Opus"},"thinking":{"enabled":true},"effort":{"level":"high"}}'
assert_eq 'minimal: thinking has no icon' 'Opus On · high' \
    "$(render "$THINK" 'COLOR_THEME="minimal"' 'MODULE_ORDER="model"' 'MODEL_SHOW_THINKING="true"')"
assert_eq 'nerd: thinking has a glyph' "$HUBOT Opus "$'\xef\x83\xab'' On · high' \
    "$(render "$THINK" 'COLOR_THEME="nerd"' 'MODULE_ORDER="model"' 'MODEL_SHOW_THINKING="true"')"
TPM='{"cost":{"total_duration_ms":180000},"context_window":{"total_input_tokens":150000,"total_output_tokens":4000}}'
assert_eq 'minimal: a token rate alone' '51ktpm' \
    "$(render "$TPM" 'COLOR_THEME="minimal"' 'MODULE_ORDER="cost"')"
assert_eq 'minimal: plugged in' 'bat 87% +' \
    "$(FAKE_BATTERY=87 FAKE_POWER=AC render '{}' 'COLOR_THEME="minimal"' 'MODULE_ORDER="battery"')"
assert_eq 'minimal: a dev server' 'Node.js dev' \
    "$(FAKE_SERVER=dev render "$MISSING" 'COLOR_THEME="minimal"' 'MODULE_ORDER="project"')"
assert_eq 'minimal: a build' 'Node.js build' \
    "$(FAKE_SERVER=build render "$MISSING" 'COLOR_THEME="minimal"' 'MODULE_ORDER="project"')"
assert_eq 'minimal: the icon-only project style still says something' 'Node.js' \
    "$(render "$MISSING" 'COLOR_THEME="minimal"' 'MODULE_ORDER="project"' 'PROJECT_STYLE="icon"')"
assert_eq 'nerd: the icon-only project style' "$CUBE" \
    "$(render "$MISSING" 'COLOR_THEME="nerd"' 'MODULE_ORDER="project"' 'PROJECT_STYLE="icon"')"
assert_eq 'minimal: git without a branch keeps no stray space' '[●] 3' \
    "$(render "$MISSING" 'COLOR_THEME="minimal"' 'MODULE_ORDER="git"' 'GIT_SHOW_BRANCH="false"')"
assert_eq 'minimal: a file count alone is named' 'git 3' \
    "$(render "$MISSING" 'COLOR_THEME="minimal"' 'MODULE_ORDER="git"' 'GIT_SHOW_BRANCH="false"' 'GIT_SHOW_STATUS="false"')"
# shellcheck disable=SC2016 # The dollar amounts are literal text.
assert_eq 'minimal: compact mode' 'cortado|ctx ━━━───── 42%· (76k→↻)|main [●]|Opus 5.6|$1.24|12/25 02:30 PM' \
    "$(render "$(payload 42 23 41 1.24)" 'COLOR_THEME="minimal"' 'DISPLAY_MODE="compact"' \
        'MODULE_ORDER="directory,context,git,model,cost,time"')"
assert_eq 'minimal: a folder label needs no second name' 'Dir: --' \
    "$(render '{}' 'COLOR_THEME="minimal"' 'MODULE_ORDER="directory"' 'DIRECTORY_STYLE="both"')"
stub none date 'case "$*" in "+12/25"*|"+02:30 PM") exit 1 ;; esac; exec /bin/date "$@"'
assert_eq 'minimal: a clock without a reading is named' 'time -- --' \
    "$(STUBS="$TEST_BASE/none" render '{}' 'COLOR_THEME="minimal"' 'MODULE_ORDER="time"')"
stub none git 'case "$*" in "rev-parse --git-dir") echo .git ;; "symbolic-ref --short HEAD") echo 2-fix ;; esac'
assert_eq 'minimal: a branch that starts with a digit is left alone' '2-fix' \
    "$(STUBS="$TEST_BASE/none" render "$MISSING" 'COLOR_THEME="minimal"' 'MODULE_ORDER="git"')"
stub none git 'case "$*" in "rev-parse --git-dir") echo .git ;; *) exit 1 ;; esac'
assert_eq 'minimal: an unreadable repository is named' 'git -- [--] / git [--]' \
    "$(STUBS="$TEST_BASE/none" render "$MISSING" 'COLOR_THEME="minimal"' 'MODULE_ORDER="git"') / $(
        STUBS="$TEST_BASE/none" render "$MISSING" 'COLOR_THEME="minimal"' 'MODULE_ORDER="git"' 'GIT_SHOW_BRANCH="false"')"

# Every module that reads the host, with every tool failing, and then answering.
HOST=cpu,memory,disk,network,uptime,load,temperature,brightness,processes,docker,node
HOST_ON=("MODULE_ORDER=\"$HOST\"")
for module in $(printf '%s' "$HOST" | tr ',a-z' ' A-Z'); do HOST_ON+=("MODULE_$module=\"true\""); done
assert_eq 'minimal: a missing host reading is named, never a status mark' \
    'cpu -- | mem -- | disk -- | net -- | up -- | load -- | temp -- | light -- | procs -- | docker -- | node --' \
    "$(STUBS="$TEST_BASE/none" render '{}' 'COLOR_THEME="minimal"' "${HOST_ON[@]}")"
assert_eq 'vibrant: a missing host reading has its icon, never a status mark' \
    '💻 -- | 🧮 -- | 💾 -- | 🌐 -- | ⏱️ -- | 📊 -- | 🌡️ -- | ☀️ -- | 🔄 -- | 🐳 -- | ⬢ --' \
    "$(STUBS="$TEST_BASE/none" render '{}' 'COLOR_THEME="vibrant"' "${HOST_ON[@]}")"
N=(); for bytes in '\xef\x8b\x9b' '\xee\x89\xa6' '\xef\x82\xa0' '\xef\x82\xac' '\xef\x80\x91' '\xef\x88\x81' \
    '\xef\x8b\x89' '\xef\x86\x85' '\xef\x82\x85' '\xef\x8c\x88' '\xee\x9c\x98'; do N+=("$(printf '%b' "$bytes")"); done
want=$(printf '%s -- | ' "${N[@]}")
assert_eq 'nerd: a missing host reading has its glyph, never a status mark' "${want% | }" \
    "$(STUBS="$TEST_BASE/none" render '{}' 'COLOR_THEME="nerd"' "${HOST_ON[@]}")"

# settled <container> <config line>...: repeat while a background reading lands.
settled() {
    local container="$1" tries=100 out SB
    shift
    SB=$(mktemp -d "$TEST_BASE/render.XXXXXX") && mkdir -m 700 "$SB/cortado-cache" || return 1
    while :; do
        out=$(FAKE_CONTAINER="$container" render '{}' "$@")
        tries=$((tries - 1))
        case "$out" in *--*) [ "$tries" -gt 0 ] || break ;; *) break ;; esac
        sleep 0.1
    done
    # The time since boot follows the real clock.
    printf '%s\n' "$out" | sed -E 's/[0-9]+d [0-9]+h/1d 1h/'
}
assert_eq 'minimal: every host reading' \
    'cpu 25% · | mem 25% · | disk 50% · | net 192.0.2.4 | up 1d 1h | load 0.50 · | temp 62°C · | light 50% | procs 1 | docker 1 running · | node 20.0.0' \
    "$(settled c1 'COLOR_THEME="minimal"' "${HOST_ON[@]}")"
DOCKER=('MODULE_ORDER="docker"' 'MODULE_DOCKER="true"')
assert_eq 'default: Docker keeps its own mark' '🐳 1 running 🟢' "$(settled c1 "${DOCKER[@]}" 'STATUS_GREEN="mine"')"
assert_eq 'vibrant: Docker running' '🐳 1 running ✅' "$(settled c1 "${DOCKER[@]}" 'COLOR_THEME="vibrant"')"
assert_eq 'vibrant: a chosen mark reaches Docker' '🐳 1 running mine' \
    "$(settled c1 "${DOCKER[@]}" 'COLOR_THEME="vibrant"' 'STATUS_GREEN="mine"')"
assert_eq 'default: Docker idle' '🐳 0 running ⚪' "$(settled '' "${DOCKER[@]}")"
assert_eq 'minimal: Docker idle' 'docker 0 running -' "$(settled '' "${DOCKER[@]}" 'COLOR_THEME="minimal"')"

stub busy iostat 'printf "%s\n" "us sy id" "20 20 60" "90 6 4"'
stub busy uptime 'echo "12:00  up 1 day, 1:00, 1 user, load averages: 48.00 40.00 32.00"'
BUSY=('MODULE_ORDER="cpu,load,docker"' 'MODULE_CPU="true"' 'MODULE_LOAD="true"' 'MODULE_DOCKER="true"')
for theme in default minimal vibrant nerd; do
    case "$theme" in
        default) want='💻 96% 🔴 | 📊 48.00 🔴 | 🐳 0 running ⚪' ;;
        minimal) want='cpu 96% !!! | load 48.00 !!! | docker 0 running -' ;;
        vibrant) want='💻 96% 🚨 | 📊 48.00 🚨 | 🐳 0 running ⚪' ;;
        nerd) want="${N[0]} 96% ✗ | ${N[5]} 48.00 ✗ | ${N[9]} 0 running -" ;;
    esac
    assert_eq "$theme: a busy machine and an idle Docker" "$want" \
        "$(STUBS="$TEST_BASE/busy" settled '' "COLOR_THEME=\"$theme\"" "${BUSY[@]}")"
done

NOTICES=('MODULE_ORDER="sandbox,version,update"' 'MODULE_SANDBOX="true"' 'MODULE_VERSION="true"' 'MODULE_UPDATE="true"')
version=$(tr -d '[:space:]' < "$PROJECT_ROOT/VERSION")
for theme in minimal nerd; do
    SB=$(mktemp -d "$TEST_BASE/render.XXXXXX") && mkdir -m 700 "$SB/cortado-cache" || exit 1
    (umask 077 && echo available:99.0.0 > "$SB/cortado-cache/update_check") || exit 1
    want="sandbox | cortado v$version | update v99.0.0"
    [ "$theme" = minimal ] || want=$'\xef\x80\xa3 | \xef\x83\xb4'" v$version | "$'\xef\x82\xaa v99.0.0'
    assert_eq "$theme: sandbox, version and update" "$want" \
        "$(SANDBOXED=yes render '{"session_id":"themes"}' "COLOR_THEME=\"$theme\"" "${NOTICES[@]}")"
done
SB=

echo '=== a setting wins over the theme ==='
MINE=('GIT_ICON="G"' 'STATUS_GREEN="good"' 'DIRECTORY_ICON="📁"' 'COST_TPM_ICON="t"' 'PROJECT_ICON_NODE="N"' \
    'PROGRESS_BAR_FILLED="#"' 'PROGRESS_BAR_WIDTH=4')
ORDER='MODULE_ORDER="directory,context,git,project,cost"'
# shellcheck disable=SC2016 # The dollar amounts are literal text.
overridden() {
    case "$1" in
        minimal) echo '📁 cortado | ctx #░░░ 42% good (76k→↻) | G main [●] 3 | N Node.js | $1.24 @$2.09/h t11ktpm' ;;
        vibrant) echo '📁 cortado | 🎯 #░░░ 42% good (76k→🧹) | G main [●] 📝 3 | N Node.js | 💸 $1.24 @$2.09/h t11ktpm' ;;
        nerd) echo "📁 cortado | $TACHO #░░░ 42% good (76k→$SQUEEZE) | G main [●] $FILE 3 | N Node.js | $MONEY \$1.24 @\$2.09/h t11ktpm" ;;
    esac
}
for theme in minimal vibrant nerd; do
    want=$(overridden "$theme")
    input=$(payload 42 23 41 1.24)
    assert_eq "$theme: the user config wins" "$want" \
        "$(render "$input" "$ORDER" "COLOR_THEME=\"$theme\"" "${MINE[@]}")"
    printf '%s\n' "${MINE[@]}" > "$TEST_BASE/ws/cortado/.cortado.conf"
    assert_eq "$theme: a project config wins" "$want" "$(render "$input" "$ORDER" "COLOR_THEME=\"$theme\"")"
    printf 'COLOR_THEME="%s"\n' "$theme" > "$TEST_BASE/ws/cortado/.cortado.conf"
    assert_eq "$theme: a project can choose it" "$(expected "$theme-healthy")" "$(look default healthy)"
    mv "$TEST_BASE/ws/cortado/.cortado.conf" "$TEST_BASE/project.conf"
    assert_contains "$theme: STATUS_STYLE wins" '42% [OK]' \
        "$(render "$input" "$ORDER" "COLOR_THEME=\"$theme\"" 'STATUS_STYLE="ascii"')"
    assert_eq "$theme: USE_ICONS=false looks as it does under default" \
        "$(look default critical 'USE_ICONS="false"')" "$(look "$theme" critical 'USE_ICONS="false"')"
done

# The two bar cells go together: a theme replaces the shipped pair, or neither.
# These are every pair that install.sh offers, then one with only the empty
# cell chosen.
for theme in default minimal vibrant nerd; do
    case "$theme" in
        default) shipped=███░░░░░ ;; minimal) shipped=━━━───── ;; vibrant) shipped=🟪🟪⬜⬜⬜ ;; nerd) shipped=▰▰▰▱▱▱▱▱ ;;
    esac
    for pair in '█ ░' '▓ ░' '● ○' '# -' '= -' '* .' '█ .'; do
        full=${pair% *} empty=${pair#* } want=$shipped
        [ "$pair" = '█ ░' ] || want="$full$full$full$empty$empty$empty$empty$empty"
        got=$(TREE="$TEST_BASE/installed" render "$(payload 42 23 41 1.24)" "COLOR_THEME=\"$theme\"" \
            "${INSTALLER_CONFIG[@]}" "PROGRESS_BAR_FILLED=\"$full\"" "PROGRESS_BAR_EMPTY=\"$empty\"" \
            'MODULE_ORDER="context"' 'CONTEXT_ICON="x"')
        assert_contains "$theme: the bar $pair" "x $want 42%" "$got"
    done
done

# A user module may read the shared settings. A theme leaves no odd value there.
odd=$(
    # shellcheck source=modules/utils.sh
    . "$PROJECT_ROOT/modules/utils.sh"
    for COLOR_THEME in minimal vibrant nerd; do
        _THEME_NO_ICON=stale _THEME_PROJECT_ICON=stale
        apply_theme
        for name in $(compgen -v | grep -E '_ICON$|^STATUS_|^PROGRESS_BAR|^_THEME_'); do
            case "${!name}" in (*[[:cntrl:]]*|*stale*) printf '%s ' "$COLOR_THEME:$name" ;; esac
        done
    done
)
assert_empty 'no theme sets a control character or keeps an inherited internal value' "$odd"

# Only the reader's own data can hold such a byte, and every theme prints it alike.
odd=$(jq -cn '{model: {display_name: "a\u001f --b\u001f Unknown"}}')
want=$(render "$odd" 'MODULE_ORDER="model"')
assert_eq 'minimal prints a control byte in a model name as default does' "${want#* }" \
    "$(render "$odd" 'MODULE_ORDER="model"' 'COLOR_THEME="minimal"')"

assert_eq 'default: an icon that echo swallows still leaves its space' ' cortado |  Node.js |  12/25  02:30 PM' \
    "$(render "$MISSING" 'MODULE_ORDER="directory,project,time"' 'DIRECTORY_ICON="-n"' 'PROJECT_ICON_NODE="-n"' \
        'TIME_DATE_ICON="-n"' 'TIME_CLOCK_ICON="-n"')"

echo '=== nerd without a Nerd Font ==='
plain=$(look nerd critical | LC_ALL=C perl -pe 's/\xee[\x80-\xbf]{2}|\xef[\x80-\xa3][\x80-\xbf]//g')
assert_contains 'the bar and the context level stay readable' '▰▰▰▰▰▰▱▱ 78% ✗' "$plain"
assert_contains 'the rate limit levels stay readable' '5h:96% ✗ (2h 15m) 7d:63% ▲' "$plain"

echo '=== the packaged config documents the defaults it leaves out ==='
# With every commented icon and status setting switched on, nothing changes.
settings=() seen=' '
while IFS= read -r line; do
    line=${line#"# "}
    case "$seen" in *" ${line%%=*} "*) continue ;; esac
    seen="$seen${line%%=*} "
    settings+=("$line")
done < <(grep -E '^# ([A-Z_]+_ICON|STATUS_(GREEN|YELLOW|ORANGE|RED))=' "$PROJECT_ROOT/cortado.conf")
assert_eq 'the icons and the four status marks are listed' '34 yes' \
    "${#settings[@]} $(case "$seen" in (*' STATUS_ORANGE '*) echo yes ;; esac)"
assert_empty 'no line that a theme sets is active' \
    "$(grep -E '^([A-Z_]+_ICON|STATUS_(GREEN|YELLOW|ORANGE|RED))=' "$PROJECT_ROOT/cortado.conf")"
for state in healthy critical nothing; do
    assert_eq "default, $state: the listed values are the defaults" "$(look default "$state" 'MODEL_SHOW_THINKING="true"')" \
        "$(look default "$state" 'MODEL_SHOW_THINKING="true"' "${settings[@]}")"
done
assert_eq 'USE_ICONS=false: a config that sets every shipped glyph is still ASCII' \
    "$(FAKE_SERVER=dev look default critical 'USE_ICONS="false"' 'MODEL_SHOW_THINKING="true"')" \
    "$(FAKE_SERVER=dev look default critical 'USE_ICONS="false"' 'MODEL_SHOW_THINKING="true"' "${settings[@]}")"
assert_eq 'default, host readings: the listed values are the defaults' "$(settled c1 "${HOST_ON[@]}")" \
    "$(settled c1 "${HOST_ON[@]}" "${settings[@]}")"
assert_eq 'default, notices: the listed values are the defaults' \
    "$(SANDBOXED=yes render "$THINK" 'MODULE_ORDER="sandbox,model"' 'MODEL_SHOW_THINKING="true"')" \
    "$(SANDBOXED=yes render "$THINK" 'MODULE_ORDER="sandbox,model"' 'MODEL_SHOW_THINKING="true"' "${settings[@]}")"

printf '\nResults: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
