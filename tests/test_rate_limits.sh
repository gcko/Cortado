#!/bin/bash
# ABOUTME: Tests for modules/rate-limits.sh -- cortado_utc_epoch (the #38 resets_at
# ABOUTME: ISO-8601 -> epoch parser in lib/platform.sh, BSD/macOS and GNU/Linux date) and
# ABOUTME: credential-file permission enforcement, no-Keychain fallback, and
# ABOUTME: _check_backoff (the post-429 cooldown-state file reader).
# ABOUTME: Run with: bash tests/test_rate_limits.sh

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/assert.sh
. "$SCRIPT_DIR/tests/lib/assert.sh" indented

# Load the module under test and the platform helpers it parses resets_at with.
. "$SCRIPT_DIR/modules/rate-limits.sh"
# shellcheck source=lib/platform.sh
. "$SCRIPT_DIR/lib/platform.sh"

# -----------------------------------------------------------------------------
# cortado_utc_epoch <iso-8601-utc-timestamp>
# Converts a UTC ISO-8601 timestamp (fractional seconds already stripped by the
# caller via ${reset%%.*}) to epoch seconds. It must work on BOTH BSD `date -j -f`
# (macOS) and GNU `date -d` (Linux) -- #38 added the GNU
# fallback so time-remaining stopped vanishing off macOS -- and emit 0 when the
# timestamp is unparseable. The expected epochs are UTC and identical on both date
# variants. (The caller guards empty input with `[ -n ... ]`; the empty-string case,
# which GNU `date -d ""` resolves to midnight-today rather than 0, is unreachable
# and intentionally not asserted here.)
# -----------------------------------------------------------------------------
echo "=== cortado_utc_epoch Tests ==="
assert_eq "parses a UTC midnight timestamp to epoch"   "1767225600" "$(cortado_utc_epoch '2026-01-01T00:00:00')"
assert_eq "parses a different year (not hardcoded)"    "1735689600" "$(cortado_utc_epoch '2025-01-01T00:00:00')"
assert_eq "parses the time-of-day, not just the date"  "1767270600" "$(cortado_utc_epoch '2026-01-01T12:30:00')"
assert_eq "unparseable input falls back to 0"          "0"          "$(cortado_utc_epoch 'not-a-date')"

# Load utils.sh too -- _check_backoff needs _file_mtime + CACHE_DIR from it.
# shellcheck source=/dev/null
. "$SCRIPT_DIR/modules/utils.sh"

# -----------------------------------------------------------------------------
# _get_claude_token / _credentials_file_is_private
# A plaintext OAuth token may only be read from an owner-only credentials file.
# Stub `security` so a rejected file can never fall through to the developer's
# real macOS Keychain while this test runs.
# -----------------------------------------------------------------------------
echo "=== Credential Permission Tests ==="
TOKEN_CONFIG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/cortado-token-test.XXXXXX")"
TOKEN_BIN="$TOKEN_CONFIG_DIR/bin"
mkdir -p "$TOKEN_BIN"
cat > "$TOKEN_BIN/security" <<'STUB'
#!/bin/sh
printf 'unexpected Keychain invocation\n' >> "$KEYCHAIN_SENTINEL"
exit 1
STUB
KEYCHAIN_SENTINEL="$TOKEN_CONFIG_DIR/keychain-called"
export KEYCHAIN_SENTINEL
chmod 700 "$TOKEN_BIN/security"
printf '{"claudeAiOauth":{"accessToken":"permission-test-token"}}\n' > "$TOKEN_CONFIG_DIR/.credentials.json"

chmod 600 "$TOKEN_CONFIG_DIR/.credentials.json"
assert_eq "owner-only credentials file is accepted" \
    "permission-test-token" \
    "$(CLAUDE_CONFIG_DIR="$TOKEN_CONFIG_DIR" PATH="$TOKEN_BIN:$PATH" _get_claude_token)"

chmod 640 "$TOKEN_CONFIG_DIR/.credentials.json"
assert_eq "group-readable credentials file is rejected" \
    "" \
    "$(CLAUDE_CONFIG_DIR="$TOKEN_CONFIG_DIR" PATH="$TOKEN_BIN:$PATH" _get_claude_token)"

chmod 604 "$TOKEN_CONFIG_DIR/.credentials.json"
assert_eq "world-readable credentials file is rejected" \
    "" \
    "$(CLAUDE_CONFIG_DIR="$TOKEN_CONFIG_DIR" PATH="$TOKEN_BIN:$PATH" _get_claude_token)"

rm -f "$TOKEN_CONFIG_DIR/.credentials.json"

