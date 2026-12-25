#!/bin/bash
# Decide whether CI's Apple jq job must run its suites. Prints run=true or
# run=false (for GITHUB_OUTPUT) and the reason on stderr.
#
#   /bin/bash tests/ci-apple-jq.sh <event name> <base commit id>
#
# Run it from the repository root. It skips only a pull request whose every
# changed path is known not to affect how the JSON suites behave. A push, an
# unknown path, or a change list that cannot be determined runs everything.
# Shipped code counts even when it never calls jq itself, since modules read
# the values jq parsed.
set -u

decide() {
    printf 'Apple jq suites: %s\n' "$2" >&2
    printf 'run=%s\n' "$1"
    exit 0
}

event="${1:-}"
base="${2:-}"
list="$(dirname "${BASH_SOURCE[0]}")/jq-suites.txt"

[ "$event" = pull_request ] || decide true "not a pull request"
case "$base" in
    ''|*[!0-9a-f]*) decide true "no base commit" ;;
esac
[ "${#base}" -eq 40 ] || decide true "no base commit"
[ -r "$list" ] || decide true "cannot read the suite list"
merge_base=$(git merge-base HEAD "$base") || decide true "no merge base"
# --no-renames lists the old path of a moved file as well as the new one.
changed=$(git diff --no-renames --name-only "$merge_base" HEAD) || decide true "cannot list the changes"
[ -n "$changed" ] || decide true "empty change list"

while IFS= read -r path; do
    case "$path" in
        # A case * also matches "/", so take nested paths before the suites.
        tests/*/*) decide true "$path changed" ;;
        tests/test_*.sh)
            # A suite counts when the Apple pass runs it.
            if awk -v name="${path#tests/}" '$1 == name { found = 1 } END { exit !found }' "$list"; then
                decide true "$path changed"
            fi ;;
        # A JSON suite runs the module recipe in this guide.
        docs/custom-modules.md|.github/*|lib/*|modules/*|tests/*) decide true "$path changed" ;;
        *.md|docs/*|.claude/*|LICENSE|NOTICE|demo.tape|demo.gif) ;;
        *) decide true "$path changed" ;;
    esac
done <<< "$changed"

decide false "no changed file affects them"
