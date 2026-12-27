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
RENDER_LIMIT=50

# How a process finds TERM, HUP and ALRM: ignored, or not set. Bash leaves INT ignored
# in a process substitution; only the script itself is ever sent one.
export SHOW_SIGNALS='print join " ", map { $SIG{$_} || "DEFAULT" } qw(TERM HUP ALRM)'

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
    for id in stuck spin deaf told slow slower short nap bytes writer crash signals; do
        case "$id" in
            stuck) body='enter; sleep 86.4 | cat' ;;
            spin) body='enter; while :; do :; done' ;;
            deaf) body='trap "" TERM; enter; sleep 86.4; sleep 86.4' ;;
            told) body='trap ": > \"\$CLAUDE_CONFIG_DIR/told\"" TERM; enter; while :; do sleep 0.1; done' ;;
            short) body='enter; sleep 0.8; echo "short done"' ;;
            nap) body='echo napped' ;;
            slow) body='enter; sleep 2.2; echo "slow done"' ;;
            slower) body='sleep 3.5; echo "slower done"' ;;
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

# clock_env <wait> [<record pattern> <seconds>...] - sets env, for BASH_ENV. It
# holds the supervisor's count of seconds, so that a slow machine cannot use up
# the budget early: until the module that hangs has started, if <wait> is true,
# and until the count was set to <seconds> at the first, second... matching
# record. The cases never sleep near a limit.
clock_env() {
    env="$case_dir/env.sh"
    { printf 'waits=%q\npattern=%q\nreadings=(%s)\n' "$1" "${2:-}" "${*:3}"; cat <<'EOF'
clock_hook() {
    # The trap runs again, with the same command, when the function starts.
    [ "${FUNCNAME[1]}" = cortado_supervise ] || return 0
    if [ "$1" = 'render_clock=$((render_clock + 1))' ]; then
        [ "${#readings[@]}" -eq 0 ] && { [ "$waits" = false ] || [ -s "$CLAUDE_CONFIG_DIR/group" ]; } ||
            render_clock=$((render_clock - 1))
        return 0
    fi
    [ "$1" = 'take_record "$record"' ] && [ "${#readings[@]}" -gt 0 ] || return 0
    # shellcheck disable=SC2254 # A pattern.
    case "${record#.}" in $pattern) ;; *) return 0 ;; esac
    [ "${readings[0]}" -ge 0 ] || SECONDS=${readings[0]}
    [ "${readings[0]}" -lt 0 ] || render_clock=${readings[0]}
    readings=("${readings[@]:1}")
}
set -T
trap 'clock_hook "$BASH_COMMAND"' DEBUG
EOF
    } > "$env"
}