# -----------------------------------------------------------------------------
# Missing, malformed or unrelated credentials must fail closed without asking
# security for credentials (the sentinel is local and never reads Keychain).
# -----------------------------------------------------------------------------
assert_eq "missing credentials file returns no token" \
    "" "$(CLAUDE_CONFIG_DIR="$TOKEN_CONFIG_DIR" PATH="$TOKEN_BIN:$PATH" _get_claude_token)"
printf '{not-json' > "$TOKEN_CONFIG_DIR/.credentials.json"
chmod 600 "$TOKEN_CONFIG_DIR/.credentials.json"
assert_eq "malformed credentials return no token" \
    "" "$(CLAUDE_CONFIG_DIR="$TOKEN_CONFIG_DIR" PATH="$TOKEN_BIN:$PATH" _get_claude_token)"
printf '{"mcpOAuth":{"server":{"accessToken":"unrelated-token"}}}' > "$TOKEN_CONFIG_DIR/.credentials.json"
assert_eq "unrelated MCP token is not used" \
    "" "$(CLAUDE_CONFIG_DIR="$TOKEN_CONFIG_DIR" PATH="$TOKEN_BIN:$PATH" _get_claude_token)"
assert_eq "no credential path calls security" "false" "$([ -e "$KEYCHAIN_SENTINEL" ] && echo true || echo false)"
rm -f "$TOKEN_CONFIG_DIR/.credentials.json" "$KEYCHAIN_SENTINEL"

rm -f "$TOKEN_BIN/security"
rmdir "$TOKEN_BIN" "$TOKEN_CONFIG_DIR" 2>/dev/null

# Sandbox CACHE_DIR so the suite never touches the real ~/.claude/cortado-cache.
TEST_BASE="$(mktemp -d "${TMPDIR:-/tmp}/cortado-backoff-test.XXXXXX")"
CACHE_DIR="$TEST_BASE/cache"
mkdir -p "$CACHE_DIR"
BACKOFF_FILE="$CACHE_DIR/rate_limits_backoff"

# -----------------------------------------------------------------------------
# _check_backoff
# After a 429 the module writes $CACHE_DIR/rate_limits_backoff: line 1 is the
# retry-after duration in seconds, the file mtime is when the 429 happened. While
# now-mtime < duration it prints the seconds remaining and returns 0 (still in
# cooldown). Once the window elapses it returns 1 and leaves the marker for
# a later 429 to replace. A missing file returns 1 with no output. The
# duration falls back to RATE_BACKOFF_SECONDS (default 300) when the first
# line is empty. We age the file with `touch -t` and assert on the
# return code / side-effect (not the exact remaining seconds, which drifts ~1s).
# -----------------------------------------------------------------------------
echo "=== _check_backoff Tests ==="

# No backoff file -> not in cooldown.
out="$(_check_backoff)"; rc=$?
assert_eq "no backoff file returns non-zero"                  "1" "$rc"
assert_eq "no backoff file prints nothing"                   ""  "$out"

# Active cooldown: a long duration written just now -> remaining printed, file kept.
printf '999999\n' > "$BACKOFF_FILE"
out="$(_check_backoff)"; rc=$?
assert_eq "active backoff returns zero"                       "0" "$rc"
assert_eq "active backoff prints a numeric remaining"         "1" "$(printf '%s' "$out" | grep -qE '^[0-9]+$' && echo 1 || echo 0)"
assert_eq "active backoff keeps the file"                     "1" "$([ -f "$BACKOFF_FILE" ] && echo 1 || echo 0)"

# An expired cooldown leaves its marker until a later 429 replaces it.
printf '1\n' > "$BACKOFF_FILE"
touch -t 200001010000 "$BACKOFF_FILE"
out="$(_check_backoff)"; rc=$?
assert_eq "expired backoff returns non-zero"                  "1" "$rc"
assert_eq "expired backoff prints nothing"                   ""  "$out"
assert_eq "expired backoff leaves the marker for replacement" "1" "$([ -f "$BACKOFF_FILE" ] && echo 1 || echo 0)"

# Empty first line -> duration falls back to RATE_BACKOFF_SECONDS, fresh -> active.
RATE_BACKOFF_SECONDS=999999
: > "$BACKOFF_FILE"
out="$(_check_backoff)"; rc=$?
assert_eq "empty duration falls back to RATE_BACKOFF_SECONDS" "0" "$rc"
unset RATE_BACKOFF_SECONDS

# Non-numeric first line (e.g. a raw HTTP-date retry-after header or a corrupted
# file) -> also falls back to the default; it must not leak into $(( )).
RATE_BACKOFF_SECONDS=999999
printf 'Wed, 21 Oct 2026 07:28:00 GMT\n' > "$BACKOFF_FILE"
out="$(_check_backoff)"; rc=$?
assert_eq "non-numeric duration returns zero"                 "0" "$rc"
assert_eq "non-numeric duration prints a numeric remaining"   "1" "$(printf '%s' "$out" | grep -qE '^[0-9]+$' && echo 1 || echo 0)"
assert_eq "non-numeric duration falls back to default"        "0" "$([ "$out" -gt 900000 ] && echo 0 || echo 1)"
unset RATE_BACKOFF_SECONDS

