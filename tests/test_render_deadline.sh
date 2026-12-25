#!/bin/bash
# A render that runs out of time still prints a line, and leaves no process or
# temp directory behind (#120). Run with: /bin/bash tests/test_render_deadline.sh
# Fixtures are literal shell text that must stay unexpanded.
# shellcheck disable=SC2016
set -u

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_BASE=$(mktemp -d) || exit 1
trap 'rm -rf "$TEST_BASE"' EXIT
TEST_BASE=$(cd "$TEST_BASE" && pwd -P) || exit 1
# shellcheck source=tests/lib/assert.sh
. "$PROJECT_ROOT/tests/lib/assert.sh" indented
unset CORTADO_CONF_ALLOW_BASH COLOR_THEME DISPLAY_MODE MODULE_ORDER SEPARATOR USE_ICONS \
    DEBUG_MODE TERMINAL_WIDTH LAYOUT_MODE RIGHT_SIDE_RESERVE APP_SANDBOX_CONTAINER_ID COLUMNS
# Each case sets its own budget. A render without one fails here, not at 60 s.
unset RENDER_TIMEOUT
RENDER_LIMIT=25

# How a process finds TERM and HUP: ignored, or not set. Bash leaves INT ignored
# in a process substitution; only the script itself is ever sent one.
export SHOW_SIGNALS='print join " ", map { $SIG{$_} || "DEFAULT" } qw(TERM HUP)'

# new_case <name> [config lines...] - a sandbox in $case_dir with a workspace,
# a config and user modules that hang in different ways. Each of those writes
# its process group to <config dir>/group first.
new_case() {
    local name="$1" id body; shift
    case_dir="$TEST_BASE/$name"
    config="$case_dir/config"
    mkdir -p "$case_dir/ws" "$case_dir/tmp" "$config/cortado-modules" "$config/cortado-cache" || exit 1
    chmod 700 "$config" "$config/cortado-modules" "$config/cortado-cache" || exit 1
    printf '%s\n' 'TERMINAL_WIDTH=200' "$@" > "$config/cortado.conf"
    chmod 600 "$config/cortado.conf"
    for id in stuck spin deaf slow bytes writer crash signals; do
        case "$id" in
            stuck) body='enter; sleep 86.4 | cat' ;;
            spin) body='enter; while :; do :; done' ;;
            deaf) body='trap "" TERM; enter; sleep 86.4; sleep 86.4' ;;
            slow) body='enter; sleep 2.2; echo "slow done"' ;;
            bytes) body='perl -e '\''print map { chr } grep { $_ != 10 } 1 .. 255'\' ;;
            writer) body='printf "Lforged\0Z\0" >&19; printf "Lforged\0Z\0" >&3; echo written' ;;
            signals) body='perl -e "$SHOW_SIGNALS"' ;;
            crash) body='enter; kill -KILL "$(cat "$CLAUDE_CONFIG_DIR/group")"; sleep 86.4' ;;
        esac
        printf '%s\n' "# @cortado-module $id" '# @default true' '# @args none' \
            '# @platforms darwin,linux' \
            'enter() { /bin/sh -c '\''ps -o pgid= -p $$ | tr -d " "'\'' > "$CLAUDE_CONFIG_DIR/group.new"; mv "$CLAUDE_CONFIG_DIR/group.new" "$CLAUDE_CONFIG_DIR/group"; }' \
            "module_$id() { $body; }" > "$config/cortado-modules/$id.sh"
        chmod 600 "$config/cortado-modules/$id.sh"
    done
    printf '{"workspace":{"current_dir":"%s"},"model":{"display_name":"Opus"},"context_window":{"context_window_size":200000,"current_usage":{"input_tokens":50000}}}' \
        "$case_dir/ws" > "$case_dir/payload"
}