# render_stuck - render_case, with a budget that starts when the
# module that hangs does.
render_stuck() {
    clock_env true
    BASH_ENV="$env" render_case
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
# In real time. A slow machine may need seconds to reach the module.
new_case hang 'MODULE_ORDER="directory,context,stuck,model"' 'RENDER_TIMEOUT=8'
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
# Budget 8 s, up to 2 s of clock rounding, then a loaded machine's delay.
if [ "$took" -lt 45 ]; then pass 'the line comes when the budget runs out'
else fail "the line comes when the budget runs out (took ${took}s)"; fi
assert_nothing_left 'a hung child'

for how in spin deaf; do
    new_case "$how" "MODULE_ORDER=\"model,$how\"" 'RENDER_TIMEOUT=1' 'DEBUG_MODE=true'
    render_stuck
    assert_eq "$how: the line names the module" "🤖 Opus | $how -- | Timed out: $how" "$out"
    assert_eq "$how: nothing on stderr" '' "$err"
    assert_nothing_left "$how"
done

new_case narrow 'MODULE_ORDER="directory,model,stuck"' 'RENDER_TIMEOUT=1' 'TERMINAL_WIDTH=40' \
    'COLOR_THEME=monochrome' 'DISPLAY_MODE=compact' 'MODEL_ICON="$(true)"'
render_stuck
assert_eq 'the fallback keeps the notices, the separator and the wrap' \
    $'Config partly read: run cortado config --show\nDIR: ws|MODEL: Opus\nstuck --\nTimed out: stuck' "$out"

# battery has no Linux reading, so it is not one that is missing.
new_case platform 'MODULE_ORDER="stuck,battery"' 'MODULE_BATTERY=true' 'CORTADO_OS=linux' \
    'RENDER_TIMEOUT=1' 'TERMINAL_WIDTH=' 'RIGHT_SIDE_RESERVE=0'
COLUMNS=12 render_stuck
assert_eq 'the fallback leaves out other platforms and follows COLUMNS' $'stuck --\nTimed out: stuck' "$out"

# Without a usable width it is 80, less the 20 kept free on the right.
for columns in 08 0 1x 100000 ''; do
    new_case "columns-$columns" 'MODULE_ORDER="directory,context,model,stuck"' 'RENDER_TIMEOUT=1' 'TERMINAL_WIDTH='
    COLUMNS=$columns render_stuck
    assert_eq "the fallback with COLUMNS='$columns'" \
        $'📁 ws | 📊 ██░░░░░░ 25% 🟢 (110k→⚡) | 🤖 Opus | stuck --\nTimed out: stuck' "$out"
    assert_eq "the fallback with COLUMNS='$columns': nothing on stderr" '' "$err"
done

# The dot shows the spaces and newlines at the end.
layout_case() {
    new_case "layout-$1" 'MODULE_ORDER="model,nap,stuck"' 'RENDER_TIMEOUT=1' 'TERMINAL_WIDTH=30' \
        'RIGHT_SIDE_RESERVE=5' "LAYOUT_MODE=$1"
    render_stuck
    out=$(sed $'s/\x1b\\[[0-9;]*m//g' "$case_dir/out"; echo .)
    assert_eq "the fallback in the $1 layout" "$2"$'\n.' "$out"
}
layout_case smart $'🤖 Opus | napped\nstuck --\nTimed out: stuck'
layout_case none '🤖 Opus | napped | stuck -- | Timed out: stuck'
layout_case newline $'🤖 Opus | napped | stuck -- | Timed out: stuck\n'
layout_case truncate '🤖 Opus | napped | stu...'
layout_case wrap '🤖 Opus | napped | stuck -- | Timed out: stuck              '

# A project may leave modules out, not add one of the user's.
new_case project 'MODULE_ORDER="model,stuck"' 'RENDER_TIMEOUT=1'
echo 'MODULE_ORDER="stuck,nap,model"' > "$case_dir/ws/.cortado.conf"
render_stuck
assert_eq 'the fallback leaves out a user module that only the project lists' \
    'stuck -- | model -- | Timed out: stuck' "$out"

echo '=== the module that used the time is the one named ==='
# named <name> <order> <budget> <record pattern> <readings> <expected line>
named() {
    local waits
    new_case "named-$1" "MODULE_ORDER=\"$2\"" "RENDER_TIMEOUT=$3"
    case "$2" in *stuck*) waits=true ;; *) waits=false ;; esac
    # shellcheck disable=SC2086 # One word per reading.
    clock_env "$waits" "$4" $5
    BASH_ENV="$env" render_case
    assert_eq "$1" "$6" "$out"
    assert_eq "$1: exit status" 0 "$rc"
    assert_eq "$1: nothing on stderr" '' "$err"
}
named 'a module that finishes too late is named, not the next one' nap,model,directory 6 'M*' 7 \
    'napped | model -- | directory -- | Timed out: nap'
named 'a slow module is named when a later one has just started' nap,stuck 20 'M*' 19 \
    'napped | stuck -- | Timed out: nap'
assert_nothing_left 'a slow module before a stuck one'
named 'one tick of the clock does not outweigh the module before it' nap,model,directory 1 '[EM]*' '0 1 2' \
    'napped | 🤖 Opus | directory -- | Timed out: nap'
named 'one tick of the clock during the start does not either' nap,model 1 '[EM]*' '1 2' \
    'napped | model -- | Timed out: nap'