# Zero duration -> treated as invalid (a 0 would end the cooldown instantly).
RATE_BACKOFF_SECONDS=999999
printf '0\n' > "$BACKOFF_FILE"
out="$(_check_backoff)"; rc=$?
assert_eq "zero duration returns zero"                        "0" "$rc"
assert_eq "zero duration prints a numeric remaining"          "1" "$(printf '%s' "$out" | grep -qE '^[0-9]+$' && echo 1 || echo 0)"
assert_eq "zero duration falls back to default"               "0" "$([ "$out" -gt 900000 ] && echo 0 || echo 1)"
unset RATE_BACKOFF_SECONDS

# -----------------------------------------------------------------------------
# _get_projection_status <projected>
# The 5h/7d projection indicator (rate-limits.sh:178). Suppressed (empty) when
# RATE_SHOW_PROJECTION is off, or when projected usage is below the warning
# threshold -- an indicator only appears once usage projects into warning/critical
# territory, where it delegates to get_status. Defaults: warn 80, crit 100.
# STATUS_STYLE=ascii pins get_status to byte-clean [WARN]/[CRIT]; the per-command
# env vars are scoped to their own $(...) subshell so they don't leak between asserts.
# -----------------------------------------------------------------------------
echo "=== _get_projection_status Tests ==="
STATUS_STYLE=ascii
DISPLAY_MODE=compact
USE_STATUS_INDICATORS=true
unset RATE_SHOW_PROJECTION RATE_WARNING_THRESHOLD RATE_CRITICAL_THRESHOLD

assert_eq "disabled -> empty even when projected is high" ""       "$(RATE_SHOW_PROJECTION=false _get_projection_status 90)"
assert_eq "below the default warning (80) -> empty"       ""       "$(_get_projection_status 50)"
assert_eq "at the warning boundary (80) shows warning"    "[WARN]" "$(_get_projection_status 80)"
assert_eq "above warning, below critical -> warning"      "[WARN]" "$(_get_projection_status 85)"
assert_eq "at/above critical (100) -> critical"           "[CRIT]" "$(_get_projection_status 100)"
assert_eq "custom warning threshold is honored"           "[WARN]" "$(RATE_WARNING_THRESHOLD=50 _get_projection_status 60)"
assert_eq "below the custom warning threshold -> empty"   ""       "$(RATE_WARNING_THRESHOLD=50 _get_projection_status 40)"
assert_eq "disabled beats a critical projection"          ""       "$(RATE_SHOW_PROJECTION=false _get_projection_status 150)"

# -----------------------------------------------------------------------------
# _payload_recorded_recently <now> <ttl>
# The stamp holds the time it was written. One that is not a number, or is ahead
# of the clock, counts as missing (#121).
# -----------------------------------------------------------------------------
echo "=== _payload_recorded_recently Tests ==="
recorded() {
    local CACHE_DIR
    CACHE_DIR=$(mktemp -d "${TMPDIR:-/tmp}/cortado-stamp.XXXXXX") || return 2
    [ "$1" = missing ] || printf '%b' "$1" > "$CACHE_DIR/rate_limits_payload_recorded"
    if _payload_recorded_recently 1800000000 "${2:-120}"; then echo recent; else echo due; fi
    rm -rf "$CACHE_DIR"
}
assert_eq "a stamp of this second is recent"      recent "$(recorded '1800000000\n')"
assert_eq "a stamp as old as the TTL is recent"   recent "$(recorded '1799999880\n')"
assert_eq "a stamp older than the TTL is due"     due    "$(recorded '1799999879\n')"
assert_eq "a stamp without a newline counts"      recent "$(recorded '1800000000')"
assert_eq "no stamp is due"                       due    "$(recorded missing)"
assert_eq "an empty stamp is due"                 due    "$(recorded '')"
assert_eq "a stamp ahead of the clock is due"     due    "$(recorded '1800000001\n')"
assert_eq "a stamp that is not a number is due"   due    "$(recorded 'soon\n')"
assert_eq "a zero-prefixed stamp is due"          due    "$(recorded '01800000000\n')"
# shellcheck disable=SC2016 # The stamp holds the expression as text.
assert_eq "an expression is not evaluated"        due    "$(recorded 'a[$(echo 1)]\n')"