# render_case [stdin file] - sets out, err and rc.
render_case() {
    rc=0
    CLAUDE_CONFIG_DIR="$config" TMPDIR="$case_dir/tmp" bounded_bash "$PROJECT_ROOT/cortado.sh" \
        < "${1:-$case_dir/payload}" > "$case_dir/out" 2> "$case_dir/err" || rc=$?
    out=$(sed $'s/\x1b\\[[0-9;]*m//g' "$case_dir/out")
    err=$(cat "$case_dir/err")
}

own_group=$(ps -o pgid= -p "$$" | tr -d ' ')

# Nothing of the stopped render may be running: neither its group nor a temp
# directory of its own.
assert_nothing_left() {
    local label="$1" group left=''
    group=$(cat "$config/group" 2>/dev/null)
    if [ -z "$group" ] || [ "$group" = "$own_group" ]; then
        fail "$label: the render ran in a process group of its own (got '$group')"
    else
        left=$(ps -A -o pgid=,pid=,args= | awk -v g="$group" '$1 == g')
        [ -z "$left" ] || kill -KILL -- "-$group" 2>/dev/null
        assert_eq "$label: no process of the render is left" '' "$left"
    fi
    assert_eq "$label: no temp directory is left" '' \
        "$(find "$case_dir" \( -name 'cortado-json.*' -o -name 'cortado-stderr.*' \) -print)"
}

echo '=== a module that never returns ==='
new_case hang 'MODULE_ORDER="directory,context,stuck,model"' 'RENDER_TIMEOUT=1'
started=$SECONDS
render_case
took=$((SECONDS - started))
printf '%s\n' '📁 ws | 📊 ██░░░░░░ 25% 🟢 (110k→⚡) | stuck -- | model -- | Timed out: stuck' > "$case_dir/expected"
if cmp -s "$case_dir/expected" "$case_dir/out"; then
    pass 'the line holds the finished readings, -- for the rest, and what was stuck'
else
    fail "the line holds the finished readings, -- for the rest, and what was stuck (got '$out')"
fi
assert_eq 'a stopped render exits with 0' 0 "$rc"
assert_eq 'a stopped render prints nothing on stderr' '' "$err"
# Budget 1 s, up to 2 s of clock rounding, then a loaded machine's delay.
if [ "$took" -lt 15 ]; then pass 'the line comes when the budget runs out'
else fail "the line comes when the budget runs out (took ${took}s)"; fi
assert_nothing_left 'a hung child'

for how in spin deaf; do
    new_case "$how" "MODULE_ORDER=\"model,$how\"" 'RENDER_TIMEOUT=1' 'DEBUG_MODE=true'
    render_case
    assert_eq "$how: the line names the module" "🤖 Opus | $how -- | Timed out: $how" "$out"
    assert_eq "$how: nothing on stderr" '' "$err"
    assert_nothing_left "$how"
done

new_case narrow 'MODULE_ORDER="directory,model,stuck"' 'RENDER_TIMEOUT=1' 'TERMINAL_WIDTH=40' \
    'COLOR_THEME=monochrome' 'DISPLAY_MODE=compact' 'MODEL_ICON="$(true)"'
render_case
assert_eq 'the fallback keeps the notices, the separator and the wrap' \
    $'Config partly read: run cortado config --show\nDIR: ws|MODEL: Opus\nstuck --\nTimed out: stuck' "$out"

# battery has no Linux reading, so it is not one that is missing.
new_case platform 'MODULE_ORDER="stuck,battery"' 'MODULE_BATTERY=true' 'CORTADO_OS=linux' \
    'RENDER_TIMEOUT=1' 'TERMINAL_WIDTH=' 'RIGHT_SIDE_RESERVE=0'
COLUMNS=12 render_case
assert_eq 'the fallback leaves out other platforms and follows COLUMNS' $'stuck --\nTimed out: stuck' "$out"

