# shellcheck shell=bash
# A wall-clock limit for each test render, so a stalled one fails a check and
# is named instead of running the suite into its own timeout (#106).
# assert.sh sources this; a render is then either
#   bounded_bash "$tree/cortado.sh" ...              (as /bin/bash)
# or, where another command has to come first,
#   bounded_prefix; env X=1 "${BOUNDED[@]}" /bin/bash "$tree/cortado.sh"
# RENDER_LIMIT sets the limit in whole seconds.
#
# The limit covers the render process. A process it leaves behind that still
# holds its stdout or stderr is neither seen nor stopped, so a $( ) or a pipe
# around the render keeps waiting for it, up to the suite's own timeout.

BOUNDED_PL="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/bounded.pl"
BOUNDED_STALLS="${TMPDIR:-/tmp}/cortado-stalls.$$.$RANDOM"
# A loaded machine can take a render past Cortado's own deadline of 6 s, whose
# line would fail a check for no fault of the code. tests/test_render_deadline.sh
# sets its own.
export RENDER_TIMEOUT="${RENDER_TIMEOUT:-60}"

# Set BOUNDED to the command prefix, labelled with the calling lines.
bounded_prefix() {
    local i label=''
    for ((i = 1; i < ${#BASH_SOURCE[@]}; i++)); do
        [ "${BASH_SOURCE[i]}" != "${BASH_SOURCE[0]}" ] || continue
        label="$label ${BASH_SOURCE[i]##*/}:${BASH_LINENO[i - 1]}"
    done
    BOUNDED=(/usr/bin/perl "$BOUNDED_PL" "${RENDER_LIMIT:-60}" "$BOUNDED_STALLS" "$$" "${label# }")
}

bounded_bash() {
    local BOUNDED
    bounded_prefix
    "${BOUNDED[@]}" /bin/bash "$@"
}

# The render often runs in a subshell, whose counters are lost. bounded.pl
# signals the suite's own shell, which counts the failure here.
_bounded_stalled() {
    local line
    [ -f "$BOUNDED_STALLS" ] || return 0
    while IFS= read -r line; do fail "$line"; done < "$BOUNDED_STALLS"
    rm -f "$BOUNDED_STALLS"
}
trap _bounded_stalled USR1
