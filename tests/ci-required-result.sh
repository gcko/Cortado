#!/bin/bash
# The verdict of the one required CI check: pass only when every job it needs
# succeeded. A failed, cancelled or skipped job fails it, and so does an empty
# or unknown result or no result at all.
#
#   /bin/bash tests/ci-required-result.sh <result>...
set -u

if [ "$#" -eq 0 ]; then
    echo "no job results: failing" >&2
    exit 1
fi
status=0
for result in "$@"; do
    [ "$result" = success ] || status=1
done
printf 'job results: %s\n' "$*"
exit "$status"