named 'a start that used the time' nap,model 6 'E*' 7 'nap -- | model -- | Timed out: startup'
named 'a start that used most of the time' stuck 20 'E*' 19 'stuck -- | Timed out: startup'
assert_nothing_left 'a slow start before a stuck module'

# The render then gets a moment for its own layout, which the fallback lacks.
new_case late 'MODULE_ORDER="model,nap"' 'LAYOUT_MODE=truncate' 'TERMINAL_WIDTH=12' 'RIGHT_SIDE_RESERVE=0'
clock_env false 'M*' 0 7
BASH_ENV="$env" render_case
assert_eq 'every reading arrived, the last one late' '🤖 Opus |...' "$out"

# The layout hangs after the last reading.
new_case layout 'MODULE_ORDER="nap,model"' 'RENDER_TIMEOUT=20'
cat > "$case_dir/env.sh" <<'EOF'
hang_layout() {
    case "$1" in 'finish_render "$output"') ;; *) return 0 ;; esac
    /bin/sh -c 'ps -o pgid= -p $$ | tr -d " "' > "$CLAUDE_CONFIG_DIR/group"
    sleep 86.4
}
set -T
trap 'hang_layout "$BASH_COMMAND"' DEBUG
EOF
BASH_ENV="$case_dir/env.sh" render_case
assert_eq 'every reading arrived, the line did not' 'napped | 🤖 Opus' "$out"
assert_nothing_left 'a layout that hangs'

# The wait must not last as long as the clock was set back.
named 'the clock is set back while a module runs' nap,stuck 1 'M*' -1000 \
    'napped | stuck -- | Timed out: stuck'
assert_nothing_left 'a clock that was set back'

# A clock that steps back a second hides a wait, which then looks like a pipe that
# closed. Here every other wait is hidden.
new_case step 'MODULE_ORDER="model,slower"' 'RENDER_TIMEOUT=20'
cat > "$case_dir/env.sh" <<'EOF'
step_back() {
    [ "$1" = 'now=$SECONDS' ] && [ "${FUNCNAME[1]}" = cortado_supervise ] &&
        [ "$render_state$record" = modules ] || return 0
    hide=$((1 - ${hide:-0}))
    [ "$hide" = 0 ] || SECONDS=$last
}
set -T
trap 'step_back "$BASH_COMMAND"' DEBUG
EOF
BASH_ENV="$case_dir/env.sh" render_case
assert_eq 'a clock that steps back a second does not stop the render' '🤖 Opus | slower done' "$out"

echo '=== the machine sleeps during a render ==='
# freeze <name> <seconds> <who> <shell> - stop a render that takes a second in
# all, let the clock run and wake it. "both" stops the supervisor and the
# render, as a sleeping machine does; "script" stops the supervisor alone.
# Each case is a process group of its own, because macOS hangs up a group that
# has a stopped member once it takes the group for orphaned. In launchd's own
# session, where a CI runner works, one orphan of the group that exits is enough:
# here the shell between a finished script and its render. In one group for all,
# the first case to finish would hang up the others and the suite.
freeze() {
    local pid group i
    set +m
    new_case "freeze-$1" 'MODULE_ORDER="model,short"' 'RENDER_TIMEOUT=8'
    clock_env true
    BASH_ENV="$env" CLAUDE_CONFIG_DIR="$config" TMPDIR="$case_dir/tmp" "$4" "$PROJECT_ROOT/cortado.sh" \
        < "$case_dir/payload" > "$case_dir/out" 2> "$case_dir/err" &
    pid=$!
    for ((i = 0; i < 400; i++)); do
        [ ! -s "$config/group" ] || break
        sleep 0.05
    done
    group=$(cat "$config/group")
    [ "$3" = script ] || kill -STOP -- "-$group"
    kill -STOP "$pid"
    sleep "$2"
    kill -CONT "$pid"
    [ "$3" = script ] || kill -CONT -- "-$group"
    for ((i = 0; i < 400; i++)); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.05
    done
    kill -KILL "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
}
# Short, about as long as the budget, and long. One shell at a time: a loaded
# machine must not use up the budget itself.
shells=(/bin/bash)
[ ! -x /opt/homebrew/bin/bash ] || shells+=(/opt/homebrew/bin/bash)
groups=()
trap '[ "${#groups[@]}" -eq 0 ] || kill -KILL -- "${groups[@]}" 2>/dev/null; rm -rf "$TEST_BASE"' EXIT
for sh in "${!shells[@]}"; do
    set -m
    for who in both script; do
        for nap in 2 9 10 14; do
            freeze "$sh-$who-$nap" "$nap" "$who" "${shells[sh]}" &
            groups+=("-$!")
        done
    done
    set +m
    wait
    groups=()
