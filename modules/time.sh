# shellcheck shell=bash
# @cortado-module time
# @default true
# @args none
# @ttl 0
# @timeout-ms 0
# @platforms darwin,linux
# @menu core 11
# @description Date/time
# @config TIME_DATE_ICON:string
# @config TIME_CLOCK_ICON:string
# @config TIME_SHOW_DATE:bool
# @config TIME_SHOW_TIME:bool
# @config TIME_DATE_FORMAT:string
# @config TIME_TIME_FORMAT:string
# @config TIME_COMPACT:bool
# =============================================================================
# Time Module - Shows current date and time
# =============================================================================
# Configuration options:
#   TIME_DATE_ICON   - Icon for date (default: 📅)
#   TIME_CLOCK_ICON  - Icon for time (default: 🕐)
#   TIME_SHOW_DATE   - Show date (default: true)
#   TIME_SHOW_TIME   - Show time (default: true)
#   TIME_DATE_FORMAT - Date format using strftime (default: %m/%d)
#   TIME_TIME_FORMAT - Time format using strftime (default: %I:%M %p)
#   TIME_COMPACT     - Compact mode with single icon (default: false)
# =============================================================================

_time_read() {
    local value
    if value=$(date "+$1" 2>/dev/null) && [[ "$value" == *[![:space:]]* ]]; then
        printf '%s' "$value"
    else
        printf '%s' --
    fi
}

# One field of a joined reading, as $( ) of its own call gave it.
_time_field_reply() {
    REPLY=$1
    while [[ "$REPLY" == *$'\n' ]]; do REPLY=${REPLY%$'\n'}; done
    [[ "$REPLY" == *[![:space:]]* ]] || REPLY=--
}

# Set the caller's date_value and time_value from one date call, both formats
# joined by a unit separator. When that could read differently from two calls (a
# format that ends inside a conversion would take the separator into it), or it
# fails, each field is read on its own.
_time_read_pair() {
    local separator=$'\037' percents='%%' unfinished='%[-_#^0-9EO:+.]*$' joined
    local rest=${1//"$percents"/}
    if [[ "$1$2" != *"$separator"* && ! "$rest" =~ $unfinished ]] &&
        joined=$(date "+$1$separator$2" 2>/dev/null) && [[ "$joined" == *"$separator"* ]]; then
        _time_field_reply "${joined%%"$separator"*}"; date_value=$REPLY
        _time_field_reply "${joined#*"$separator"}"; time_value=$REPLY
        return 0
    fi
    date_value=$(_time_read "$1")
    time_value=$(_time_read "$2")
}

# The icon and the space after it, or nothing for a theme without icons.
_time_icon_reply() {
    REPLY=
    [ -n "$1" ] || return 0
    get_icon_reply "$@"
    echo_reply
    REPLY="$REPLY "
}

module_time() {
    local date_icon clock_icon
    _time_icon_reply "${TIME_DATE_ICON:-${_THEME_NO_ICON-📅}}" "DATE:"
    date_icon=$REPLY
    _time_icon_reply "${TIME_CLOCK_ICON:-${_THEME_NO_ICON-🕐}}" "TIME:"
    clock_icon=$REPLY
    local show_date="${TIME_SHOW_DATE:-true}"
    local show_time="${TIME_SHOW_TIME:-true}"
    local date_fmt="${TIME_DATE_FORMAT:-%m/%d}"
    local time_fmt="${TIME_TIME_FORMAT:-%I:%M %p}"
    local compact="${TIME_COMPACT:-false}"

    local result=""

    # Compact mode: single combined output
    if [ "$compact" = "true" ] || is_compact; then
        if [ "$show_date" = "true" ] && [ "$show_time" = "true" ]; then
            result="$clock_icon$(_time_read "$date_fmt $time_fmt")"
        elif [ "$show_date" = "true" ]; then
            result="$date_icon$(_time_read "$date_fmt")"
        elif [ "$show_time" = "true" ]; then
            result="$clock_icon$(_time_read "$time_fmt")"
        fi
    else
        # Normal mode: separate date and time
        local date_value time_value
        if [ "$show_date" = "true" ] && [ "$show_time" = "true" ]; then
            _time_read_pair "$date_fmt" "$time_fmt"
            result="$date_icon$date_value $clock_icon$time_value"
        elif [ "$show_date" = "true" ]; then
            result="$date_icon$(_time_read "$date_fmt")"
        elif [ "$show_time" = "true" ]; then
            result="$clock_icon$(_time_read "$time_fmt")"
        fi
    fi

    # Without an icon, a bare "--" would not say what is missing.
    if [ -z "$date_icon$clock_icon" ]; then
        case "$result" in --*) result="time $result" ;; esac
    fi
    echo "$result"
}