echo '=== a render that ends without a line ==='
new_case crash 'MODULE_ORDER="model,crash,directory"' 'RENDER_TIMEOUT=20'
render_case
assert_eq 'a render that dies names the module it was in' '🤖 Opus | crash -- | directory -- | Stopped: crash' "$out"
assert_eq 'a render that dies still exits with 0' 0 "$rc"
assert_eq 'a render that dies prints nothing on stderr' '' "$err"
assert_nothing_left 'a render that dies'

echo '=== stuck before the modules ==='
new_case stdin 'MODULE_ORDER="model"' 'RENDER_TIMEOUT=1'
mkfifo "$case_dir/open"
exec 8<>"$case_dir/open"
render_case "$case_dir/open"
exec 8>&-
assert_eq 'input that never ends' 'cortado: timed out while starting' "$out"

# Stuck between making the parser's directory and removing it.
new_case parser 'MODULE_ORDER="model"' 'RENDER_TIMEOUT=1'
mkdir "$case_dir/bin"
printf '%s\n' '#!/bin/bash' 'ps -o pgid= -p $$ | tr -d " " > "$CLAUDE_CONFIG_DIR/group"' 'sleep 86.4' > "$case_dir/bin/mkfifo"
chmod 700 "$case_dir/bin/mkfifo"
PATH="$case_dir/bin:$PATH" render_case
assert_eq 'a parser that never starts' 'cortado: timed out while starting' "$out"
assert_nothing_left 'a parser that never starts'

new_case config 'MODULE_ORDER="model"' \
    '/bin/sh -c '\''ps -o pgid= -p $$ | tr -d " "'\'' > "$CLAUDE_CONFIG_DIR/group"' 'sleep 86.4'
CORTADO_CONF_ALLOW_BASH=1 RENDER_TIMEOUT=1 render_case
assert_eq 'a Bash config that never returns' 'cortado: timed out while starting' "$out"
assert_nothing_left 'a Bash config that never returns'

echo '=== the budget ==='
# The slow module takes 2.2 s: an accepted 1 would cut it off, and so would a
# bad value read as 0. The default of 6 does not.
budgets=(08 0 -1 1x 99999999999999999999 '')
for i in "${!budgets[@]}"; do
    new_case "budget$i" 'MODULE_ORDER="slow"' "RENDER_TIMEOUT=\"${budgets[i]}\""
    printf '%s\n' 'RENDER_TIMEOUT=1' > "$case_dir/ws/.cortado.conf"
    CLAUDE_CONFIG_DIR="$config" bounded_bash "$PROJECT_ROOT/cortado.sh" < "$case_dir/payload" > "$case_dir/out" 2>&1 &
done
new_case budget-large 'MODULE_ORDER="stuck"' 'RENDER_TIMEOUT=61'
CLAUDE_CONFIG_DIR="$config" bounded_bash "$PROJECT_ROOT/cortado.sh" < "$case_dir/payload" > "$case_dir/out" 2>&1 &
wait
for i in "${!budgets[@]}"; do
    out=$(cat "$TEST_BASE/budget$i/out")
    # A mistyped value also adds the notice.
    assert_contains "RENDER_TIMEOUT='${budgets[i]}' reads as the default, and a project cannot set it" 'slow done' "$out"
done
assert_eq 'a value past 60 reads as the default' 'stuck -- | Timed out: stuck' "$(cat "$TEST_BASE/budget-large/out")"

