#!/bin/bash
# The burndown skill's load control: admission, pause and resume, the suite
# lock and the time cap. Machine readings are faked, so nothing here loads it.
set -u
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=tests/lib/assert.sh
source "$PROJECT_ROOT/tests/lib/assert.sh"
SCRIPTS="$PROJECT_ROOT/.claude/skills/burndown/scripts"
LOAD="$SCRIPTS/load.py"
WORK="$(mktemp -d)"
RUN="$WORK/run"
export BURNDOWN_FAKE_SYSTEM="$WORK/system.json"
export CAPPED_GRACE_SECONDS=1
unset BURNDOWN_RUN_DIR BURNDOWN_JOB CORTADO_TEST_JOBS

cleanup() {
    python3 "$LOAD" stop --dir "$RUN" --all >/dev/null 2>&1
    python3 "$LOAD" unwatch --dir "$RUN" >/dev/null 2>&1
    rm -rf "$WORK"
}
trap cleanup EXIT

machine() { # free% swapMB load1, on ten cores
    printf '{"free_pct": %s, "swap_used_mb": %s, "load1": %s, "cores": 10}\n' "$1" "$2" "$3" \
        > "$WORK/system.tmp" && mv "$WORK/system.tmp" "$BURNDOWN_FAKE_SYSTEM"
}
load() { local sub="$1"; shift; python3 "$LOAD" "$sub" --dir "$RUN" "$@"; }
tick() { load watch --once; }
eventually() { # description, command...
    local desc="$1" i; shift
    for i in $(seq 100); do "$@" >/dev/null 2>&1 && { pass "$desc"; return; }; sleep 0.1; done
    fail "$desc"
}
gone() { ! kill -0 "$1" 2>/dev/null; }
listed() { load status | grep -q "$1"; }

echo '== admission'
machine 80 100 5
out=$(load check 2>&1); rc=$?
assert_eq 'refuses with no watcher sample' 75 "$rc"
assert_contains 'names the missing watcher' 'start the watcher' "$out"
tick
assert_rc 'admits on a healthy machine' 0 load check
machine 80 100 17
assert_rc 'high load alone is admitted while memory is free' 0 load check
machine 80 100 31
out=$(load check 2>&1); rc=$?
assert_eq 'refuses above the hard load ceiling' 75 "$rc"
assert_contains 'names the ceiling' 'hard ceiling 30.0' "$out"
machine 25 100 5
out=$(load check 2>&1); rc=$?
assert_eq 'refuses on low memory' 75 "$rc"
assert_contains 'names free memory' 'free memory 25% < 30%' "$out"
machine 80 500 5
assert_contains 'refuses while swap grows' 'swap grew 400 MB' "$(load check 2>&1)"
machine null 100 5
assert_contains 'refuses when memory is unreadable' 'free memory unreadable' "$(load check 2>&1)"
machine 80 100 5

echo '== slots'
for n in a b; do load hold --name "$n" --kind build --minutes 40 >/dev/null; done
load hold --name lens1 --kind lens-agy --minutes 10 >/dev/null
assert_rc 'a second AGY lens fits in the last half slot' 0 load check --kind lens-agy
out=$(load check --kind build 2>&1); rc=$?
assert_eq 'a build does not fit in half a slot' 75 "$rc"
assert_contains 'says how many slots are in use' 'slots 2.5 in use + 1 > 3' "$out"
machine 80 100 16
assert_eq 'an AGY lens takes a whole slot when load is up' 75 "$(load check --kind lens-agy >/dev/null 2>&1; echo $?)"
machine 80 100 5
load hold --name a --kind build --minutes 40 >/dev/null 2>&1
assert_eq 'a live name is not reused' 75 "$?"
load run --wait --poll 0.2 --name queued --kind build --minutes 1 --log "$WORK/queued.log" \
    -- /bin/echo ran >/dev/null 2>"$WORK/queued.err" &
queued=$!
sleep 1
assert_contains 'a waiting job says so' 'queued waiting: slots' "$(cat "$WORK/queued.err")"
assert_eq 'a waiting job has not started' '' "$(cat "$WORK/queued.log" 2>/dev/null)"
load release --name a >/dev/null
wait "$queued"
assert_eq 'a waiting job runs once a slot is free' ran "$(cat "$WORK/queued.log")"
load release --name b >/dev/null; load release --name lens1 >/dev/null
assert_not_contains 'released jobs hold no slot' 'held' "$(load status)"

