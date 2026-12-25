#!/bin/bash
# The CI scripts and the parts of the workflow they depend on: the one required
# check, the skip decision for the Apple parser suites, and the ShellCheck
# cache scope. Git runs only in a private directory.
# The awk programs and workflow expressions are single-quoted on purpose.
# shellcheck disable=SC2016
set -u

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/assert.sh
. "$PROJECT_ROOT/tests/lib/assert.sh" plain
RESULT="$PROJECT_ROOT/tests/ci-required-result.sh"
SCOPE="$PROJECT_ROOT/tests/ci-apple-jq.sh"
WORKFLOW="$PROJECT_ROOT/.github/workflows/ci.yml"
TEST_BASE=$(mktemp -d) || exit 1
trap 'rm -rf "$TEST_BASE"' EXIT

# --- the required check's verdict --------------------------------------------
verdict() {
    status=0
    /bin/bash "$RESULT" "$@" > /dev/null 2>&1 || status=$?
}
verdict success
assert_eq 'one successful job passes' 0 "$status"
verdict success success
assert_eq 'all successful jobs pass' 0 "$status"
for bad in failure cancelled skipped '' neutral; do
    verdict "$bad"
    assert_eq "a [$bad] job fails the check" 1 "$status"
    verdict success "$bad" success
    assert_eq "a [$bad] job among successful ones fails the check" 1 "$status"
done
verdict
assert_eq 'no results at all fails the check' 1 "$status"

# --- whether the Apple parser suites must run --------------------------------
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
repo="$TEST_BASE/repo"
git init -q "$repo" || exit 1
mkdir -p "$repo/modules" "$repo/docs"
echo old > "$repo/modules/battery.sh"
echo old > "$repo/docs/install.md"
git -C "$repo" add . && git -C "$repo" commit -qm base || exit 1
base=$(git -C "$repo" rev-parse HEAD)

# scope <event> <base sha>: the script's stdout, run inside the fake repo.
scope() {
    (cd "$repo" && /bin/bash "$SCOPE" "$@" 2>/dev/null)
}
# changed <path>...: commit a change to each path on top of the base.
changed() {
    local path
    git -C "$repo" reset -q --hard "$base"
    for path in "$@"; do
        mkdir -p "$repo/$(dirname "$path")"
        echo new >> "$repo/$path"
    done
    git -C "$repo" add -A && git -C "$repo" commit -qm change
}
# expect <true|false> <path>...
expect() {
    local want="$1"
    shift
    changed "$@"
    assert_eq "a change to $* gives run=$want" "run=$want" "$(scope pull_request "$base")"
}

for path in README.md CHANGELOG.md AGENTS.md docs/install.md docs/new/page.md docs/image.png \
    .claude/skills/burndown/SKILL.md .claude/skills/burndown/scripts/load.py \
    LICENSE NOTICE demo.tape demo.gif tests/test_battery.sh tests/test_run_suites.sh; do
    expect false "$path"
done
for path in .github/workflows/ci.yml tests/run-jq-variants.sh tests/run-suites.sh tests/jq-suites.txt \
    tests/lib/assert.sh tests/ci-apple-jq.sh tests/golden/default.out tests/flaky.txt \
    cortado.sh cortado.conf install.sh get-cortado.sh VERSION lib/doctor.sh modules/payload.sh \
    modules/context.sh modules/new.sh tests/test_payload_parse.sh tests/test_update.sh \
    docs/custom-modules.md something-unknown modules/notes.md lib/notes.md tests/notes.md \
    .github/notes.md tests/test_fixtures/helper.sh; do
    expect true "$path"
done
expect false README.md docs/install.md
expect true README.md modules/context.sh
expect true 'docs/odd"name.md'

git -C "$repo" reset -q --hard "$base"
git -C "$repo" mv modules/battery.sh docs/battery.md && git -C "$repo" commit -qm move
assert_eq 'moving shipped code into docs still runs' 'run=true' "$(scope pull_request "$base")"
git -C "$repo" reset -q --hard "$base"
git -C "$repo" rm -q modules/battery.sh && git -C "$repo" commit -qm delete
assert_eq 'deleting shipped code runs' 'run=true' "$(scope pull_request "$base")"

# Fail safe.
changed README.md
assert_eq 'a push runs everything' 'run=true' "$(scope push "$base")"
assert_eq 'an unknown event runs everything' 'run=true' "$(scope '' "$base")"
assert_eq 'a missing base runs everything' 'run=true' "$(scope pull_request)"
assert_eq 'a base that is not a commit id runs everything' 'run=true' "$(scope pull_request HEAD^)"
assert_eq 'an unreachable base runs everything' 'run=true' \
    "$(scope pull_request 0123456789012345678901234567890123456789)"