echo '=== Claude Code cancels the render ==='
# cancel <signal> <status> <debug> - signal the script alone, not its group.
cancel() {
    local signal="$1" expected="$2" pid i
    new_case "cancel-$signal-$3" 'MODULE_ORDER="model,stuck"' 'RENDER_TIMEOUT=20' "DEBUG_MODE=$3"
    # Bash cannot trap a signal it inherits as ignored, as a background job may.
    CLAUDE_CONFIG_DIR="$config" TMPDIR="$case_dir/tmp" perl -e '
        $SIG{$_} = "DEFAULT" for qw(TERM INT HUP); alarm 25; exec @ARGV' \
        /bin/bash "$PROJECT_ROOT/cortado.sh" < "$case_dir/payload" > "$case_dir/out" 2> "$case_dir/err" &
    pid=$!
    for ((i = 0; i < 400; i++)); do
        [ ! -s "$config/group" ] || break
        sleep 0.05
    done
    kill "-$signal" "$pid"
    # A second signal must not cut the stop short.
    kill "-$signal" "$pid" 2>/dev/null
    rc=0
    wait "$pid" 2>/dev/null || rc=$?
    assert_eq "$signal, debug $3: exit status" "$expected" "$rc"
    assert_eq "$signal, debug $3: no line" '' "$(cat "$case_dir/out")"
    assert_eq "$signal, debug $3: nothing on stderr" '' "$(cat "$case_dir/err")"
    assert_nothing_left "$signal, debug $3"
}
cancel TERM 143 false
cancel TERM 143 true
cancel INT 130 false
cancel HUP 129 true

# The line is out and the module is still being stopped, which takes a second.
new_case after 'MODULE_ORDER="deaf"' 'RENDER_TIMEOUT=1'
CLAUDE_CONFIG_DIR="$config" TMPDIR="$case_dir/tmp" /bin/bash "$PROJECT_ROOT/cortado.sh" \
    < "$case_dir/payload" > "$case_dir/out" 2> "$case_dir/err" &
pid=$!
for ((i = 0; i < 1000; i++)); do
    [ ! -s "$case_dir/out" ] || break
    sleep 0.02
done
kill -TERM "$pid"
rc=0
wait "$pid" 2>/dev/null || rc=$?
assert_eq 'a signal after the line does not turn it into a failure' 0 "$rc"
assert_nothing_left 'a signal after the line'

# A signal to the script's whole group, before the render's group is reported.
# BASH_ENV sets the DEBUG trap that sends it, to the two shells in that group.
new_case both 'MODULE_ORDER="stuck"' 'RENDER_TIMEOUT=20'
cat > "$case_dir/env.sh" <<'EOF'
signal_both() {
    case "$1" in "printf 'G"*) ;; *) return 0 ;; esac
    printf '%s\n' "$!" > "$CLAUDE_CONFIG_DIR/group"
    /bin/sh -c 'kill -TERM "$PPID" "$1"' _ "$$"
}
set -T
trap 'signal_both "$BASH_COMMAND"' DEBUG
EOF
BASH_ENV="$case_dir/env.sh" render_case
assert_eq 'a signal to the whole group: exit status' 143 "$rc"
assert_nothing_left 'a signal to the whole group'

# The signal lands after the supervisor read the render's group and before it
# noted it.
new_case early 'MODULE_ORDER="stuck"' 'RENDER_TIMEOUT=20'
cat > "$case_dir/env.sh" <<'EOF'
signal_once() {
    [ "$1" = 'take_record "$record"' ] && [ ! -e "$CLAUDE_CONFIG_DIR/signalled" ] || return 0
    case "$record" in G*) ;; *) return 0 ;; esac
    : > "$CLAUDE_CONFIG_DIR/signalled"
    printf '%s\n' "${record#G}" > "$CLAUDE_CONFIG_DIR/group"
    kill -TERM "$$"
}
set -T
trap 'signal_once "$BASH_COMMAND"' DEBUG
EOF
BASH_ENV="$case_dir/env.sh" render_case
assert_eq 'a signal while the group is being read: exit status' 143 "$rc"
assert_nothing_left 'a signal while the group is being read'