echo '== jobs'
load run --name ok --kind build --minutes 1 --log "$WORK/ok.log" -- /bin/bash -c 'exit 7'
assert_eq 'a job keeps its exit status' 7 "$?"
mkdir "$WORK/tree"
load run --name long --kind build --minutes 1 --log "$WORK/long.log" --cwd "$WORK/tree" \
    -- /bin/bash -c 'perl -MPOSIX -e "setpgid(0,0); exec q(sleep), 300" & echo $!; wait' >/dev/null 2>&1 &
long=$!
eventually 'the job starts its child' test -s "$WORK/long.log"
child=$(head -1 "$WORK/long.log")
out=$(load check --cwd "$WORK/tree" 2>&1)
assert_contains 'refuses a second job in a live worktree' 'long is already working in' "$out"

state_of() { ps -o state= -p "$1" | cut -c1; }
machine 15 100 5
tick
eventually 'critical memory pauses the job and its children' test "$(state_of "$child")" = T
assert_contains 'the pause is recorded' '"event": "paused"' "$(cat "$RUN/events.jsonl")"
assert_contains 'a paused job keeps its slot' 'long paused' "$(load status)"
machine 25 100 5; tick
assert_eq 'it stays paused until memory is above the floor' T "$(state_of "$child")"
machine 80 100 5; tick
assert_not_contains 'it resumes when memory recovers' T "$(state_of "$child")"
out=$(load events)
assert_contains 'events prints the pause' paused "$out"
assert_contains 'events prints the resume' resumed "$out"

machine 15 100 5; sleep 0.1; python3 "$LOAD" watch --dir "$RUN" --once --pause-spacing 0; machine 80 100 5
load stop --name long >/dev/null
wait "$long"; rc=$?
assert_eq 'stopping a paused job ends it as stopped' 143 "$rc"
eventually 'and ends the child that left its process group' gone "$child"

echo '== hangs'
load run --name quiet --kind build --minutes 1 --log "$WORK/quiet.log" -- sleep 300 >/dev/null 2>&1 &
quiet=$!
eventually 'the quiet job is registered' listed quiet
load watch --once --hang-minutes 0; load watch --once --hang-minutes 0
assert_contains 'a silent idle job is reported as a hang' '"event": "hang", "job": "quiet"' "$(cat "$RUN/events.jsonl")"
assert_eq 'once' 1 "$(grep -c '"event": "hang"' "$RUN/events.jsonl")"
load stop --name quiet >/dev/null; wait "$quiet"

echo '== suite lock'
# shellcheck disable=SC2016 # Expanded by the suite's own shell.
show='printf "%s\n" "$CORTADO_TEST_JOBS"'
assert_eq 'a suite alone gets most of the cores' 8 "$(load suite -- /bin/bash -c "$show" 2>/dev/null)"
load hold --name other --kind build --minutes 40 >/dev/null
assert_eq 'a suite beside another job gets fewer' 4 "$(load suite -- /bin/bash -c "$show" 2>/dev/null)"
assert_eq 'a job does not count itself' 8 "$(BURNDOWN_JOB=other load suite -- /bin/bash -c "$show" 2>/dev/null)"
load release --name other >/dev/null
overlap="if ! mkdir '$WORK/busy' 2>/dev/null; then echo overlap; fi; sleep 0.5; rmdir '$WORK/busy' 2>/dev/null"
for n in 1 2 3; do load suite -- /bin/bash -c "$overlap" > "$WORK/suite$n" 2>/dev/null & done
wait
assert_eq 'suites never overlap' '' "$(cat "$WORK"/suite[123])"
assert_eq 'a suite keeps its exit status' 3 "$(load suite -- /bin/bash -c 'exit 3' >/dev/null 2>&1; echo $?)"
machine 20 100 5; tick
assert_eq 'a suite waits for memory, up to its limit' 75 \
    "$(load suite --poll 0.1 --wait-minutes 0.01 -- /bin/echo ran >/dev/null 2>&1; echo $?)"
machine 80 100 5

echo '== time cap'
/bin/bash "$SCRIPTS/capped.sh" 1 /bin/bash -c \
    'perl -MPOSIX -e "setpgid(0,0); exec q(sleep), 300" & echo $! > "$0"; wait' "$WORK/capped" 2>/dev/null
assert_eq 'the cap exits 124' 124 "$?"
eventually 'the cap ends a child that left its process group' gone "$(cat "$WORK/capped")"

echo '== the watcher'
load start >/dev/null
assert_contains 'only one watcher runs' 'already running' "$(load start 2>&1)"
load unwatch >/dev/null
eventually 'unwatch stops it' /bin/bash -c "grep -q watch_stopped '$RUN/events.jsonl'"

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
