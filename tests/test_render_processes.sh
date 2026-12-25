#!/bin/bash
# The process counter behind tests/render_processes.sh. Other suites run beside
# this one and raise real counts, so real samples are held to lower bounds only;
# calibration and budgets are tested with faked samples.
set -u

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/assert.sh
. "$PROJECT_ROOT/tests/lib/assert.sh" plain
# shellcheck source=tests/render_processes.sh
. "$PROJECT_ROOT/tests/render_processes.sh"

TEST_BASE=$(mktemp -d) || exit 1
trap 'rm -rf "$TEST_BASE"' EXIT

# --- real samples: lower bounds only ------------------------------------------
# at_least <description> <floor> <count>
at_least() {
    if [ "$3" -ge "$2" ] 2>/dev/null; then pass "$1"; else fail "$1 (expected at least $2, got [$3])"; fi
}

printf 'for ((i = 0; i < 30; i++)); do ( : ); done\n:\n' > "$TEST_BASE/thirty.sh"
# The process IDs can wrap around between the two probes, once.
real_count() {
    local count
    count=$(count_processes /dev/null "$TEST_BASE/out" "$@") || return 1
    [ "$count" -ge 0 ] || count=$(count_processes /dev/null "$TEST_BASE/out" "$@") || return 1
    printf '%s\n' "$count"
}
at_least 'a script and its thirty subshells are counted' 31 "$(real_count /bin/bash "$TEST_BASE/thirty.sh")"
at_least 'a command that starts nothing counts itself' 1 "$(real_count /bin/bash -c :)"
printf '{}' > "$TEST_BASE/in"
count_processes "$TEST_BASE/in" "$TEST_BASE/out" /bin/bash -c 'cat; echo err >&2' >/dev/null
assert_eq 'the command reads the input and writes both streams to the output' '{}err' \
    "$(cat "$TEST_BASE/out")"
status=0
count_processes /dev/null "$TEST_BASE/out" /bin/bash -c 'exit 3' >/dev/null || status=$?
assert_eq 'a command that fails is not counted as a success' 1 "$status"

# --- a render that lost a reading is not counted ------------------------------
printf '%s\n' 'Timing fixture | 5h:-- 7d:--' > "$TEST_BASE/line"
status=0
process_render_is_complete bare "$TEST_BASE/line" || status=$?
assert_eq 'a bare render with its readings is complete' 0 "$status"
status=0
process_render_is_complete default "$TEST_BASE/line" || status=$?
assert_eq 'a default render without its readings is not complete' 1 "$status"

# --- faked samples ------------------------------------------------------------
# Each call takes the next word of FAKE_SAMPLES, then repeats the last one. It
# runs in a command substitution, so the position lives in a file.
FAKE_SAMPLES=()
process_sample() {
    local i=0
    [ ! -s "$TEST_BASE/taken" ] || i=$(cat "$TEST_BASE/taken")
    echo "$((i + 1))" > "$TEST_BASE/taken"
    [ "$i" -lt "${#FAKE_SAMPLES[@]}" ] || i=$((${#FAKE_SAMPLES[@]} - 1))
    [ "${FAKE_SAMPLES[i]}" != broken ] || return 1
    printf '%s\n' "${FAKE_SAMPLES[i]}"
}
fake() {
    FAKE_SAMPLES=("$@")
    : > "$TEST_BASE/taken"
}
taken() { cat "$TEST_BASE/taken"; }
PROCESS_SAMPLES=8
PROCESS_CALIBRATION_SAMPLES=8

fake 25 -99 20 1
status=0
out=$(calibrate_process_counter 2>&1) || status=$?
assert_eq 'one exact sample calibrates, after noise and a wraparound' '0||3' "$status|$out|$(taken)"
fake 25 19 20
status=0
out=$(calibrate_process_counter 2>&1) || status=$?
assert_eq 'a sample below the known count fails the calibration' \
    '1|PIDs are not sequential here: 20 processes counted as 19' "$status|$out"
# No exact sample is what a busy machine gives: it must not read as a budget.
unmeasured='The machine is busy, or its process IDs are not sequential. No render was counted and no budget checked; run it again on a quiet machine.'
never='Cannot calibrate the process counter: 20 processes were never counted exactly'
fake 31017 22 4001
status=0
out=$(calibrate_process_counter 2>&1) || status=$?
assert_eq 'no exact sample fails the calibration' \
    "1|$never (lowest 22). $unmeasured" "$status|$out"
fake -5
status=0
out=$(calibrate_process_counter 2>&1) || status=$?
assert_eq 'only negative samples fail the calibration' \
    "1|$never (lowest none). $unmeasured" "$status|$out"
# The whole check, with no calibration sample to succeed with.
status=0
out=$(PROCESS_CALIBRATION_SAMPLES=0 /bin/bash "$PROJECT_ROOT/tests/render_processes.sh" 2>&1) || status=$?
assert_eq 'a check that cannot calibrate counts no render' \
    "1|$never (lowest none). $unmeasured" "$status|$out"

fake 55 -3 40 12
status=0
out=$(check_budget default 'Default render' 40 NAME 2>&1) || status=$?
assert_eq 'the first sample within the budget passes' \
    '0|Default render: 40 processes (budget 40)|3' "$status|$out|$(taken)"
fake 55 41
status=0
out=$(check_budget default 'Default render' 40 NAME 2>&1) || status=$?
assert_eq 'one process above the budget fails with the lowest sample' \
    "1|Default render: 41 processes (budget 40)
Default render is over its budget: the lowest of the samples started 41 processes, above 40|8" \
    "$status|$out|$(taken)"
fake 47 44 46
status=0
out=$(check_budget bare 'Bare render' '' PROCESS_BUDGET_LINUX_BARE 2>&1) || status=$?
assert_eq 'an unset budget fails and names what to set' \
    "1|Bare render: 44 processes (budget not set)
::error::no budget yet: set PROCESS_BUDGET_LINUX_BARE=44 in tests/render_processes.sh" "$status|$out"
fake broken
status=0
out=$(check_budget default 'Default render' 40 NAME 2>&1) || status=$?
assert_eq 'a render that fails fails the check' '1|' "$status|$out"
fake 39 broken
status=0
out=$(check_budget default 'Default render' 30 NAME 2>&1) || status=$?
assert_eq 'a render that fails after a count fails the check' '1|' "$status|$out"

printf '\nResults: %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