done
for sh in "${!shells[@]}"; do
    for who in both script; do
        for nap in 2 9 10 14; do
            case_dir="$TEST_BASE/freeze-$sh-$who-$nap"; config="$case_dir/config"
            assert_eq "${shells[sh]}: $who asleep for $nap s" '🤖 Opus | short done' "$(cat "$case_dir/out")"
            assert_nothing_left "${shells[sh]}: $who asleep for $nap s"
        done
    done
done

# The end of a wait can swallow the first byte of a record that just arrived.
new_case swallowed 'MODULE_ORDER="model"'
cat > "$case_dir/env.sh" <<'EOF'
swallow() {
    [ "$1" = 'take_record "$record"' ] && [ "${FUNCNAME[1]}" = cortado_supervise ] || return 0
    record=${record#?}
}
set -T
trap 'swallow "$BASH_COMMAND"' DEBUG
EOF
BASH_ENV="$case_dir/env.sh" render_case
assert_eq 'the first byte of a record is not needed' '🤖 Opus' "$out"

echo '=== a render that ends without a line ==='
new_case crash 'MODULE_ORDER="model,crash,directory"' 'RENDER_TIMEOUT=20'
render_case
assert_eq 'a render that dies names the module it was in' '🤖 Opus | crash -- | directory -- | Stopped: crash' "$out"
assert_eq 'a render that dies still exits with 0' 0 "$rc"
assert_eq 'a render that dies prints nothing on stderr' '' "$err"
assert_nothing_left 'a render that dies'

# There is no render to stop, and nothing else may be signalled in its place.
new_case unborn 'MODULE_ORDER="model"' 'RENDER_TIMEOUT=20'
cat > "$case_dir/env.sh" <<'EOF'
set -T
trap '[ "$BASH_COMMAND" != "set -m" ] || exit 1' DEBUG
EOF
BASH_ENV="$case_dir/env.sh" render_case
assert_eq 'a render that never started' 'cortado: stopped while starting' "$out"
assert_eq 'a render that never started: exit status' 0 "$rc"
assert_eq 'a render that never started: nothing on stderr' '' "$err"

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
PATH="$case_dir/bin:$PATH" render_stuck
assert_eq 'a parser that never starts' 'cortado: timed out while starting' "$out"
assert_nothing_left 'a parser that never starts'

new_case config 'MODULE_ORDER="model"' \
    '/bin/sh -c '\''ps -o pgid= -p $$ | tr -d " "'\'' > "$CLAUDE_CONFIG_DIR/group"' 'sleep 86.4'
CORTADO_CONF_ALLOW_BASH=1 RENDER_TIMEOUT=1 render_stuck
assert_eq 'a Bash config that never returns' 'cortado: timed out while starting' "$out"
assert_nothing_left 'a Bash config that never returns'

echo '=== the budget ==='
# The slow module takes 2.2 s: an accepted 1 would cut it off, and so would a
# bad value read as 0. The default of 6 does not.
budgets=(08 0 -1 1x 99999999999999999999 '')
for i in "${!budgets[@]}"; do
    new_case "budget$i" 'MODULE_ORDER="slow"' "RENDER_TIMEOUT=\"${budgets[i]}\""
    printf '%s\n' 'RENDER_TIMEOUT=1' > "$case_dir/ws/.cortado.conf"
    clock_env true
    BASH_ENV="$env" CLAUDE_CONFIG_DIR="$config" bounded_bash "$PROJECT_ROOT/cortado.sh" < "$case_dir/payload" > "$case_dir/out" 2>&1 &
done
new_case budget-large 'MODULE_ORDER="stuck"' 'RENDER_TIMEOUT=61'
clock_env true
BASH_ENV="$env" CLAUDE_CONFIG_DIR="$config" bounded_bash "$PROJECT_ROOT/cortado.sh" < "$case_dir/payload" > "$case_dir/out" 2>&1 &
wait
for i in "${!budgets[@]}"; do
    out=$(cat "$TEST_BASE/budget$i/out")
    # A mistyped value also adds the notice.
    assert_contains "RENDER_TIMEOUT='${budgets[i]}' reads as the default, and a project cannot set it" 'slow done' "$out"
done
assert_eq 'a value past 60 reads as the default' 'stuck -- | Timed out: stuck' "$(cat "$TEST_BASE/budget-large/out")"

echo '=== Claude Code cancels the render ==='
# cancel <signal> <status> <debug> <module> - signal the script alone, not its group.
cancel() {
    local signal="$1" expected="$2" name="$1, debug $3, $4" pid i
    new_case "cancel-$signal-$3-$4" "MODULE_ORDER=\"model,$4\"" 'RENDER_TIMEOUT=20' "DEBUG_MODE=$3"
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
    assert_eq "$name: exit status" "$expected" "$rc"
    assert_eq "$name: no line" '' "$(cat "$case_dir/out")"
    assert_eq "$name: nothing on stderr" '' "$(cat "$case_dir/err")"
    assert_nothing_left "$name"
}
cancel TERM 143 false stuck
cancel TERM 143 true stuck
cancel INT 130 false stuck
cancel HUP 129 true stuck
# Stopping this one takes longer than the wait the signal interrupted, whose
# timer Bash 3.2 leaves running.
cancel TERM 143 false deaf
cancel INT 130 true deaf
cancel HUP 129 false deaf

# The budget ran out and the module is still being stopped, which takes a second.
new_case during 'MODULE_ORDER="told"' 'RENDER_TIMEOUT=1'
clock_env true
BASH_ENV="$env" CLAUDE_CONFIG_DIR="$config" TMPDIR="$case_dir/tmp" /bin/bash "$PROJECT_ROOT/cortado.sh" \
    < "$case_dir/payload" > "$case_dir/out" 2> "$case_dir/err" &
pid=$!
for ((i = 0; i < 1000; i++)); do
    [ ! -e "$config/told" ] || break
    sleep 0.02
done
kill -TERM "$pid"
rc=0
wait "$pid" 2>/dev/null || rc=$?
if [ -e "$config/told" ]; then pass 'a module is asked to stop before it is killed'
else fail 'a module is asked to stop before it is killed'; fi
assert_eq 'a signal while the module is being stopped does not lose the line' 'told -- | Timed out: told' "$(cat "$case_dir/out")"
assert_eq 'a signal while the module is being stopped: exit status' 0 "$rc"
assert_nothing_left 'a signal while the module is being stopped'

# The line is out, and the render has yet to end.
new_case after 'MODULE_ORDER="model"'
cat > "$case_dir/env.sh" <<'EOF'
trap '[ "$BASH_COMMAND" != "render_state='\''printed waiting'\''" ] || kill -TERM "$$"' DEBUG
set -T
EOF
BASH_ENV="$case_dir/env.sh" render_case
assert_eq 'a signal after the line' '🤖 Opus' "$out"
assert_eq 'a signal after the line does not turn it into a failure' 0 "$rc"

# A signal to the script's whole group, before the render's group is reported.
# BASH_ENV sets the DEBUG trap that sends it, to the two shells in that group.
new_case both 'MODULE_ORDER="stuck"' 'RENDER_TIMEOUT=20'
cat > "$case_dir/env.sh" <<'EOF'
signal_both() {
    case "$1" in "printf '.G"*) ;; *) return 0 ;; esac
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
    case "$record" in .G*) ;; *) return 0 ;; esac
    : > "$CLAUDE_CONFIG_DIR/signalled"
    printf '%s\n' "${record#.G}" > "$CLAUDE_CONFIG_DIR/group"
    kill -TERM "$$"
}
set -T
trap 'signal_once "$BASH_COMMAND"' DEBUG
EOF
BASH_ENV="$case_dir/env.sh" render_case
assert_eq 'a signal while the group is being read: exit status' 143 "$rc"
assert_nothing_left 'a signal while the group is being read'