assert_eq 'an empty change list runs everything' 'run=true' \
    "$(scope pull_request "$(git -C "$repo" rev-parse HEAD)")"
assert_eq 'outside a repository runs everything' 'run=true' \
    "$(cd "$TEST_BASE" && GIT_CEILING_DIRECTORIES="$TEST_BASE" /bin/bash "$SCOPE" pull_request "$base" 2>/dev/null)"
empty_reason=$( (cd "$repo" && /bin/bash "$SCOPE" pull_request "$(git rev-parse HEAD)") 2>&1 >/dev/null)
assert_contains 'an empty change list is named as the reason' 'empty change list' "$empty_reason"
odd=zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz
git -C "$repo" branch "$odd" "$base"
assert_eq 'a ref that only has the length of a commit id runs everything' 'run=true' "$(scope pull_request "$odd")"

# A git command that prints a plausible answer and then fails is not trusted.
real_git=$(type -P git)
mkdir "$TEST_BASE/bin"
printf '%s\n' '#!/bin/bash' \
    'if [ "$1" = "$BREAK" ]; then "$REAL_GIT" "$@"; exit 1; fi' \
    'exec "$REAL_GIT" "$@"' > "$TEST_BASE/bin/git"
chmod +x "$TEST_BASE/bin/git"
for command in merge-base diff; do
    assert_eq "a failing git $command runs everything" 'run=true' \
        "$(PATH="$TEST_BASE/bin:$PATH" REAL_GIT="$real_git" BREAK="$command" scope pull_request "$base")"
done
mkdir "$TEST_BASE/nolist"
cp "$SCOPE" "$TEST_BASE/nolist/"
assert_eq 'a missing suite list runs everything' 'run=true' \
    "$(cd "$repo" && /bin/bash "$TEST_BASE/nolist/ci-apple-jq.sh" pull_request "$base" 2>/dev/null)"

# A listed suite that reads a repository document makes that document count.
docs_read=$(cd "$PROJECT_ROOT/tests" &&
    awk '$1 !~ /^[#!]/ && NF { print $1 }' jq-suites.txt | while IFS= read -r suite; do
        grep -Eoh '\$(PROJECT_)?ROOT/[A-Za-z0-9_./-]+\.md' "$suite"
    done | sed 's/^[^/]*\///' | sort -u)
assert_contains 'the document guard sees the module guide' 'docs/custom-modules.md' "$docs_read"
for path in $docs_read; do
    expect true "$path"
done