echo '=== a detached probe outlives its render ==='
# A probe has five seconds in all, which a loaded machine can use up before the
# render is stopped. So a probe that did not publish gets another try; one
# stopped with its render never publishes.
published=false
for attempt in 1 2 3 4; do
    new_case "probe$attempt" 'MODULE_ORDER="weather,stuck"' 'MODULE_WEATHER=true' 'RENDER_TIMEOUT=1'
    mkdir "$case_dir/bin"
    printf '%s\n' '#!/bin/bash' ': > "$CLAUDE_CONFIG_DIR/asked"' \
        'for ((i = 0; i < 80; i++)); do [ ! -e "$CLAUDE_CONFIG_DIR/answer" ] || break; sleep 0.05; done' \
        'printf "%s\n" "☀️+72°F"' > "$case_dir/bin/curl"
    chmod 700 "$case_dir/bin/curl"
    PATH="$case_dir/bin:$PATH" render_case
    assert_eq 'the probe has no reading yet when the render is stopped' '-- | stuck -- | Timed out: stuck' "$out"
    assert_nothing_left 'a render with a probe'
    : > "$config/answer"
    for ((i = 0; i < 160; i++)); do
        [ ! -s "$config/cortado-cache/weather-default-u" ] || published=true
        [ "$published" = false ] && [ ! -s "$config/cortado-cache/weather-default-u-failed" ] || break
        sleep 0.05
    done
    [ "$published" = false ] || break
done
if [ -e "$config/asked" ]; then pass 'the probe was asked'; else fail 'the probe was asked'; fi
assert_eq 'the probe published its reading after the render was stopped' true "$published"

echo '=== a normal render ==='
new_case bytes 'MODULE_ORDER="bytes"' 'LAYOUT_MODE=none'
{ perl -e 'print map { chr } grep { $_ != 10 } 1 .. 255'; echo; } > "$case_dir/expected"
for locale in C en_US.UTF-8; do
    LC_ALL=$locale render_case 2>/dev/null
    if cmp -s "$case_dir/expected" "$case_dir/out"; then pass "every byte of a module's text is printed ($locale)"
    else fail "every byte of a module's text is printed ($locale)"; fi
done

new_case signals 'MODULE_ORDER="signals"'
render_case
assert_eq 'a module finds the signals as the caller left them' "$(perl -e "$SHOW_SIGNALS")" "$out"

new_case writer 'MODULE_ORDER="writer,model"'
render_case
assert_eq 'a module cannot write to the supervisor' 'written | 🤖 Opus' "$out"

new_case streams 'MODULE_ORDER="model"' 'echo "to stdout"' 'echo "to stderr" >&2'
CORTADO_CONF_ALLOW_BASH=1 render_case
assert_eq 'what a Bash config prints stays on stdout' $'to stdout\n🤖 Opus' "$out"
assert_eq 'what a Bash config writes to stderr stays there' 'to stderr' "$err"

for status in 0 7; do
    new_case "exit$status" 'MODULE_ORDER="model"' 'echo "from the config"' "exit $status"
    CORTADO_CONF_ALLOW_BASH=1 render_case
    assert_eq "a Bash config that exits with $status prints nothing more" 'from the config' "$out"
    assert_eq "a Bash config that exits with $status gives the status" "$status" "$rc"
done

# The config starts a process that keeps every descriptor but its output.
new_case holder 'MODULE_ORDER="model"' 'sleep 86.4 > /dev/null 2>&1 &' 'echo "$!" > "$CLAUDE_CONFIG_DIR/holder"'
CORTADO_CONF_ALLOW_BASH=1 render_case
assert_eq 'a process the config started does not change the line' '🤖 Opus' "$out"
if kill "$(cat "$config/holder")" 2>/dev/null; then pass 'a finished render stops nothing'
else fail 'a finished render stops nothing'; fi

echo '=== commands are not supervised ==='
new_case command '/bin/sh -c '\''ps -o pgid= -p $$ | tr -d " "'\'' > "$CLAUDE_CONFIG_DIR/group"'
CORTADO_CONF_ALLOW_BASH=1 CLAUDE_CONFIG_DIR="$config" bounded_bash "$PROJECT_ROOT/cortado.sh" config --show > /dev/null 2>&1
assert_eq 'cortado config runs in the caller'\''s process group' "$own_group" "$(cat "$config/group" 2>/dev/null)"

printf '\nResults: %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