# Bash 3.2 runs a trap inside the read it interrupts. A second signal can garble
# the first one's commands, so that "exit" runs and stop_render does not.
# Later versions wait for the read, and hide a trap's commands from DEBUG.
if [ "${BASH_VERSINFO[0]}" = 3 ]; then
    new_case garbled 'MODULE_ORDER="stuck"' 'RENDER_TIMEOUT=20'
    cat > "$case_dir/env.sh" <<'EOF'
skip_stop() {
    case "$1" in
        'now=$SECONDS')
            [ -s "$CLAUDE_CONFIG_DIR/group" ] && [ ! -e "$CLAUDE_CONFIG_DIR/signalled" ] || return 0
            : > "$CLAUDE_CONFIG_DIR/signalled"
            # Later, because no DEBUG trap runs inside this one.
            { sleep 0.3; kill -TERM "$$"; } & ;;
        stop_render)
            [ ! -e "$CLAUDE_CONFIG_DIR/skipped" ] || return 0
            : > "$CLAUDE_CONFIG_DIR/skipped"
            return 1 ;;
    esac
}
shopt -s extdebug # A trap that returns 1 skips the command.
trap 'skip_stop "$BASH_COMMAND"' DEBUG
EOF
    BASH_ENV="$case_dir/env.sh" render_case
    if [ -e "$config/skipped" ]; then pass 'a signal whose trap is garbled: the trap was cut'
    else fail 'a signal whose trap is garbled: the trap was cut'; fi
    assert_eq 'a signal whose trap is garbled: exit status' 143 "$rc"
    assert_eq 'a signal whose trap is garbled: no line' '' "$out"
    assert_nothing_left 'a signal whose trap is garbled'
