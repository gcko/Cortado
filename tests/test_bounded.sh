#!/bin/bash
# The per-render wall clock in tests/lib/bounded.sh: a stalled render fails a
# check of the suite that ran it, is named, and leaves no process behind (#106).
set -u

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/assert.sh
. "$PROJECT_ROOT/tests/lib/assert.sh" plain
TEST_BASE=$(mktemp -d) || exit 1
trap 'rm -rf "$TEST_BASE"' EXIT
mkdir "$TEST_BASE/bin" "$TEST_BASE/config" || exit 1

# A jq that never answers stalls a real render in its parser.
cat > "$TEST_BASE/bin/jq" <<'SHIM'
#!/bin/bash
printf '%s\n' "$$" > "$CLAUDE_CONFIG_DIR/jq.pid"
exec sleep 300
SHIM
chmod 700 "$TEST_BASE/bin/jq"

# A suite of its own, so its failure count and exit status can be checked.
cat > "$TEST_BASE/suite.sh" <<'SUITE'
. "$1/tests/lib/assert.sh" plain
out=$(printf '{}' | PATH="$2/bin:$PATH" CLAUDE_CONFIG_DIR="$2/config" bounded_bash "$1/cortado.sh" 2>/dev/null) # stalls
pass "the check after the stall"
printf 'failures=%s\n' "$FAIL"
[ "$FAIL" -eq 0 ]
SUITE
line=$(grep -n '# stalls$' "$TEST_BASE/suite.sh")
line=${line%%:*}

started=$SECONDS
report=$(RENDER_LIMIT=2 /bin/bash "$TEST_BASE/suite.sh" "$PROJECT_ROOT" "$TEST_BASE" 2>&1)
status=$?
assert_eq 'a stalled render fails its suite' 1 "$status"
assert_contains 'a stalled render is counted as one failure' 'failures=1' "$report"
assert_contains 'the failure names the render' "FAIL: render stalled: still running after 2s at suite.sh:$line" "$report"
assert_contains 'the suite carries on after a stall' 'PASS: the check after the stall' "$report"
if [ $((SECONDS - started)) -lt 60 ]; then pass 'the limit ends the render'
else fail "the limit ends the render (took $((SECONDS - started))s)"; fi

jq_pid=$(cat "$TEST_BASE/config/jq.pid" 2>/dev/null)
if [ -z "$jq_pid" ]; then
    fail 'the stalled render reached its parser'
else
    for ((i = 0; i < 100; i++)); do
        kill -0 "$jq_pid" 2>/dev/null || break
        sleep 0.05
    done
    if kill -0 "$jq_pid" 2>/dev/null; then
        fail "a stalled render's descendants are stopped"
        kill -KILL "$jq_pid"
    else
        pass "a stalled render's descendants are stopped"
    fi
fi

# A render that finishes keeps its input, output and status.
cat > "$TEST_BASE/echo.sh" <<'SCRIPT'
cat
printf '%s\n' "$1" >&2
exit 3
SCRIPT
out=$(printf 'input' | bounded_bash "$TEST_BASE/echo.sh" 'an argument' 2>"$TEST_BASE/err")
assert_eq 'a finished render keeps its status' 3 "$?"
assert_eq 'a finished render keeps its input and output' input "$out"
assert_eq 'a finished render keeps its arguments and stderr' 'an argument' "$(cat "$TEST_BASE/err")"
bounded_bash -c 'kill -TERM "$$"'
assert_eq 'a render ended by a signal keeps that status' 143 "$?"

printf 'Results: %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
