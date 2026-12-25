#!/bin/bash
# Count the processes a render starts, and fail above this OS's budget.
#
#   /bin/bash tests/render_processes.sh            check this tree
#   /bin/bash tests/render_processes.sh <tree>     count another tree, no budget
#
# macOS and Linux hand out process IDs in sequence, so a fork before the render
# and one after it bound the processes it started, its own shell included. Other
# processes can only raise the count, so one sample within budget proves the
# budget holds. Run it alone: a busy machine may need many samples.
#
# Two renders are counted, each after one unmeasured render that warms the
# caches: the default one (a Git repository, package.json, payload rate limits
# and a session ID) and a bare one (no repository, no rate limits). pgrep and
# pmset are stubs, so no dev server or battery changes the path taken.

# The lowest counts measured, with no slack. Lower them when a change saves
# processes. An empty budget fails and prints what to put here.
# Linux: set both from the Ubuntu CI step, which prints them.
PROCESS_BUDGET_DARWIN_DEFAULT=39
PROCESS_BUDGET_DARWIN_BARE=33
PROCESS_BUDGET_LINUX_DEFAULT=32
PROCESS_BUDGET_LINUX_BARE=26

PROCESS_CALIBRATION=20
# A series stops at either limit, so a failing step stays under a minute.
PROCESS_SAMPLES=${PROCESS_SAMPLES:-100}
# A calibration sample is cheap, and a busy machine seldom gives an exact one.
PROCESS_CALIBRATION_SAMPLES=${PROCESS_CALIBRATION_SAMPLES:-2000}
PROCESS_SECONDS=${PROCESS_SECONDS:-20}

# count_processes <stdin file> <output file> <command...> - print how many
# processes the command started. Fails when the command does.
count_processes() {
    perl -MPOSIX=_exit -e '
        use strict;
        use warnings;
        my ($input, $output, @command) = @ARGV;
        sub probe {
            my $pid = fork();
            defined $pid or die "fork: $!\n";
            _exit(0) unless $pid;
            waitpid $pid, 0;
            return $pid;
        }
        my $before = probe();
        my $child = fork();
        defined $child or die "fork: $!\n";
        if (!$child) {
            open(STDIN, "<", $input) or _exit(126);
            open(STDOUT, ">", $output) or _exit(126);
            open(STDERR, ">&", \*STDOUT) or _exit(126);
            exec { $command[0] } @command or _exit(127);
        }
        waitpid $child, 0;
        my $status = $?;
        my $after = probe();
        print $after - $before - 1, "\n";
        exit($status ? 1 : 0);
    ' -- "$@"
}

# process_sample <calibration|default|bare> - print one count. The caller has
# set process_tree and process_scratch.
process_sample() {
    local kind="$1" count scratch="$process_scratch"
    if [ "$kind" = calibration ]; then
        count_processes /dev/null "$scratch/calibration.out" /bin/bash "$scratch/calibration.sh"
        return
    fi

    local -a command=(/usr/bin/env -i
        PATH="$scratch/bin:$PATH" HOME="$scratch/home" TMPDIR="$scratch/tmp"
        LC_ALL=C.UTF-8 TERM=xterm-256color COLUMNS=200 GIT_CONFIG_NOSYSTEM=1
        CLAUDE_CONFIG_DIR="$scratch/$kind.config"
        /bin/bash "$process_tree/cortado.sh")
    # The first render warms the caches. Only the second is counted.
    if count_processes "$scratch/$kind.payload" "$scratch/$kind.out" "${command[@]}" >/dev/null &&
        count=$(count_processes "$scratch/$kind.payload" "$scratch/$kind.out" "${command[@]}") &&
        process_render_is_complete "$kind" "$scratch/$kind.out"; then
        printf '%s\n' "$count"
        return 0
    fi
    printf 'The %s render failed, so it cannot be counted:\n' "$kind" >&2
    cat "$scratch/$kind.out" >&2
    return 1
}

# A render that lost a module starts fewer processes, so look for each reading.
process_render_is_complete() {
    local kind="$1" output="$2" reading
    local -a readings=('Timing fixture' '5h:--')
    if [ "$kind" = default ]; then
        readings=('Timing fixture' workspace main 'Node.js' '42%' '10%')
        case "${BASH_VERSINFO[5]}" in *-darwin*) readings+=('73%') ;; esac
    fi
    for reading in "${readings[@]}"; do
        LC_ALL=C grep -Fq -- "$reading" "$output" || return 1
    done
}