fi

# send_at <signal> <command> - sets env, to signal the supervisor once, just
# before it runs the command.
send_at() {
    env="$case_dir/env.sh"
    printf 'signal=%q\nat=%q\n' "$1" "$2" > "$env"
    cat >> "$env" <<'EOF'
send_signal() {
    [ "$1" = "$at" ] && [ "${FUNCNAME[1]}" = cortado_supervise ] &&
        [ ! -e "$CLAUDE_CONFIG_DIR/signalled" ] || return 0
    : > "$CLAUDE_CONFIG_DIR/signalled"
    kill "-$signal" "$$"
}
set -T
trap 'send_signal "$BASH_COMMAND"' DEBUG
EOF
}

# There is no render yet, and descriptor 19 is the caller's or closed.
for at in 'last=$SECONDS' 'exec 18>&1' 'exec 19< <(start_render)'; do
    new_case "before-${at%%[!a-z]*}-${#at}" 'MODULE_ORDER="model"'
    send_at TERM "$at"
    echo 'untouched' > "$case_dir/other"
    exec 19< "$case_dir/other"
    BASH_ENV="$env" render_case
    rest=
    IFS= read -r rest <&19
    exec 19<&-
    assert_eq "a signal before $at was sent" yes "$([ ! -e "$config/signalled" ] || echo yes)"
    assert_eq "a signal before $at: exit status" 143 "$rc"
    # The shell that started it may say "Terminated".
    assert_eq "a signal before $at: nothing on stderr" '' "$(grep 'cortado\.sh: ' "$case_dir/err")"
    assert_eq "a signal before $at: the caller's descriptor is not read" untouched "$rest"
done