# --- the workflow -------------------------------------------------------------
# job <id>: that job's lines.
job() {
    awk -v id="  $1:" '/^jobs:/ { jobs = 1; next }
        jobs && /^  [^ #]/ { on = (index($0, id) == 1); next }
        on' "$WORKFLOW"
}
# Every job header, with or without a trailing comment.
ids=$(awk '/^jobs:/ { jobs = 1; next } jobs && /^  [^ #]/ { sub(/:.*/, ""); print $1 }' "$WORKFLOW")
gate=$(job required)
assert_eq 'the gate job has a fixed name' '    name: CI result' "$(printf '%s\n' "$gate" | grep -x '    name: .*')"
assert_eq 'the gate job always runs, and no step in it is conditional' '    if: always()' \
    "$(printf '%s\n' "$gate" | grep -E '^ *(- )?if:')"
needs=" $(printf '%s\n' "$gate" | sed -n 's/^    needs: \[\(.*\)\]$/\1/p' | tr ',' ' ') "
needs=$(printf '%s' "$needs" | tr -s ' ')
for id in $ids; do
    [ "$id" = required ] || assert_contains "the gate needs the $id job" " $id " "$needs"
done
assert_contains 'the gate passes every needed result to the script' \
    "RESULTS: \${{ join(needs.*.result, ' ') }}" "$gate"
assert_contains 'the gate runs the verdict script' 'tests/ci-required-result.sh $RESULTS' "$gate"
for name in 'macOS (Bash 3.2, Homebrew jq)' 'macOS (Bash 3.2, Apple jq)' 'Ubuntu'; do
    assert_contains "the required job name [$name] is unchanged" "- name: $name"$'\n' "$(job checks)"$'\n'
done
assert_eq 'every action is pinned to a full commit id with its version' '' \
    "$(grep -E '^ *(- )?uses:' "$WORKFLOW" | grep -Ev 'uses: actions/[A-Za-z0-9_/-]+@[0-9a-f]{40} # v[0-9.]+$')"

# step <name>: that step's lines.
step() {
    awk -v name="      - name: $1" '/^      - / { on = ($0 == name) } /^  [^ ]/ { on = 0 } on' "$WORKFLOW"
}
# Only an explicit run=false skips: the Homebrew job has no decision at all.
assert_eq 'the macOS suites run unless the decision is run=false' \
    "        if: \${{ !cancelled() && steps.tools.outcome == 'success' && runner.os == 'macOS' && steps.scope.outputs.run != 'false' }}" \
    "$(step "Run the suites with macOS system Bash and \${{ matrix.jq == 'apple' && 'Apple' || 'Homebrew' }} jq" | grep -E '^ *if:')"
assert_eq 'the Ubuntu suites run whenever the tools are there' \
    "        if: \${{ !cancelled() && steps.tools.outcome == 'success' && runner.os != 'macOS' }}" \
    "$(step 'Run all suites' | grep -E '^ *if:')"
scope_step=$(step 'Decide whether the Apple jq suites must run')
assert_eq 'the decision gets the real event name' '          EVENT_NAME: ${{ github.event_name }}' \
    "$(printf '%s\n' "$scope_step" | grep -F 'EVENT_NAME:')"
assert_eq 'the decision passes that event name on' \
    '        run: /bin/bash tests/ci-apple-jq.sh "$EVENT_NAME" "$BASE_SHA" >> "$GITHUB_OUTPUT"' \
    "$(printf '%s\n' "$scope_step" | grep -E '^ *run:')"
# The installer's end-to-end run has its own step, so the job log shows what
# it checked. It runs on macOS and Ubuntu and is never tolerated.
e2e_step=$(step 'Install, update and uninstall end to end')
assert_eq 'the installer runs end to end on macOS and Ubuntu' \
    "        if: \${{ !cancelled() && steps.tools.outcome == 'success' && matrix.jq != 'apple' }}" \
    "$(printf '%s\n' "$e2e_step" | grep -E '^ *if:')"
assert_eq 'the end-to-end step runs the installer scenario' '        run: /bin/bash tests/test_install_e2e.sh' \
    "$(printf '%s\n' "$e2e_step" | grep -E '^ *run:')"
# The process budget is checked in every job, before anything that runs suites.
count_step=$(step 'Count the processes a render starts')
assert_eq 'every job counts the render processes' \
    "        if: \${{ !cancelled() && steps.tools.outcome == 'success' }}" \
    "$(printf '%s\n' "$count_step" | grep -E '^ *if:')"
assert_eq 'the count step runs the process check' '        run: /bin/bash tests/render_processes.sh' \
    "$(printf '%s\n' "$count_step" | grep -E '^ *run:')"
assert_eq 'the processes are counted before the end-to-end run and the suites' \
    'Count the processes a render starts' \
    "$(sed -n 's/^      - name: //p' "$WORKFLOW" |
        grep -E '^(Count the processes|Record |Install, update|Run the suites|Run all suites)' | head -n 1)"
# A tolerated failure reads as success, so only the cache and timing steps may.
tolerated=$(awk '/^ *#/ { next }
    /^  [^ ]/ { name = $0; sub(/^ +/, "", name) }
    /^      - / { name = $0; sub(/^      - (name: )?/, "", name) }
    /continue-on-error/ { value = $0; sub(/.*continue-on-error[^:]*: */, "", value); print name "|" value }' "$WORKFLOW")
assert_eq 'only the cache and timing steps continue on error' \
    "$(printf '%s\n' 'Restore the cached ShellCheck|true' 'Save the ShellCheck cache|true' \
        "Record default render p50 and p95|\${{ runner.os != 'Linux' }}" \
        'Record warm all-modules render p50 and p95|true')" \
    "$tolerated"
assert_contains 'only a pull request restores the cached ShellCheck' \
    "github.event_name == 'pull_request'" "$(step 'Restore the cached ShellCheck')"
assert_contains 'only a push to main saves the ShellCheck cache' \
    "github.event_name == 'push' && github.ref == 'refs/heads/main'" "$(step 'Save the ShellCheck cache')"
assert_eq 'no cache step falls back to a partial key' '' "$(grep -F 'restore-keys' "$WORKFLOW")"
assert_eq 'no combined cache action, which would save from any run' '' "$(grep -E 'uses: actions/cache@' "$WORKFLOW")"

printf '\nResults: %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