process_fixtures() {
    local scratch="$1" now
    mkdir "$scratch/bin" "$scratch/home" "$scratch/tmp" "$scratch/workspace" "$scratch/plain" \
        "$scratch/default.config" "$scratch/bare.config" || return 1

    printf '%s\n' '#!/bin/sh' 'exit 1' > "$scratch/bin/pgrep"
    printf '%s\n' '#!/bin/sh' \
        "printf '%s\\n' \"Now drawing from 'AC Power'\" ' -InternalBattery-0 73%; charged;'" \
        > "$scratch/bin/pmset"
    # No render here may reach the network.
    printf '%s\n' '#!/bin/sh' 'exit 7' > "$scratch/bin/curl"
    chmod +x "$scratch/bin/pgrep" "$scratch/bin/pmset" "$scratch/bin/curl" || return 1

    printf '{"name":"process-count"}\n' > "$scratch/workspace/package.json"
    HOME="$scratch/home" GIT_CONFIG_NOSYSTEM=1 \
        git -c init.defaultBranch=main init -q "$scratch/workspace" || return 1

    now=$(date +%s) || return 1
    printf '{"workspace":{"current_dir":"%s"},"session_id":"process-count","model":{"display_name":"Timing fixture"},"context_window":{"context_window_size":200000,"current_usage":{"input_tokens":50000}},"cost":{"total_cost_usd":0.25,"total_duration_ms":180000},"rate_limits":{"five_hour":{"used_percentage":42,"resets_at":%s},"seven_day":{"used_percentage":10,"resets_at":%s}}}\n' \
        "$scratch/workspace" "$((now + 7200))" "$((now + 400000))" > "$scratch/default.payload"
    printf '{"workspace":{"current_dir":"%s"},"model":{"display_name":"Timing fixture"},"context_window":{"context_window_size":200000,"current_usage":{"input_tokens":50000}}}\n' \
        "$scratch/plain" > "$scratch/bare.payload"

    # This many processes: the script's shell and one for each subshell.
    printf 'for ((i = 1; i < %d; i++)); do ( : ); done\n:\n' "$PROCESS_CALIBRATION" \
        > "$scratch/calibration.sh"
}

# Fail unless the counter is exact here: no sample below a known count and at
# least one equal to it.
calibrate_process_counter() {
    local i count lowest='' expected="$PROCESS_CALIBRATION" started=$SECONDS
    for ((i = 0; i < PROCESS_CALIBRATION_SAMPLES; i++)); do
        count=$(process_sample calibration) || return 1
        # The process IDs wrapped around.
        [ "$count" -ge 0 ] || continue
        if [ "$count" -lt "$expected" ]; then
            printf 'PIDs are not sequential here: %d processes counted as %d\n' "$expected" "$count" >&2
            return 1
        fi
        [ "$count" -ne "$expected" ] || return 0
        if [ -z "$lowest" ] || [ "$count" -lt "$lowest" ]; then lowest=$count; fi
        [ "$((SECONDS - started))" -lt "$PROCESS_SECONDS" ] || break
    done
    printf 'Cannot calibrate the process counter: %d processes were never counted exactly (lowest %s). ' \
        "$expected" "${lowest:-none}" >&2
    printf '%s %s\n' 'The machine is busy, or its process IDs are not sequential.' \
        'No render was counted and no budget checked; run it again on a quiet machine.' >&2
    return 1
}

# lowest_count <kind> [budget] - set REPLY to the first sample within the
# budget, or to the lowest of the series. Fails when the render does, or when no
# sample was within a given budget.
lowest_count() {
    local kind="$1" budget="${2:-}" i count started=$SECONDS
    REPLY=
    for ((i = 0; i < PROCESS_SAMPLES; i++)); do
        count=$(process_sample "$kind") || { REPLY=; return 1; }
        [ "$count" -ge 0 ] || continue
        if [ -z "$REPLY" ] || [ "$count" -lt "$REPLY" ]; then REPLY=$count; fi
        if [ -n "$budget" ] && [ "$count" -le "$budget" ]; then return 0; fi
        [ "$((SECONDS - started))" -lt "$PROCESS_SECONDS" ] || break
    done
    [ -z "$budget" ] && [ -n "$REPLY" ]
}

# check_budget <kind> <label> <budget> <budget variable>
check_budget() {
    local kind="$1" label="$2" budget="$3" name="$4" status=0
    lowest_count "$kind" "$budget" || status=1
    [ -n "$REPLY" ] || return 1
    printf '%s: %d processes (budget %s)\n' "$label" "$REPLY" "${budget:-not set}"
    if [ -z "$budget" ]; then
        printf '::error::no budget yet: set %s=%d in tests/render_processes.sh\n' "$name" "$REPLY" >&2
        return 1
    fi
    if [ "$status" -ne 0 ]; then
        printf '%s is over its budget: the lowest of the samples started %d processes, above %d\n' \
            "$label" "$REPLY" "$budget" >&2
        return 1
    fi
}

check_render_processes() (
    set -u
    local process_tree process_scratch os default_budget bare_budget status=0 REPLY
    case "${BASH_VERSINFO[5]}" in
        *-darwin*) os=DARWIN ;;
        *-linux*) os=LINUX ;;
        *)
            printf 'No process budget for %s\n' "${BASH_VERSINFO[5]}" >&2
            exit 1 ;;
    esac
    local tool
    for tool in perl jq git; do
        command -v "$tool" >/dev/null || {
            printf 'Cannot count render processes without %s\n' "$tool" >&2
            exit 1
        }
    done
    process_tree=$(cd "${1:-$(dirname "${BASH_SOURCE[0]}")/..}" && pwd) || exit 1
    process_scratch=$(mktemp -d) || exit 1
    trap 'rm -rf "$process_scratch"' EXIT
    process_scratch=$(cd "$process_scratch" && pwd -P) || exit 1
    process_fixtures "$process_scratch" || exit 1
    calibrate_process_counter || exit 1

    if [ "$#" -gt 0 ]; then
        lowest_count default || exit 1
        printf 'Default render: %d processes\n' "$REPLY"
        lowest_count bare || exit 1
        printf 'Bare render: %d processes\n' "$REPLY"
        exit 0
    fi

    default_budget="PROCESS_BUDGET_${os}_DEFAULT" bare_budget="PROCESS_BUDGET_${os}_BARE"
    check_budget default 'Default render' "${!default_budget}" "$default_budget" || status=1
    check_budget bare 'Bare render' "${!bare_budget}" "$bare_budget" || status=1
    exit "$status"
)

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    check_render_processes "$@"
fi