# Bash 3.2 can restore the old action for ALRM before it stops its own timer.
new_case timer 'MODULE_ORDER="model"'
send_at ALRM 'now=$SECONDS'
BASH_ENV="$env" render_case
assert_eq 'a timer that fires late: the signal was sent' yes "$([ ! -e "$config/signalled" ] || echo yes)"
assert_eq 'a timer that fires late does not end the script' '🤖 Opus' "$out"
assert_eq 'a timer that fires late: exit status' 0 "$rc"

echo '=== the reader of the line is gone ==='
# A CI runner starts its jobs with SIGPIPE ignored.
for pipe in DEFAULT IGNORE; do
    new_case "reader-$pipe" 'MODULE_ORDER="stuck"' 'RENDER_TIMEOUT=1'
    clock_env true
    { BASH_ENV="$env" CLAUDE_CONFIG_DIR="$config" TMPDIR="$case_dir/tmp" perl -e '
        $SIG{PIPE} = shift; alarm 25; exec @ARGV' "$pipe" /bin/bash "$PROJECT_ROOT/cortado.sh" \
        < "$case_dir/payload" 2> "$case_dir/err"; } | :
    assert_eq "a line nobody reads, SIGPIPE $pipe: nothing on stderr" '' "$(cat "$case_dir/err")"
    assert_nothing_left "a line nobody reads, SIGPIPE $pipe"
done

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
    PATH="$case_dir/bin:$PATH" render_stuck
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

# The caller may have these descriptors open, for reading or writing.
new_case inherited 'MODULE_ORDER="writer,model"'
: > "$case_dir/other"
for fd in 17 18 19; do
    for how in '<' '>>'; do
        eval "render_case $fd$how\"\$case_dir/other\""
        assert_eq "the caller has descriptor $fd open ($how)" 'written | 🤖 Opus' "$out"
        assert_eq "the caller has descriptor $fd open ($how): nothing on stderr" '' "$err"
    done
done
assert_eq 'nothing is written to a descriptor of the caller' '' "$(cat "$case_dir/other")"

# The supervisor needs descriptor 19. Without it the render does without one.
# With 7 open, Bash keeps its copy of stderr in the next one up, and at 17 the
# payload parser has none left.
new_case limited 'MODULE_ORDER="model"'
for limits in '17 7>&-' '18 7>&-' '18 7>/dev/null' '19 7>&-' '19 7>/dev/null' '20 7>&-'; do
    out=$(eval "exec 3>&- 4>&- 5>&- 6>&- 8>&- 9>&- ${limits#* }"; ulimit -n "${limits%% *}"
        CLAUDE_CONFIG_DIR="$config" TMPDIR="$case_dir/tmp" /bin/bash "$PROJECT_ROOT/cortado.sh" < "$case_dir/payload" 2>&1)
    assert_eq "at most ${limits%% *} open files, ${limits#* }" '🤖 Opus' "$out"
done

# Descriptor 17 is to be a copy of stderr, and there is none. Such a render runs
# without a supervisor, in the caller's process group. Perl opens a missing
# stderr itself, so it has to close it again.
new_case closed 'MODULE_ORDER="model,short"'
rc=0
out=$(CLAUDE_CONFIG_DIR="$config" TMPDIR="$case_dir/tmp" perl -MPOSIX -e 'alarm 50; POSIX::close(2); exec @ARGV' \
    /bin/bash "$PROJECT_ROOT/cortado.sh" < "$case_dir/payload") || rc=$?
assert_eq 'a caller without stderr' '🤖 Opus | short done' "$out"
assert_eq 'a caller without stderr: exit status' 0 "$rc"
# Later versions of Bash open one themselves as well.
[ "${BASH_VERSINFO[0]}" -gt 3 ] ||
    assert_eq 'a caller without stderr: no supervisor' "$own_group" "$(cat "$config/group" 2>/dev/null)"

new_case finished 'MODULE_ORDER="model"'
cat > "$case_dir/env.sh" <<'EOF'
kill() { [ "$1" != -TERM ] || : > "$CLAUDE_CONFIG_DIR/stopped"; builtin kill "$@"; }
EOF
BASH_ENV="$case_dir/env.sh" render_case
assert_eq 'a finished render' '🤖 Opus' "$out"
if [ ! -e "$config/stopped" ]; then pass 'a finished render is not stopped once more'
else fail 'a finished render is not stopped once more'; fi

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

echo '=== a terminal as input ==='
# A process group in the background may not read the terminal. The config ends
# the script, so nothing here waits for input.
new_case terminal '/bin/sh -c '\''ps -o pgid= -p $$ | tr -d " "'\'' > "$CLAUDE_CONFIG_DIR/group"' 'exit 0'
foreground=$(CORTADO_CONF_ALLOW_BASH=1 CLAUDE_CONFIG_DIR="$config" python3 -c '
import os, pty, signal, sys
signal.alarm(25)
pid, fd = pty.fork()
if pid == 0:
    os.execv("/bin/bash", ["/bin/bash", sys.argv[1]])
try:
    while os.read(fd, 1024):
        pass
except OSError:
    pass
os.waitpid(pid, 0)
print(pid)' "$PROJECT_ROOT/cortado.sh")
assert_eq 'a render that reads a terminal stays in the foreground' "$foreground" "$(cat "$config/group" 2>/dev/null)"

echo '=== a message whose write is interrupted ==='
# Bash 3.2 gives up a write when a child ends during it, drops what it had not
# formatted yet, and prints what it had to whatever is stdout next. A full pipe
# holds the write up, two children end meanwhile, and then a reader empties it.
sed -n '/^send_part() {/,/^}/p; /^send_whole() {/,/^}/p; /^print_line() {/,/^}/p; /^cortado_record() {/,/^}/p' "$PROJECT_ROOT/cortado.sh" > "$TEST_BASE/record.function"
printf '%s\n' '. "$1.function"' '_CORTADO_SUPERVISED=true' \
    'mkdir "$1" && mkfifo "$1/pipe" && exec 19<>"$1/pipe" || exit 1' \
    'perl -MFcntl -e '\''sysopen(P, $ARGV[0], O_WRONLY | O_NONBLOCK) or die; for my $n (4096, 1) { 1 while syswrite(P, "x" x $n) }'\'' "$1/pipe"' \
    '(exec < "$1/pipe" 19>&-; sleep 1.5; exec cat) > "$1/received" &' 'reader=$!' \
    'sleep 0.4 & sleep 0.8 &' \
    'if [ "$3" = line ]; then print_line "$2" >&19; else cortado_record L "$2"; fi' 'echo printed' \
    'exec 19>&-' 'wait "$reader"' > "$TEST_BASE/record.script"
long=$(perl -e 'print "\xf0\x9f\x93\x81 a reading | " x 250, "\xff\xfe", "b" x 199')
for text in 'the line' "$long" "-$long"; do
    for kind in record line; do
        rm -rf "$TEST_BASE/record"
        out=$(bounded_bash "$TEST_BASE/record.script" "$TEST_BASE/record" "$text" "$kind" 2>/dev/null | LC_ALL=C tr '\0' '@')
        assert_eq "an interrupted $kind of ${#text} characters: nothing is printed late" printed "$out"
        if [ "$kind" = line ]; then printf '%s\n' "$text"; else printf '.L%s\0' "$text"; fi > "$TEST_BASE/record.sent"
        assert_rc "an interrupted $kind of ${#text} characters arrives whole, once" 0 \
            cmp -s "$TEST_BASE/record.sent" <(LC_ALL=C tr -d x < "$TEST_BASE/record/received")
    done
done

echo '=== commands are not supervised ==='
new_case command '/bin/sh -c '\''ps -o pgid= -p $$ | tr -d " "'\'' > "$CLAUDE_CONFIG_DIR/group"'
CORTADO_CONF_ALLOW_BASH=1 CLAUDE_CONFIG_DIR="$config" bounded_bash "$PROJECT_ROOT/cortado.sh" config --show > /dev/null 2>&1
assert_eq 'cortado config runs in the caller'\''s process group' "$own_group" "$(cat "$config/group" 2>/dev/null)"

printf '\nResults: %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
