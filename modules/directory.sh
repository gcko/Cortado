# shellcheck shell=bash
# @cortado-module directory
# @default true
# @args dir
# @ttl 0
# @timeout-ms 0
# @platforms darwin,linux
# @menu core 4
# @description Working directory
# @config DIRECTORY_ICON:string
# @config DIRECTORY_STYLE:string
# @config DIRECTORY_SHOW_FULL_PATH:bool
# @config DIRECTORY_MAX_LENGTH:int
# =============================================================================
# Directory Module - Shows current working directory
# =============================================================================
# Configuration options:
#   DIRECTORY_ICON          - Icon before directory name (default: 📁)
#   DIRECTORY_STYLE         - "icon", "text", "both" (default: icon)
#   DIRECTORY_SHOW_FULL_PATH - Show full path instead of basename (default: false)
#   DIRECTORY_MAX_LENGTH    - Max length before truncation (default: 20, 0=no limit)
# =============================================================================

# Set REPLY to the last part of a path, as $(basename) did: without trailing
# slashes, "/" for a path of slashes, and without trailing newlines.
_directory_name_reply() {
    local path="$1" LC_ALL=C
    while [[ "$path" == *?/ ]]; do path=${path%/}; done
    [ "$path" = / ] || path=${path##*/}
    while [[ "$path" == *$'\n' ]]; do path=${path%$'\n'}; done
    REPLY=$path
}

module_directory() {
    local current_dir="$1"
    # The icon and the space after it, or nothing for a theme without icons.
    local icon="${DIRECTORY_ICON:-${_THEME_NO_ICON-📁}}"
    if [ -n "$icon" ]; then
        get_icon_reply "$icon" "DIR:"; echo_reply
        icon="$REPLY "
    fi
    local style="${DIRECTORY_STYLE:-icon}"
    local show_full="${DIRECTORY_SHOW_FULL_PATH:-false}"
    local max_len="${DIRECTORY_MAX_LENGTH:-20}"

    # Get directory name
    local dir_name
    if [ "$show_full" = "true" ]; then
        dir_name="$current_dir"
    elif [ -n "$current_dir" ]; then
        _directory_name_reply "$current_dir"
        dir_name=$REPLY
    fi

    # Truncate if needed
    dir_name="${dir_name:-}"
    if [ -n "$dir_name" ]; then
        REPLY=
        truncate_string_reply "$dir_name" "$max_len"; echo_reply
        dir_name=$REPLY
    else
        dir_name="--"
        # Without an icon, a bare "--" would not say what is missing.
        [ "$style" = both ] || icon="${icon:-directory }"
    fi

    # Format output based on style
    case "$style" in
        text)
            echo "Dir: $dir_name"
            ;;
        both)
            echo "${icon}Dir: $dir_name"
            ;;
        *)  # icon (default)
            echo "$icon$dir_name"
            ;;
    esac
}