# -----------------------------------------------------------------------------
# _read_usage_windows <history file> <5h reset> <7d reset>
# One read of the history file gives each window the first and last of its final
# 10 (5h) or 50 (7d) rows. The pipelines it replaced are the reference (#121).
# -----------------------------------------------------------------------------
echo "=== _read_usage_windows Tests ==="
WINDOW_DIR=$(mktemp -d "${TMPDIR:-/tmp}/cortado-windows.XXXXXX")
FIVE=2027-01-15T11:20:00Z
SEVEN=2027-01-20T00:00:00Z

# window_rows <count> <eol> - rows of both windows, between rows of older ones.
window_rows() {
    local i
    printf '1000,1,1,2026-01-01T00:00:00Z,2026-01-01T00:00:00Z%b' "$2"
    for ((i = 1; i <= $1; i++)); do
        printf '%d,%d,%d,%s,%s%b' "$((2000 + i))" "$i" "$((i * 2))" "$FIVE" "$SEVEN" "$2"
    done
    printf '\n\n3000,3,3,other,other%b' "$2"
}

check_windows() {
    local desc="$1" file="$2" reset count row expected actual
    local window_5h_first window_5h_last window_7d_first window_7d_last
    window_5h_first='' window_5h_last='' window_7d_first='' window_7d_last=''
    _read_usage_windows "$file" "$FIVE" "$SEVEN"
    expected=
    for reset in "$FIVE:10" "$SEVEN:50"; do
        count=${reset##*:}
        row=$(grep -F "${reset%:*}" "$file" 2>/dev/null | tail -"$count")
        expected="${expected}[$(echo "$row" | head -1)][$(echo "$row" | tail -1)]"
    done
    actual="[$window_5h_first][$window_5h_last][$window_7d_first][$window_7d_last]"
    assert_eq "$desc" "$expected" "$actual"
}

for count in 0 1 9 10 11 49 50 51 120; do
    window_rows "$count" '\n' > "$WINDOW_DIR/rows"
    check_windows "$count matching rows" "$WINDOW_DIR/rows"
done
window_rows 12 '\r\n' > "$WINDOW_DIR/crlf"
check_windows "CRLF rows keep their carriage returns" "$WINDOW_DIR/crlf"
printf '5,1,2,%s,%s\n6,3,4,%s,%s' "$FIVE" "$SEVEN" "$FIVE" "$SEVEN" > "$WINDOW_DIR/open"
check_windows "a last row without a newline counts" "$WINDOW_DIR/open"
window_rows 1500 '\n' > "$WINDOW_DIR/large"
check_windows "a history over 50 KB is read whole" "$WINDOW_DIR/large"
# A row holding a reset is taken only if its time is digits and its window's
# reading a number: the rest of it reaches arithmetic.
printf '%s\n' "$FIVE" "-n $SEVEN" "soon,1,2,$FIVE,$SEVEN" "6,1x,2y,$FIVE,$SEVEN" "7,x,y,$FIVE,$SEVEN" "8,3,4,$FIVE,$SEVEN" \
    "9,,y,$FIVE,$SEVEN" > "$WINDOW_DIR/bad"
window_5h_first='' window_5h_last='' window_7d_first='' window_7d_last=''
_read_usage_windows "$WINDOW_DIR/bad" "$FIVE" "$SEVEN"
assert_eq "bad rows are taken by neither window" \
    "[8,3,4,$FIVE,$SEVEN][8,3,4,$FIVE,$SEVEN][8,3,4,$FIVE,$SEVEN][8,3,4,$FIVE,$SEVEN]" \
    "[$window_5h_first][$window_5h_last][$window_7d_first][$window_7d_last]"
printf '%s\n' "7,1,x,$FIVE,$SEVEN" "8,x,2,$FIVE,$SEVEN" > "$WINDOW_DIR/oneside"
window_5h_first='' window_5h_last='' window_7d_first='' window_7d_last=''
_read_usage_windows "$WINDOW_DIR/oneside" "$FIVE" "$SEVEN"
assert_eq "each window judges only its own reading" \
    "[7,1,x,$FIVE,$SEVEN][8,x,2,$FIVE,$SEVEN]" "[$window_5h_first][$window_7d_first]"

# cut's field rules: a line with no delimiter is every field.
for line in 'a,b,c,d' 'a,b' 'a,,c' 'plain' '' ',' $'1,2,3\r' '08,09,010'; do
    for field in 1 2 3; do
        _history_field_reply "$line" "$field"
        assert_eq "field $field of [$line]" "$(echo "$line" | cut -d',' -f"$field")" "$REPLY"
    done
done
rm -rf "$WINDOW_DIR"

rm -f "$BACKOFF_FILE"
rmdir "$CACHE_DIR" "$TEST_BASE" 2>/dev/null

echo ""
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
