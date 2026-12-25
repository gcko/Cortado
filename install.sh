#!/bin/bash

# =============================================================================
# Cortado Installer
# =============================================================================
# Installs Cortado - the modular statusline for Claude Code CLI
#
# Usage:
#   ./install.sh                Install with interactive module selection
#   ./install.sh --uninstall    Uninstall and restore previous statusline
#   ./install.sh --force        Install with all defaults (no prompts)
#   ./install.sh --defaults     Install with core modules enabled
#   ./install.sh --no-emoji     Disable emojis in installer and config
#   ./install.sh --no-color     Disable colors in installer output
#   ./install.sh --minimal      Quick install with minimal modules
#
# Installing also links ~/.local/bin/cortado to the installed runtime, and
# --uninstall removes a link to this install's cortado.sh and nothing else.
# =============================================================================

# Do NOT use set -e - we handle errors explicitly

# =============================================================================
# CONFIGURATION FLAGS (can be set via command line or interactively)
# =============================================================================
USE_EMOJI="true"
USE_COLOR="true"
INSTALL_MODE="interactive"
STATUS_STYLE="emoji"
PROGRESS_FILLED="█"
PROGRESS_EMPTY="░"
SEPARATOR_CHAR=" | "
COLOR_THEME="default"
DISPLAY_MODE="normal"
SKIP_UPDATE_CHECK="false"

# =============================================================================
# COLOR DEFINITIONS
# =============================================================================
setup_colors() {
    if [ "$USE_COLOR" = "true" ] && [ -t 1 ]; then
        RED='\033[0;31m'
        GREEN='\033[0;32m'
        YELLOW='\033[1;33m'
        BLUE='\033[0;34m'
        CYAN='\033[0;36m'
        MAGENTA='\033[0;35m'
        BOLD='\033[1m'
        DIM='\033[2m'
        NC='\033[0m'
    else
        RED=''
        GREEN=''
        YELLOW=''
        BLUE=''
        CYAN=''
        MAGENTA=''
        BOLD=''
        DIM=''
        NC=''
    fi
}

# =============================================================================
# PATHS
# =============================================================================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Without its libraries the installer cannot compare versions or list modules,
# so stop rather than report a result it never checked.
_installer_lib_missing() {
    printf 'Cortado installer: cannot load %s. Run install.sh from a complete Cortado checkout or release.\n' \
        "$1" >&2
}
# Exits when run, returns when sourced (return fails outside a sourced file).
# The -r test comes first because POSIX mode aborts on "." of a missing file.
# shellcheck source=lib/semver.sh disable=SC2317
{ [ -r "$SCRIPT_DIR/lib/semver.sh" ] && . "$SCRIPT_DIR/lib/semver.sh"; } || {
    _installer_lib_missing "$SCRIPT_DIR/lib/semver.sh"
    return 1 2>/dev/null || exit 1
}
# Exits when run, returns when sourced (return fails outside a sourced file).
# shellcheck source=lib/config-permissions.sh disable=SC2317
{ [ -r "$SCRIPT_DIR/lib/config-permissions.sh" ] && . "$SCRIPT_DIR/lib/config-permissions.sh"; } || {
    _installer_lib_missing "$SCRIPT_DIR/lib/config-permissions.sh"
    return 1 2>/dev/null || exit 1
}
# Exits when run, returns when sourced (return fails outside a sourced file).
# shellcheck source=lib/config-data.sh disable=SC2317
{ [ -r "$SCRIPT_DIR/lib/config-data.sh" ] && . "$SCRIPT_DIR/lib/config-data.sh"; } || {
    _installer_lib_missing "$SCRIPT_DIR/lib/config-data.sh"
    return 1 2>/dev/null || exit 1
}
# Exits when run, returns when sourced (return fails outside a sourced file).
# shellcheck source=lib/module-registry.sh disable=SC2317
{ [ -r "$SCRIPT_DIR/lib/module-registry.sh" ] && . "$SCRIPT_DIR/lib/module-registry.sh"; } || {
    _installer_lib_missing "$SCRIPT_DIR/lib/module-registry.sh"
    return 1 2>/dev/null || exit 1
}
# Exits when run, returns when sourced (return fails outside a sourced file).
# shellcheck source=lib/statusline-settings.sh disable=SC2317
{ [ -r "$SCRIPT_DIR/lib/statusline-settings.sh" ] && . "$SCRIPT_DIR/lib/statusline-settings.sh"; } || {
    _installer_lib_missing "$SCRIPT_DIR/lib/statusline-settings.sh"
    return 1 2>/dev/null || exit 1
}
# Exits when run, returns when sourced (return fails outside a sourced file).
# shellcheck source=lib/platform.sh disable=SC2317
{ [ -r "$SCRIPT_DIR/lib/platform.sh" ] && . "$SCRIPT_DIR/lib/platform.sh"; } || {
    _installer_lib_missing "$SCRIPT_DIR/lib/platform.sh"
    return 1 2>/dev/null || exit 1
}
# Exits when run, returns when sourced (return fails outside a sourced file).
# shellcheck source=lib/install-update.sh disable=SC2317
{ [ -r "$SCRIPT_DIR/lib/install-update.sh" ] && . "$SCRIPT_DIR/lib/install-update.sh"; } || {
    _installer_lib_missing "$SCRIPT_DIR/lib/install-update.sh"
    return 1 2>/dev/null || exit 1
}

CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
case "$CLAUDE_DIR" in
    /*) ;;
    *) CLAUDE_DIR="$PWD/$CLAUDE_DIR" ;;
esac
CORTADO_DIR="$CLAUDE_DIR/cortado"
SETTINGS_FILE="$CLAUDE_DIR/settings.json"
BACKUP_DIR="$CLAUDE_DIR/.cortado-backup"
BACKUP_MANIFEST="$BACKUP_DIR/manifest.json"

# Pre-rename paths. Cortado was forked from Barista (https://github.com/pstuart/Barista);
# these are only read during migration and are never deleted by this installer.
LEGACY_DIR="$CLAUDE_DIR/barista"
LEGACY_USER_CONFIG="$CLAUDE_DIR/barista.conf"

# =============================================================================
# MODULE DEFINITIONS
# =============================================================================
# The installer lists shipped modules. User modules stay in the config directory
# and can be managed with cortado config after installation.
init_installer_catalog() {
    local record
    discover_module_registry "$SCRIPT_DIR/modules" || return 1
    CORE_MODULES=()
    SYSTEM_MODULES=()
    DEV_MODULES=()
    EXTRA_MODULES=()
    ALL_MODULES=("${_CORTADO_MODULE_CATALOG[@]}")
    for record in "${ALL_MODULES[@]}"; do
        case "${record#*:*:}" in
            core:*) CORE_MODULES+=("$record") ;;
            system:*) SYSTEM_MODULES+=("$record") ;;
            dev:*) DEV_MODULES+=("$record") ;;
            extra:*) EXTRA_MODULES+=("$record") ;;
        esac
    done
}

# Selected modules (array of module names)
declare -a SELECTED_MODULES=()

# =============================================================================
# UTILITY FUNCTIONS
# =============================================================================

# Get emoji or text fallback
emoji() {
    if [ "$USE_EMOJI" = "true" ]; then
        echo "$1"
    else
        echo "$2"
    fi
}

# Print functions. Only the colours go through %b: the text is often a path, and
# a backslash in it must not be read as an escape.
print_info() {
    local icon=$(emoji "i" "i")
    printf '%b%s%b %s\n' "$BLUE" "$icon" "$NC" "$1"
}

print_success() {
    local icon=$(emoji "$(printf '\xE2\x9C\x93')" "+")
    printf '%b%s%b %s\n' "$GREEN" "$icon" "$NC" "$1"
}

print_warning() {
    local icon=$(emoji "!" "!")
    printf '%b%s%b %s\n' "$YELLOW" "$icon" "$NC" "$1"
}

print_error() {
    local icon=$(emoji "x" "x")
    printf '%b%s%b %s\n' "$RED" "$icon" "$NC" "$1"
}

print_header() {
    printf '%b%s%b\n' "$BOLD$CYAN" "$1" "$NC"
}

get_module_description() { printf '%s\n' "${1#*:*:*:}"; }

# Parse module definition string
get_module_name() { printf '%s\n' "${1%%:*}"; }
get_module_default() {
    local rest="${1#*:}"
    printf '%s\n' "${rest%%:*}"
}
get_module_category() {
    local rest="${1#*:*:}"
    printf '%s\n' "${rest%%:*}"
}

# Check if module is in selected array
is_module_selected() {
    local module="$1"
    for sel in "${SELECTED_MODULES[@]}"; do
        if [ "$sel" = "$module" ]; then
            return 0
        fi
    done
    return 1
}

# Add module to selection
select_module() {
    local module="$1"
    if ! is_module_selected "$module"; then
        SELECTED_MODULES+=("$module")
    fi
}

# Remove module from selection
deselect_module() {
    local module="$1"
    local new_array=()
    for sel in "${SELECTED_MODULES[@]}"; do
        if [ "$sel" != "$module" ]; then
            new_array+=("$sel")
        fi
    done
    SELECTED_MODULES=("${new_array[@]}")
}

# Toggle module selection
toggle_module() {
    local module="$1"
    if is_module_selected "$module"; then
        deselect_module "$module"
        return 1
    else
        select_module "$module"
        return 0
    fi
}

# =============================================================================
# BANNER
# =============================================================================
show_banner() {
    echo ""
    echo -e "${CYAN}"
    cat << 'EOF'
 CCCC  OOO  RRRR  TTTTT   A   DDDD   OOO
C     O   O R   R   T    A A  D   D O   O
C     O   O RRRR    T   AAAAA D   D O   O
C     O   O R  R    T   A   A D   D O   O
 CCCC  OOO  R   R   T   A   A DDDD   OOO
EOF
    echo -e "${NC}"
    local coffee=$(emoji "☕" "")
    local ver=$(get_local_version)
    echo -e "  ${DIM}Serving up fresh stats for Claude Code${NC} $coffee"
    echo -e "  ${DIM}Version: ${NC}${BOLD}v${ver}${NC}"
    echo ""
}

# =============================================================================
# INTERACTIVE CHECKBOX SELECTOR
# =============================================================================
# Uses arrow keys to navigate, space to toggle, enter to confirm

# Draw the checkbox menu
draw_checkbox_menu() {
    local title="$1"
    local description="$2"
    local current_idx="$3"
    shift 3
    local items=("$@")

    local count=${#items[@]}

    # Move cursor up to redraw (count + header lines)
    # Only do this if not first draw
    if [ "$MENU_DRAWN" = "true" ]; then
        printf "\033[%dA" $((count + 5))
    fi

    # Clear lines and draw header
    printf "\033[K"
    printf "${BOLD}${MAGENTA}=== %s ===${NC}\n" "$title"
    if [ -n "$description" ]; then
        printf "\033[K"
        printf "${DIM}%s${NC}\n" "$description"
    fi
    printf "\033[K\n"

    # Draw each item
    local i=0
    for item in "${items[@]}"; do
        printf "\033[K"  # Clear line

        local name=$(echo "$item" | cut -d'|' -f1)
        local desc=$(echo "$item" | cut -d'|' -f2)

        # Cursor indicator
        if [ "$i" -eq "$current_idx" ]; then
            printf "  ${CYAN}>${NC} "
        else
            printf "    "
        fi

        # Checkbox
        if is_module_selected "$name"; then
            printf "${GREEN}[x]${NC} "
        else
            printf "${DIM}[ ]${NC} "
        fi

        # Description (highlighted if current)
        if [ "$i" -eq "$current_idx" ]; then
            printf "${BOLD}%s${NC}\n" "$desc"
        else
            printf "%s\n" "$desc"
        fi

        i=$((i + 1))
    done

    # Instructions
    printf "\033[K\n"
    printf "\033[K"
    printf "${DIM}  ↑/↓ Navigate  ␣ Toggle  a All  n None  ⏎ Done${NC}\n"

    MENU_DRAWN="true"
}

# Interactive checkbox menu
# Returns selected items via SELECTED_MODULES array
interactive_checkbox() {
    local title="$1"
    local description="$2"
    shift 2
    local modules=("$@")

    local count=${#modules[@]}
    if [ "$count" -eq 0 ]; then
        return
    fi

    # Build items array with name|description format
    local items=()
    local module_names=()
    for mod_def in "${modules[@]}"; do
        local name=$(get_module_name "$mod_def")
        local desc=$(get_module_description "$mod_def")
        items+=("${name}|${desc}")
        module_names+=("$name")
    done

    local current_idx=0
    MENU_DRAWN="false"

    # Hide cursor
    printf "\033[?25l"

    # Initial draw
    echo ""
    draw_checkbox_menu "$title" "$description" "$current_idx" "${items[@]}"

    # Read input
    while true; do
        # Read single character
        IFS= read -rsn1 key

        # Handle escape sequences (arrow keys)
        if [[ "$key" == $'\e' ]]; then
            read -rsn2 escape_seq
            case "$escape_seq" in
                '[A'|'OA') # Up arrow
                    if [ "$current_idx" -gt 0 ]; then
                        current_idx=$((current_idx - 1))
                    else
                        current_idx=$((count - 1))  # Wrap to bottom
                    fi
                    ;;
                '[B'|'OB') # Down arrow
                    if [ "$current_idx" -lt $((count - 1)) ]; then
                        current_idx=$((current_idx + 1))
                    else
                        current_idx=0  # Wrap to top
                    fi
                    ;;
            esac
        elif [[ "$key" == " " ]]; then
            # Space - toggle current item
            local name="${module_names[$current_idx]}"
            toggle_module "$name"
        elif [ "$key" = "a" ] || [ "$key" = "A" ]; then
            # Select all
            for name in "${module_names[@]}"; do
                select_module "$name"
            done
        elif [ "$key" = "n" ] || [ "$key" = "N" ]; then
            # Deselect all
            for name in "${module_names[@]}"; do
                deselect_module "$name"
            done
        elif [ "$key" = "" ]; then
            # Enter - done with this category
            break
        elif [ "$key" = "q" ] || [ "$key" = "Q" ]; then
            # Quit selection
            break
        fi

        # Redraw
        draw_checkbox_menu "$title" "$description" "$current_idx" "${items[@]}"
    done

    # Show cursor
    printf "\033[?25h"
    echo ""
}

# Main interactive module selection
interactive_module_selection() {
    local pkg_icon=$(emoji "📦" "[PKG]")
    print_header "$pkg_icon Module Selection"
    echo ""
    echo "Select which modules to include in your statusline."
    echo "Use arrow keys to navigate, space to toggle, Enter when done."
    echo ""

    # Initialize with default selections
    for mod_def in "${ALL_MODULES[@]}"; do
        local name=$(get_module_name "$mod_def")
        local default=$(get_module_default "$mod_def")
        if [ "$default" = "true" ]; then
            select_module "$name"
        fi
    done

    # Show current selection summary
    printf "${DIM}Default selection: %d modules${NC}\n" "${#SELECTED_MODULES[@]}"

    # Core modules
    interactive_checkbox "Core Modules" "Claude Code specific modules" "${CORE_MODULES[@]}"

    # System modules
    interactive_checkbox "System Monitoring" "CPU, memory, disk, etc." "${SYSTEM_MODULES[@]}"

    # Dev tools
    interactive_checkbox "Development Tools" "Docker, Node.js, etc." "${DEV_MODULES[@]}"

    # Extra modules
    interactive_checkbox "Extra Modules" "Weather, timezones, etc." "${EXTRA_MODULES[@]}"

    # Final summary
    echo ""
    print_header "Selected Modules (${#SELECTED_MODULES[@]} total)"
    echo ""

    if [ ${#SELECTED_MODULES[@]} -eq 0 ]; then
        print_warning "No modules selected. Using core defaults."
        for mod_def in "${CORE_MODULES[@]}"; do
            select_module "$(get_module_name "$mod_def")"
        done
    fi

    # Display selection grouped by category
    for category in "core" "system" "dev" "extra"; do
        local cat_modules=()
        for mod_def in "${ALL_MODULES[@]}"; do
            local name=$(get_module_name "$mod_def")
            local cat=$(get_module_category "$mod_def")
            if [ "$cat" = "$category" ] && is_module_selected "$name"; then
                cat_modules+=("$name")
            fi
        done

        if [ ${#cat_modules[@]} -gt 0 ]; then
            local cat_label=""
            case "$category" in
                core) cat_label="Core" ;;
                system) cat_label="System" ;;
                dev) cat_label="Dev Tools" ;;
                extra) cat_label="Extra" ;;
            esac
            printf "  ${CYAN}%s:${NC} %s\n" "$cat_label" "${cat_modules[*]}"
        fi
    done
    echo ""
}

# =============================================================================
# MODULE ORDERING
# =============================================================================
interactive_module_ordering() {
    local count=${#SELECTED_MODULES[@]}
    if [ "$count" -le 1 ]; then
        return
    fi

    echo ""
    local ruler_icon=$(emoji "📐" "[ORD]")
    print_header "$ruler_icon Module Order"
    echo ""
    echo "Current order:"

    local i=1
    for module in "${SELECTED_MODULES[@]}"; do
        echo -e "  ${CYAN}$i)${NC} $module"
        i=$((i + 1))
    done
    echo ""

    read -rp "Would you like to reorder the modules? [y/N]: " reorder
    if [ "$reorder" != "y" ] && [ "$reorder" != "Y" ]; then
        return
    fi

    echo ""
    echo "Enter the new order as comma-separated numbers."
    echo "Example: 2,1,3,4 would put module 2 first, then 1, then 3, then 4"
    echo "Or enter 'reverse' to reverse the order"
    echo ""

    read -rp "New order: " order_input

    if [ -z "$order_input" ]; then
        print_info "Keeping current order"
        return
    fi

    # Handle reverse keyword
    if [ "$order_input" = "reverse" ]; then
        local reversed=()
        for ((i=${#SELECTED_MODULES[@]}-1; i>=0; i--)); do
            reversed+=("${SELECTED_MODULES[$i]}")
        done
        SELECTED_MODULES=("${reversed[@]}")
        print_success "Reversed module order"
        return
    fi

    # Parse order
    local order_nums=$(echo "$order_input" | tr ',' ' ')
    local new_order=()
    local valid=true
    local seen=()

    for num in $order_nums; do
        num=$(echo "$num" | tr -d ' ')
        if [ "$num" -ge 1 ] 2>/dev/null && [ "$num" -le "$count" ] 2>/dev/null; then
            # Check for duplicates
            for s in "${seen[@]}"; do
                if [ "$s" = "$num" ]; then
                    print_warning "Duplicate number: $num"
                    valid=false
                    break
                fi
            done
            if [ "$valid" = "true" ]; then
                seen+=("$num")
                local idx=$((num - 1))
                new_order+=("${SELECTED_MODULES[$idx]}")
            fi
        else
            print_warning "Invalid number: $num"
            valid=false
            break
        fi
    done

    if [ "$valid" = "true" ] && [ ${#new_order[@]} -eq $count ]; then
        SELECTED_MODULES=("${new_order[@]}")
        echo ""
        print_success "New order:"
        local j=1
        for module in "${SELECTED_MODULES[@]}"; do
            echo -e "  ${CYAN}$j)${NC} $module"
            j=$((j + 1))
        done
    else
        print_warning "Invalid order input. Keeping current order."
        print_info "Make sure to include all $count module numbers exactly once."
    fi
}

# =============================================================================
# DISPLAY PREFERENCES
# =============================================================================

# Interactive single-choice selector
# Usage: interactive_choice "title" "option1|desc1" "option2|desc2" ...
# Returns: selected index (0-based) in CHOICE_RESULT
interactive_choice() {
    local title="$1"
    shift
    local options=("$@")

    local count=${#options[@]}
    local current_idx=0
    local drawn="false"

    # Hide cursor
    printf "\033[?25l"

    echo ""

    while true; do
        # Move cursor up to redraw
        if [ "$drawn" = "true" ]; then
            printf "\033[%dA" $((count + 3))
        fi

        # Draw title
        printf "\033[K"
        printf "${BOLD}%s${NC}\n" "$title"
        printf "\033[K\n"

        # Draw options
        local i=0
        for opt in "${options[@]}"; do
            printf "\033[K"
            local label=$(echo "$opt" | cut -d'|' -f1)
            local desc=$(echo "$opt" | cut -d'|' -f2)

            if [ "$i" -eq "$current_idx" ]; then
                printf "  ${CYAN}>${NC} ${GREEN}◉${NC} ${BOLD}%s${NC}" "$label"
            else
                printf "    ${DIM}○${NC} %s" "$label"
            fi

            if [ -n "$desc" ]; then
                printf " ${DIM}- %s${NC}" "$desc"
            fi
            printf "\n"

            i=$((i + 1))
        done

        printf "\033[K"
        printf "${DIM}  ↑/↓ Navigate  ⏎ Select${NC}\n"

        drawn="true"

        # Read input
        IFS= read -rsn1 key

        if [[ "$key" == $'\e' ]]; then
            read -rsn2 escape_seq
            case "$escape_seq" in
                '[A'|'OA') # Up
                    if [ "$current_idx" -gt 0 ]; then
                        current_idx=$((current_idx - 1))
                    else
                        current_idx=$((count - 1))
                    fi
                    ;;
                '[B'|'OB') # Down
                    if [ "$current_idx" -lt $((count - 1)) ]; then
                        current_idx=$((current_idx + 1))
                    else
                        current_idx=0
                    fi
                    ;;
            esac
        elif [[ "$key" == "" ]]; then
            # Enter - select
            break
        fi
    done

    # Show cursor
    printf "\033[?25h"
    echo ""

    CHOICE_RESULT=$current_idx
}

interactive_display_preferences() {
    echo ""
    local style_icon=$(emoji "🎨" "[STY]")
    print_header "$style_icon Display Preferences"

    # Icon style
    interactive_choice "Icon Style:" \
        "Emoji icons|📁 myproject | 📊 ████░░ 75% | 🌿 main" \
        "ASCII/Text|DIR: myproject | CTX: #### 75% | GIT: main"

    case "$CHOICE_RESULT" in
        1)
            USE_EMOJI="false"
            print_success "Using ASCII/Text mode"
            ;;
        *)
            USE_EMOJI="true"
            print_success "Using Emoji icons"
            ;;
    esac

    # Status indicator style
    if [ "$USE_EMOJI" = "true" ]; then
        interactive_choice "Status Indicators:" \
            "🟢🟡🔴 Emoji circles" \
            "●●● Colored dots" \
            "[OK][WARN][CRIT] ASCII text"

        case "$CHOICE_RESULT" in
            1) STATUS_STYLE="dots" ;;
            2) STATUS_STYLE="ascii" ;;
            *) STATUS_STYLE="emoji" ;;
        esac
    else
        interactive_choice "Status Indicators:" \
            "[OK][WARN][CRIT] ASCII text" \
            "●●● Dots"

        case "$CHOICE_RESULT" in
            1) STATUS_STYLE="dots" ;;
            *) STATUS_STYLE="ascii" ;;
        esac
    fi
    print_success "Status style: $STATUS_STYLE"

    # Progress bar style
    if [ "$USE_EMOJI" = "true" ]; then
        interactive_choice "Progress Bar Style:" \
            "████░░░░ Blocks" \
            "▓▓▓▓░░░░ Shaded" \
            "●●●●○○○○ Circles" \
            "####---- ASCII"

        case "$CHOICE_RESULT" in
            1) PROGRESS_FILLED="▓"; PROGRESS_EMPTY="░" ;;
            2) PROGRESS_FILLED="●"; PROGRESS_EMPTY="○" ;;
            3) PROGRESS_FILLED="#"; PROGRESS_EMPTY="-" ;;
            *) PROGRESS_FILLED="█"; PROGRESS_EMPTY="░" ;;
        esac
    else
        interactive_choice "Progress Bar Style:" \
            "####---- Hash" \
            "====---- Equals" \
            "****.... Stars"

        case "$CHOICE_RESULT" in
            1) PROGRESS_FILLED="="; PROGRESS_EMPTY="-" ;;
            2) PROGRESS_FILLED="*"; PROGRESS_EMPTY="." ;;
            *) PROGRESS_FILLED="#"; PROGRESS_EMPTY="-" ;;
        esac
    fi
    print_success "Progress bar: ${PROGRESS_FILLED}${PROGRESS_FILLED}${PROGRESS_FILLED}${PROGRESS_EMPTY}${PROGRESS_EMPTY}"

    # Separator style
    if [ "$USE_EMOJI" = "true" ]; then
        interactive_choice "Separator Style:" \
            " | Pipe (default)" \
            " ║ Double pipe" \
            " › Arrow" \
            " • Bullet"

        case "$CHOICE_RESULT" in
            1) SEPARATOR_CHAR=" ║ " ;;
            2) SEPARATOR_CHAR=" › " ;;
            3) SEPARATOR_CHAR=" • " ;;
            *) SEPARATOR_CHAR=" | " ;;
        esac
    else
        interactive_choice "Separator Style:" \
            " | Pipe (default)" \
            " : Colon" \
            " - Dash" \
            " / Slash"

        case "$CHOICE_RESULT" in
            1) SEPARATOR_CHAR=" : " ;;
            2) SEPARATOR_CHAR=" - " ;;
            3) SEPARATOR_CHAR=" / " ;;
            *) SEPARATOR_CHAR=" | " ;;
        esac
    fi
    print_success "Separator: '$SEPARATOR_CHAR'"

    # Color theme
    interactive_choice "Color Theme:" \
        "Default|Standard emoji (🟢🟡🔴)" \
        "Monochrome|ASCII labels and indicators ([OK] [WARN])"

    case "$CHOICE_RESULT" in
        1) COLOR_THEME="monochrome" ;;
        *) COLOR_THEME="default" ;;
    esac
    print_success "Color theme: $COLOR_THEME"

    # Display mode
    interactive_choice "Display Density:" \
        "Normal|Full information" \
        "Compact|Abbreviated output" \
        "Verbose|Extra details"

    case "$CHOICE_RESULT" in
        1) DISPLAY_MODE="compact" ;;
        2) DISPLAY_MODE="verbose" ;;
        *) DISPLAY_MODE="normal" ;;
    esac
    print_success "Display mode: $DISPLAY_MODE"

    # Show preview
    echo ""
    print_header "$(emoji '👁️ ' '[PRV]') Preview"
    show_statusline_preview
}

# Generate a live preview of the statusline
render_install_preview() (
    local sandbox payload
    sandbox=$(mktemp -d) || return 1
    trap 'rm -rf "$sandbox"' EXIT
    umask 077
    mkdir "$sandbox/myproject" "$sandbox/cortado-cache" || return 1
    generate_config "$sandbox/cortado.conf" || return 1
    payload=$(statusline_test_payload "$sandbox/myproject") || return 1
    # Previews have no credentials. Keep opt-in network probes offline as well.
    # shellcheck disable=SC2329 # The renderer calls the exported function.
    curl() { return 7; }
    export -f curl
    CLAUDE_CONFIG_DIR="$sandbox" CACHE_DIR="$sandbox/cortado-cache" \
        /bin/bash "$SCRIPT_DIR/cortado.sh" <<< "$payload"
)

show_statusline_preview() {
    local preview
    if ! preview=$(render_install_preview); then
        preview="Preview unavailable"
    fi
    printf '\n  %b%s%b\n\n' "$DIM" "$preview" "$NC"
}

# =============================================================================
# CONFIGURATION GENERATION
# =============================================================================
generate_config() (
    local config_file="$1"
    umask 077
    # umask covers a new file; chmod covers one that already existed.
    : >> "$config_file" || return 1
    chmod 600 "$config_file" || return 1

    cat > "$config_file" << 'HEADER' || return 1
# =============================================================================
# Cortado Configuration
# =============================================================================
# Generated by install.sh
# Enable/disable modules by setting to "true" or "false"
# For full configuration options, see cortado.conf in the repo
# =============================================================================

HEADER

    # Write global settings based on installer selections
    echo "# Global Settings" >> "$config_file" || return 1
    if [ "$USE_EMOJI" = "false" ]; then
        echo 'USE_ICONS="false"' >> "$config_file" || return 1
    else
        echo 'USE_ICONS="true"' >> "$config_file" || return 1
    fi

    # Display mode
    echo "DISPLAY_MODE=\"${DISPLAY_MODE:-normal}\"" >> "$config_file" || return 1

    # Status style
    echo "STATUS_STYLE=\"${STATUS_STYLE:-emoji}\"" >> "$config_file" || return 1

    # Progress bar characters
    echo "PROGRESS_BAR_FILLED=\"${PROGRESS_FILLED:-█}\"" >> "$config_file" || return 1
    echo "PROGRESS_BAR_EMPTY=\"${PROGRESS_EMPTY:-░}\"" >> "$config_file" || return 1

    # Separator
    echo "SEPARATOR=\"${SEPARATOR_CHAR:- | }\"" >> "$config_file" || return 1

    # Color theme
    echo "COLOR_THEME=\"${COLOR_THEME:-default}\"" >> "$config_file" || return 1
    echo "" >> "$config_file" || return 1

    # Write module enable/disable settings
    echo "# Module Settings" >> "$config_file" || return 1
    for mod_def in "${ALL_MODULES[@]}"; do
        local name=$(get_module_name "$mod_def")
        local var_name="MODULE_$(echo "$name" | tr '[:lower:]-' '[:upper:]_')"
        local enabled="false"

        if is_module_selected "$name"; then
            enabled="true"
        fi

        echo "$var_name=\"$enabled\"" >> "$config_file" || return 1
    done

    # Write module order
    echo "" >> "$config_file" || return 1
    echo "# Module display order (comma-separated)" >> "$config_file" || return 1
    local order_str=""
    for module in "${SELECTED_MODULES[@]}"; do
        if [ -z "$order_str" ]; then
            order_str="$module"
        else
            order_str="$order_str,$module"
        fi
    done
    echo "MODULE_ORDER=\"$order_str\"" >> "$config_file" || return 1

    # Write footer with basic settings
    cat >> "$config_file" << 'FOOTER' || return 1

# =============================================================================
# Display Settings
# =============================================================================

PROGRESS_BAR_WIDTH=8

# =============================================================================
# Advanced Settings
# =============================================================================

# Default cache TTL (seconds) for cache_get() when the caller omits max_age.
# Built-in fallback is also 60 (modules/utils.sh). Only rate-limits and update
# call cache_get, and both pass their own seconds (RATE_CACHE_TTL,
# UPDATE_CHECK_INTERVAL), so no shipped module reads this today. Git uses
# GIT_CACHE_TTL. Weather (WEATHER_CACHE_TTL), network, CPU, load, brightness,
# processes, Docker and Node.js refresh in the background on their own TTLs.
# Digits only; when cache_get uses this value, anything else is a miss.
CACHE_MAX_AGE=60

# Cache files live under CLAUDE_CONFIG_DIR (default: ~/.claude/cortado-cache).
# Set CLAUDE_CONFIG_DIR before running Cortado to move them.

# Enable debug logging
DEBUG_MODE="false"

# =============================================================================
# Per-Directory Overrides
# =============================================================================
# Cortado supports per-directory configuration overrides.
# Create a .cortado.conf file in any project directory to override settings
# for that project only. This is useful for:
#   - Minimal statusline in large monorepos
#   - Different modules for different project types
#   - Disabling slow modules in certain directories
FOOTER
)

# =============================================================================
# VALIDATION
# =============================================================================
validate_config() {
    local config_file="$1" REPLY

    if [[ ! -e "$config_file" && ! -L "$config_file" ]]; then
        return 0
    fi
    check_trusted_config "$config_file" packaged || return 1

    # Read the config as data, as the statusline does; nothing in it runs.
    (
        # shellcheck disable=SC2329 # read_config_kv calls it by name.
        _validate_unread() {
            local REPLY
            config_printable "$3"
            echo "Warning: config line $1 is not read ($2): $REPLY"
        }
        read_config_kv "$REPLY" trusted_config_setting_allowed trusted_config_assign _validate_unread

        # Validate MODULE_ORDER contains valid modules
        if [ -n "$MODULE_ORDER" ]; then
            local order=$(echo "$MODULE_ORDER" | tr ',' ' ')
            for module in $order; do
                module=$(echo "$module" | tr -d ' ')
                local valid=false
                for mod_def in "${ALL_MODULES[@]}"; do
                    if [ "$(get_module_name "$mod_def")" = "$module" ]; then
                        valid=true
                        break
                    fi
                done
                if [ "$valid" = "false" ]; then
                    echo "Warning: Unknown module in MODULE_ORDER: $module"
                fi
            done
        fi

        # Validate threshold values are numeric (no eval — explicit lookups)
        local _thresh_name _thresh_val
        for _thresh_name in CONTEXT_WARNING_THRESHOLD CONTEXT_CRITICAL_THRESHOLD \
                   RATE_WARNING_THRESHOLD RATE_CRITICAL_THRESHOLD \
                   BATTERY_LOW_THRESHOLD BATTERY_CRITICAL_THRESHOLD; do
            case "$_thresh_name" in
                CONTEXT_WARNING_THRESHOLD)  _thresh_val="${CONTEXT_WARNING_THRESHOLD:-}" ;;
                CONTEXT_CRITICAL_THRESHOLD) _thresh_val="${CONTEXT_CRITICAL_THRESHOLD:-}" ;;
                RATE_WARNING_THRESHOLD)     _thresh_val="${RATE_WARNING_THRESHOLD:-}" ;;
                RATE_CRITICAL_THRESHOLD)    _thresh_val="${RATE_CRITICAL_THRESHOLD:-}" ;;
                BATTERY_LOW_THRESHOLD)      _thresh_val="${BATTERY_LOW_THRESHOLD:-}" ;;
                BATTERY_CRITICAL_THRESHOLD) _thresh_val="${BATTERY_CRITICAL_THRESHOLD:-}" ;;
            esac
            if [ -n "$_thresh_val" ] && ! echo "$_thresh_val" | grep -qE '^[0-9]+$'; then
                echo "Warning: $_thresh_name should be a number, got: $_thresh_val"
            fi
        done
    )

    return 0
}

# =============================================================================
# MIGRATION FROM BARISTA
# =============================================================================
# Copy the user's Barista override (barista.conf) to cortado.conf so their settings
# carry over. Never overwrites an existing cortado.conf and leaves the original in
# place. Verify the original before copying it with permissions intact.
# Prints the path it migrated, or nothing when there was nothing to do.
migrate_legacy_user_config() {
    local legacy="${1:-$LEGACY_USER_CONFIG}"
    local target="${2:-$CLAUDE_DIR/cortado.conf}"
    local REPLY
    [[ -e "$legacy" || -L "$legacy" ]] || return 0
    [[ -e "$target" || -L "$target" ]] && return 0
    check_trusted_config "$legacy" || return 1
    if ! copy_checked_legacy_config "$REPLY" "$target"; then
        print_warning "Using legacy config in place at $legacy" >&2
        return 0
    fi
    echo "$target"
}

# =============================================================================
# BACKUP/RESTORE
# =============================================================================
detect_existing_statusline() {
    local existing_command=""
    local existing_files=""

    if [ -f "$SETTINGS_FILE" ]; then
        existing_command=$(jq -r '.statusLine.command // empty' "$SETTINGS_FILE" 2>/dev/null)
    fi

    if [ -d "$CORTADO_DIR" ]; then
        existing_files="$CORTADO_DIR (modular)"
    fi
    if [ -f "$CLAUDE_DIR/cortado.sh" ]; then
        if [ -n "$existing_files" ]; then
            existing_files="$existing_files, $CLAUDE_DIR/cortado.sh (single file)"
        else
            existing_files="$CLAUDE_DIR/cortado.sh (single file)"
        fi
    fi

    if [ -n "$existing_command" ] || [ -n "$existing_files" ]; then
        echo "detected"
        echo "$existing_command"
        echo "$existing_files"
    else
        echo "none"
    fi
}

backup_existing_statusline() {
    local snapshot="$1"
    print_info "Backing up existing statusline configuration..."

    local timestamp=$(date +%Y%m%d_%H%M%S) manifest status=0
    manifest=$(statusline_backup_manifest "$SETTINGS_FILE" "$timestamp") || status=$?
    case "$status" in
        0) print_success "Backed up statusLine config from settings.json" ;;
        1) ;;
        *) return 1 ;;
    esac

    if [ -d "$CORTADO_DIR" ]; then
        local backup_modular="$snapshot/cortado"
        cp -r "$CORTADO_DIR" "$backup_modular" || return 1
        manifest=$(printf '%s\n' "$manifest" | jq --arg path "$backup_modular" --arg orig "$CORTADO_DIR" \
            '.files += [{"original": $orig, "backup": $path, "type": "directory"}]' 2>/dev/null) || return 1
        print_success "Backed up Cortado directory"
    fi

    if [ -f "$CLAUDE_DIR/cortado.sh" ]; then
        local backup_single="$snapshot/cortado.sh"
        cp "$CLAUDE_DIR/cortado.sh" "$backup_single" || return 1
        manifest=$(printf '%s\n' "$manifest" | jq --arg path "$backup_single" --arg orig "$CLAUDE_DIR/cortado.sh" \
            '.files += [{"original": $orig, "backup": $path, "type": "file"}]' 2>/dev/null) || return 1
        print_success "Backed up single-file cortado.sh"
    fi

    printf '%s\n' "$manifest" > "$snapshot/manifest.json"
}

# restore_from_backup <kind>: put back the files and the statusLine the backup
# holds, over a current statusLine of that kind (statusline_kind) that is not
# someone else's. Fails when the saved statusLine was not put back, so the
# caller keeps the backup.
restore_from_backup() {
    if [ ! -f "$BACKUP_MANIFEST" ]; then
        print_error "No backup manifest found at $BACKUP_MANIFEST"
        print_info "Cannot restore - no previous statusline was backed up"
        return 1
    fi

    local current_kind="$1" manifest
    print_info "Restoring previous statusline from backup..."
    echo ""

    manifest=$(cat "$BACKUP_MANIFEST") || {
        print_error "Could not read backup manifest"
        return 1
    }

    local timestamp=$(printf '%s\n' "$manifest" | jq -r '.timestamp // "unknown"')
    print_info "Restoring from backup created at: $timestamp"

    # Restore files
    printf '%s\n' "$manifest" | jq -c '.files[]' 2>/dev/null | while read -r file_info; do
        local original=$(printf '%s\n' "$file_info" | jq -r '.original')
        local backup=$(printf '%s\n' "$file_info" | jq -r '.backup')
        local type=$(printf '%s\n' "$file_info" | jq -r '.type')

        if [ -e "$backup" ]; then
            if [ "$type" = "directory" ]; then
                rm -rf "$original" 2>/dev/null
                cp -r "$backup" "$original" && print_success "Restored: $original"
            else
                rm -f "$original" 2>/dev/null
                cp "$backup" "$original" && print_success "Restored: $original"
            fi
        else
            print_warning "Backup not found: $backup"
        fi
    done

    restore_saved_statusline "$current_kind" "$(printf '%s\n' "$manifest" | jq '.settings_statusline')" || return 1

    echo ""
    print_success "Restore complete!"
    print_info "Restart Claude Code to apply changes"
}

# restore_saved_statusline <kind> <saved statusLine JSON>
# Put the saved statusLine back, or say why not and where it still is, and
# fail. A saved null means there was none before Cortado; nothing at all means
# the backup could not be read.
restore_saved_statusline() {
    if [ -z "$2" ]; then
        print_warning "Left statusLine in settings.json as it is: could not read the backup in $BACKUP_MANIFEST"
        return 1
    fi
    if [ "$2" = "null" ]; then
        remove_cortado_statusline "$1" "Removed statusLine from settings.json (none existed before)"
        return 0
    fi
    if [ "$1" != none ] && [ "$1" != cortado ]; then
        print_warning "Could not restore statusLine config: settings.json could not be read"
    elif [ ! -f "$SETTINGS_FILE" ]; then
        print_warning "Could not restore statusLine config: there is no settings.json"
    elif statusline_settings_restore "$CLAUDE_DIR" "$2" >/dev/null; then
        print_success "Restored statusLine config in settings.json"
        return 0
    else
        print_warning "Could not restore statusLine config"
    fi
    if statusline_saved_note "$BACKUP_MANIFEST" "$SETTINGS_FILE"; then
        print_info "$REPLY"
    fi
    return 1
}

# =============================================================================
# UNINSTALL
# =============================================================================
# remove_cortado_statusline <kind> <message>
# Remove statusLine from settings.json when it is Cortado's and nothing more,
# and print <message>. Leave any other and say so.
remove_cortado_statusline() {
    case "$1" in
        none) return 0 ;;
        cortado) ;;
        *)
            keep_statusline "$1"
            return 0
            ;;
    esac
    if statusline_settings_remove "$CLAUDE_DIR" >/dev/null; then
        print_success "$2"
    else
        print_warning "Could not remove statusLine from settings.json"
    fi
}

# keep_statusline <kind>: say why the current statusLine stays and where the
# earlier one is saved. Fails when the backup holds no earlier one.
keep_statusline() {
    statusline_keep_reason "$1"
    print_warning "Left statusLine in settings.json as it is: $REPLY"
    statusline_saved_note "$BACKUP_MANIFEST" "$SETTINGS_FILE" || return 1
    print_info "$REPLY"
}

# show_uninstall_options <kind>: the choices when there is a backup, saying
# what each does to a current statusLine of that kind.
show_uninstall_options() {
    local restore="Restore previous statusline from backup"
    local remove="Just remove current statusline (no restore)"
    case "$1" in
        other|mixed)
            statusline_keep_reason "$1"
            printf 'Your current statusline will be kept: %s.\n\n' "$REPLY"
            restore="Remove Cortado and keep your current statusline (nothing is restored over it)"
            remove="Just remove Cortado and keep your current statusline (no restore)"
            ;;
    esac
    echo "Options:"
    echo "  1) $restore"
    echo "  2) $remove"
    echo "  3) Cancel"
    echo ""
}

# Option 1 beside a statusLine that stays (<kind>). The backed-up files are an
# older Cortado, or this one after a reinstall, and nothing would run them, so
# they are not put back. The backup may go only when it holds no earlier line.
uninstall_beside_statusline() {
    local kept=true
    keep_statusline "$1" || kept=false
    if jq -e '.files | length > 0' "$BACKUP_MANIFEST" >/dev/null 2>&1; then
        print_info "The backed-up Cortado files were not put back. They are in $BACKUP_DIR"
    fi
    [ "$kept" = true ] || offer_backup_removal
}

offer_backup_removal() {
    local remove_backup
    echo ""
    read -rp "Remove backup files? [y/N]: " remove_backup
    if [ "$remove_backup" = "y" ] || [ "$remove_backup" = "Y" ]; then
        rm -rf "$BACKUP_DIR" && print_success "Removed backup directory"
    fi
}

do_uninstall() {
    show_banner
    print_header "Uninstalling Cortado..."
    echo ""

    # What happens to the current statusLine is decided here, once, before the
    # cortado command it may name is removed.
    local kind
    statusline_kind "$SETTINGS_FILE"
    kind="$REPLY"

    if [ -f "$BACKUP_MANIFEST" ]; then
        echo -e "${YELLOW}A backup of your previous statusline was found.${NC}"
        echo ""
        show_uninstall_options "$kind"
        read -rp "Choose an option [1-3]: " choice
        # The line may have changed during the wait. That can only turn the
        # decision into keeping it: a line the menu said stays, stays.
        case "$kind" in
            other|mixed) ;;
            *) statusline_kind "$SETTINGS_FILE"; kind="$REPLY" ;;
        esac

        case $choice in
            1)
                remove_cortado_command
                [ -d "$CORTADO_DIR" ] && rm -rf "$CORTADO_DIR" && print_success "Removed Cortado directory"
                [ -f "$CLAUDE_DIR/cortado.sh" ] && rm "$CLAUDE_DIR/cortado.sh" && print_success "Removed cortado.sh"

                case "$kind" in
                    other|mixed) uninstall_beside_statusline "$kind" ;;
                    # A backup that still holds a statusLine not put back is kept.
                    *) if restore_from_backup "$kind"; then offer_backup_removal; fi ;;
                esac
                ;;
            2)
                remove_cortado_command
                [ -d "$CORTADO_DIR" ] && rm -rf "$CORTADO_DIR" && print_success "Removed Cortado directory"
                [ -f "$CLAUDE_DIR/cortado.sh" ] && rm "$CLAUDE_DIR/cortado.sh" && print_success "Removed cortado.sh"

                remove_cortado_statusline "$kind" "Removed statusLine from settings.json"
                ;;
            *)
                print_info "Uninstall cancelled"
                exit 0
                ;;
        esac
    else
        remove_cortado_command
        [ -d "$CORTADO_DIR" ] && rm -rf "$CORTADO_DIR" && print_success "Removed Cortado directory"
        [ -f "$CLAUDE_DIR/cortado.sh" ] && rm "$CLAUDE_DIR/cortado.sh" && print_success "Removed cortado.sh"

        remove_cortado_statusline "$kind" "Removed statusLine from settings.json"
    fi

    echo ""
    print_success "Uninstall complete!"
    print_info "Restart Claude Code to apply changes"
}

# =============================================================================
# THE CORTADO COMMAND
# =============================================================================
# The installer links ~/.local/bin/cortado to the installed runtime. A cortado
# there is the installer's own only when it is a symbolic link whose text is
# exactly this config directory's runtime path. Anything else (a file, a
# directory, another tool's link, a link to another runtime or to the same one
# spelled another way) was not made here, and is never replaced or removed.

# Set REPLY to the runtime path the command links to: the same physical path
# the installer writes into settings.json.
_cortado_command_target() {
    local dir
    dir=$(CDPATH='' cd -- "$CLAUDE_DIR" 2>/dev/null && pwd -P) || return 1
    REPLY="${dir%/}/cortado/cortado.sh"
}

# _cortado_command_is_ours <path> <target>
_cortado_command_is_ours() {
    local text
    [ -L "$1" ] || return 1
    # Keep a trailing newline in the link text, so it is compared exactly.
    text=$(readlink -n "$1" && printf .) || return 1
    [ "${text%.}" = "$2" ]
}

# Link ~/.local/bin/cortado to runtime $1. Never fails the install: anything
# in the way is reported and left. Sets _CORTADO_COMMAND_ON_PATH=true when the
# command is in place and runs by name.
install_cortado_command() {
    local target="$1" bin cmd linked=false bash_rc
    _CORTADO_COMMAND_ON_PATH=false
    case "${HOME:-}" in
        /*) ;;
        *)
            print_warning "Could not create the cortado command: HOME is not an absolute path"
            return 0
            ;;
    esac
    bin="${HOME%/}/.local/bin"
    cmd="$bin/cortado"
    # A link to a directory is used as it is; never chmod an existing one.
    if [ ! -d "$bin" ]; then
        if [ -e "$bin" ] || [ -L "$bin" ]; then
            print_warning "Could not create the cortado command: $bin is not a directory"
            return 0
        fi
        if ! mkdir -p -- "$bin" 2>/dev/null; then
            print_warning "Could not create the cortado command: could not create $bin"
            return 0
        fi
    fi

    if _cortado_command_is_ours "$cmd" "$target"; then
        print_success "The cortado command is in place: $cmd"
    elif [ -e "$cmd" ] || [ -L "$cmd" ]; then
        print_warning "Left $cmd as it is: it was not made by this installer"
        return 0
    else
        # No -f, so ln never replaces what appeared since the check; -n, so a
        # link to a directory is not followed.
        ln -sn -- "$target" "$cmd" 2>/dev/null && linked=true
        if [ "$linked" = true ] && _cortado_command_is_ours "$cmd" "$target"; then
            print_success "Created the cortado command: $cmd"
        else
            # A directory that appeared in between got the new link inside it.
            if [ "$linked" = true ] && [ -d "$cmd" ] && [ ! -L "$cmd" ] &&
                _cortado_command_is_ours "$cmd/${target##*/}" "$target"; then
                rm -f -- "$cmd/${target##*/}"
            fi
            if [ -e "$cmd" ] || [ -L "$cmd" ]; then
                print_warning "Left $cmd as it is: it was not made by this installer"
            else
                print_warning "Could not create the cortado command at $cmd"
            fi
            return 0
        fi
    fi

    cortado_login_path
    if cortado_path_has_dir "$bin" "$REPLY"; then
        _CORTADO_COMMAND_ON_PATH=true
        return 0
    fi
    # macOS Terminal starts bash as a login shell, which reads ~/.bash_profile.
    # shellcheck disable=SC2088 # The file is named for the user, not opened here.
    case "${OSTYPE:-}" in
        darwin*) bash_rc='~/.bash_profile' ;;
        *) bash_rc='~/.bashrc' ;;
    esac
    print_warning "$bin is not on your PATH. To run cortado by name, add this line, then open a new terminal:"
    # shellcheck disable=SC2016 # The line is printed for the user's shell to expand.
    printf '    zsh:  add to ~/.zshrc:   %s\n' 'export PATH="$HOME/.local/bin:$PATH"'
    # shellcheck disable=SC2016
    printf '    bash: add to %s:  %s\n' "$bash_rc" 'export PATH="$HOME/.local/bin:$PATH"'
    if cortado_path_has_dir "$bin" "${PATH:-}"; then
        printf '    %s\n' "$CORTADO_LITERAL_PATH_NOTE"
    fi
}

# An update leaves the installed copy with the command a fresh install makes.
# Only the copy settings.json runs from this config directory gets one, and
# only when it is a directory whose cortado.sh runs: no install, another
# statusLine, or a copy that is a link (into Homebrew, or to a clone) gets none.
_update_cortado_command() {
    _managed_runtime_dest || return 0
    _is_homebrew_prefix "$REPLY" && return 0
    _cortado_command_target || return 0
    [ -f "$REPLY" ] && [ -x "$REPLY" ] || return 0
    install_cortado_command "$REPLY"
}

# Remove ~/.local/bin/cortado only when it is this installer's own link.
remove_cortado_command() {
    local cmd
    case "${HOME:-}" in
        /*) ;;
        *) return 0 ;;
    esac
    cmd="${HOME%/}/.local/bin/cortado"
    [ -e "$cmd" ] || [ -L "$cmd" ] || return 0
    # Without the config directory there is no runtime path to compare with,
    # so say that rather than claiming the link is someone else's.
    if ! _cortado_command_target; then
        print_warning "Left $cmd as it is: could not check it, because $CLAUDE_DIR is missing"
    elif _cortado_command_is_ours "$cmd" "$REPLY"; then
        if rm -f -- "$cmd"; then
            print_success "Removed the cortado command: $cmd"
        else
            print_warning "Could not remove the cortado command: $cmd"
        fi
    else
        print_warning "Left $cmd as it is: it was not made by this installer"
    fi
}

# Copy runtime files (script, install.sh, VERSION, modules, lib) into an install prefix.
# Testable without writing settings.json.
copy_runtime_files() {
    local src="${1:-$SCRIPT_DIR}"
    local dest="$2"

    [ -n "$dest" ] || return 1
    [ -f "$src/cortado.sh" ] || return 1
    [ -d "$src/modules" ] || return 1
    [ -f "$src/lib/config-permissions.sh" ] && [ -f "$src/lib/config-tui.sh" ] || return 1

    mkdir -p "$dest/modules" "$dest/lib" || return 1
    cp "$src/cortado.sh" "$dest/" || return 1
    chmod +x "$dest/cortado.sh" || return 1
    cp "$src/modules/"*.sh "$dest/modules/" || return 1
    cp "$src/lib/"*.sh "$dest/lib/" || return 1
    # The installer rides along, so `cortado update` and `cortado uninstall`
    # work from the installed copy without the clone.
    if [ -f "$src/install.sh" ]; then
        cp "$src/install.sh" "$dest/" || return 1
        chmod +x "$dest/install.sh" || return 1
    fi
    # VERSION goes last, so a partial copy never looks current.
    if [ -f "$src/VERSION" ]; then
        cp "$src/VERSION" "$dest/" || return 1
    fi
    return 0
}

statusline_test_payload() {
    # shellcheck disable=SC2016 # $dir is a jq variable.
    jq -nc --arg dir "$1" '{
        workspace: {current_dir: $dir},
        model: {display_name: "Test"},
        output_style: {name: "default"},
        context_window: {context_window_size: 200000, current_usage: {input_tokens: 1000}}
    }'
}

render_statusline_sample() (
    local script="$1" payload="$2" output errors
    errors=$(mktemp "${TMPDIR:-/tmp}/cortado-test.XXXXXX") || {
        print_error "Could not capture statusline test diagnostics" >&2
        return 1
    }
    trap 'rm -f "$errors"' EXIT

    if ! output=$(CLAUDE_CONFIG_DIR="$CLAUDE_DIR" "$script" <<< "$payload" 2>"$errors") ||
       grep -Eq 'declare: -A: invalid option|syntax error|command not found' "$errors"; then
        print_error "Statusline test FAILED - script errors detected:" >&2
        printf '  %s\n' "$output" >&2
        cat "$errors" >&2
        return 1
    fi
    printf '%s' "$output"
)

test_statusline_directory() (
    local script="$1" payload="$2" sample_dir="$3" probe_dir output directory
    local probe_settings=(
        MODULE_ORDER=directory MODULE_DIRECTORY=true DIRECTORY_STYLE=text
        DIRECTORY_SHOW_FULL_PATH=false DIRECTORY_MAX_LENGTH=0 LAYOUT_MODE=none
    )
    probe_dir=$(mktemp -d) || return 1
    trap 'rm -rf "$probe_dir"' EXIT
    umask 077

    # Check the sample before display preferences can hide or clip its directory.
    printf '%s\n' "${probe_settings[@]}" > "$probe_dir/cortado.conf" || return 1
    # Inherited settings take precedence over any project config in the sample directory.
    output=$(env "${probe_settings[@]}" CLAUDE_CONFIG_DIR="$probe_dir" CACHE_DIR="$probe_dir/cortado-cache" \
        "$script" <<< "$payload" 2>/dev/null) || return 1
    directory=$(basename -- "$sample_dir") || return 1
    [ -n "$directory" ] && [ "$output" = "Dir: $directory" ]
)

# Point settings.json at command $1 (lib/statusline-settings.sh does the work).
write_statusline_settings() {
    local message
    if ! message=$(statusline_settings_write "$CLAUDE_DIR" "$1"); then
        print_error "$message" >&2
        return 1
    fi
    print_success "$message settings.json"
}

# =============================================================================
# MAIN INSTALLATION
# =============================================================================
do_install() (
    local mode="$1"
    # Banner already shown in interactive mode during update check
    if [ "$mode" != "interactive" ]; then
        show_banner
    fi

    # Check requirements
    print_info "Checking requirements..."

    if ! command -v jq &> /dev/null; then
        print_error "jq is required but not installed."
        echo ""
        echo "Install jq:"
        echo "  macOS:  brew install jq"
        echo "  Ubuntu: sudo apt-get install jq"
        echo "  Fedora: sudo dnf install jq"
        echo ""
        exit 1
    fi
    print_success "jq is installed"

    if ! command -v bc &> /dev/null; then
        print_warning "bc is not installed (burn rate/TPM calculations may not work)"
    else
        print_success "bc is installed"
    fi

    if [ ! -f "$SCRIPT_DIR/cortado.sh" ]; then
        print_error "Source file not found: $SCRIPT_DIR/cortado.sh"
        exit 1
    fi
    print_success "Source files found"

    echo ""

    # Detect existing statusline
    local detection=$(detect_existing_statusline)
    local first_line=$(echo "$detection" | head -1)

    if [ "$first_line" = "detected" ]; then
        local warn_icon=$(emoji "⚠️ " "[!]")
        print_header "$warn_icon Existing Statusline Detected"
        echo ""

        local existing_command=$(echo "$detection" | sed -n '2p')
        local existing_files=$(echo "$detection" | tail -n +3)

        [ -n "$existing_command" ] && printf '  Current command: %b%s%b\n' "$CYAN" "$existing_command" "$NC"
        [ -n "$existing_files" ] && printf '  Existing files: %b%s%b\n' "$YELLOW" "$existing_files" "$NC"

        echo ""
        echo -e "${YELLOW}${BOLD}WARNING:${NC} Installing will overwrite your existing statusline."
        echo -e "Your current statusline will be ${GREEN}backed up${NC} and can be ${GREEN}restored${NC}."
        echo ""

        if [ "$mode" = "interactive" ]; then
            read -rp "Continue with installation? [y/N]: " confirm
            if [ "$confirm" != "y" ] && [ "$confirm" != "Y" ]; then
                print_info "Installation cancelled"
                exit 0
            fi
        fi
    fi

    # Module selection based on mode
    case "$mode" in
        interactive)
            interactive_module_selection
            interactive_module_ordering
            interactive_display_preferences
            ;;
        minimal)
            # Just directory, context, git, model
            SELECTED_MODULES=("directory" "context" "git" "model")
            ;;
        *)
            # Use defaults (core modules)
            for mod_def in "${CORE_MODULES[@]}"; do
                local name=$(get_module_name "$mod_def")
                local default=$(get_module_default "$mod_def")
                if [ "$default" = "true" ]; then
                    select_module "$name"
                fi
            done
            ;;
    esac

    # Show summary
    echo ""
    local summary_icon=$(emoji "📋" "[SUM]")
    print_header "$summary_icon Installation Summary"
    echo ""
    echo "Modules to install (${#SELECTED_MODULES[@]} total):"

    for module in "${SELECTED_MODULES[@]}"; do
        echo -e "  ${GREEN}+${NC} $module"
    done
    printf '\nPreview'
    show_statusline_preview

    # Show display settings
    echo -e "${DIM}Display settings:${NC}"
    if [ "$USE_EMOJI" = "true" ]; then
        echo -e "  ${DIM}Icons: Emoji${NC}"
    else
        echo -e "  ${DIM}Icons: ASCII/Text${NC}"
    fi
    echo -e "  ${DIM}Status: ${STATUS_STYLE}${NC}"
    echo -e "  ${DIM}Progress: ${PROGRESS_FILLED}${PROGRESS_FILLED}${PROGRESS_FILLED}${PROGRESS_EMPTY}${PROGRESS_EMPTY}${NC}"
    echo ""

    if [ "$mode" = "interactive" ]; then
        read -rp "Proceed with installation? [Y/n]: " final_confirm
        if [ "$final_confirm" = "n" ] || [ "$final_confirm" = "N" ]; then
            print_info "Installation cancelled"
            exit 0
        fi
    fi

    echo ""

    # Create directories
    (umask 077; mkdir -p "$CLAUDE_DIR") || {
        print_error "Could not create $CLAUDE_DIR"
        exit 1
    }

    if [[ -e "$CORTADO_DIR" || -L "$CORTADO_DIR" ]] && [ ! -d "$CORTADO_DIR" ]; then
        print_error "Expected a directory at $CORTADO_DIR" >&2
        exit 1
    fi

    local pending_backup="" runtime_stage="" runtime_promoted=false runtime_committed=false install_lock=""
    # Older ShellCheck (CI's Ubuntu) reports the trap-only body as unreachable (SC2317).
    # shellcheck disable=SC2317,SC2329 # Called by the EXIT trap in this subshell.
    cleanup_install() {
        if [ -n "$runtime_stage" ]; then
            if [ "$runtime_committed" = false ]; then
                if [ "$runtime_promoted" = true ]; then
                    if ! mv -- "$CORTADO_DIR" "$runtime_stage/"; then
                        print_error "Could not roll back the new runtime. The previous runtime is in $runtime_stage/previous." >&2
                        return 1
                    fi
                fi
                local saved="$runtime_stage/previous/cortado"
                if [[ -e "$saved" || -L "$saved" ]] && ! mv -- "$saved" "$CLAUDE_DIR/"; then
                    print_error "Could not restore $saved to $CLAUDE_DIR" >&2
                    return 1
                fi
            fi
            rm -rf -- "$runtime_stage"
        fi
        [ -z "$pending_backup" ] || rm -rf -- "$pending_backup"
    }
    # Roll back first, then release the update lock taken for the swap.
    trap 'cleanup_install; _update_unlock "$install_lock"' EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM

    if [ "$first_line" = "detected" ]; then
        local snapshot
        if ! mkdir -p "$BACKUP_DIR" || ! snapshot=$(mktemp -d "$BACKUP_DIR/snapshot.XXXXXX"); then
            print_error "Could not stage a statusline backup in $BACKUP_DIR" >&2
            exit 1
        fi
        pending_backup="$snapshot"
        if ! backup_existing_statusline "$pending_backup"; then
            print_error "Could not prepare a statusline backup in $BACKUP_DIR" >&2
            exit 1
        fi
        # Publish the first restore point before replacing any runtime files.
        # During a reinstall, keep the existing restore point until settings commit.
        if [ ! -f "$BACKUP_MANIFEST" ]; then
            if ! mv -f "$pending_backup/manifest.json" "$BACKUP_DIR/"; then
                print_error "Could not save backup manifest in $BACKUP_DIR" >&2
                exit 1
            fi
            pending_backup=""
        fi
    fi

    # Stage and test a complete replacement before moving any live files.
    print_info "Installing Cortado..."

    local stage staged_runtime
    if ! stage=$(mktemp -d "$CLAUDE_DIR/.cortado-install.XXXXXX"); then
        print_error "Could not stage Cortado runtime in $CLAUDE_DIR" >&2
        exit 1
    fi
    runtime_stage="$stage"
    staged_runtime="$runtime_stage/cortado"
    (umask 077; mkdir "$staged_runtime" "$runtime_stage/previous") || exit 1

    local installed_dir
    if ! installed_dir=$(CDPATH='' cd -- "$CLAUDE_DIR" && pwd -P); then
        print_error "Could not resolve the installed directory: $CORTADO_DIR" >&2
        exit 1
    fi
    installed_dir="${installed_dir%/}/cortado"

    if ! copy_runtime_files "$SCRIPT_DIR" "$staged_runtime"; then
        print_error "Could not copy Cortado runtime files (need cortado.sh, modules/, and lib/)"
        exit 1
    fi

    # Validate module files
    local module_count=$(ls -1 "$staged_runtime/modules/"*.sh 2>/dev/null | wc -l | tr -d ' ')
    if [ "$module_count" -eq 0 ]; then
        print_warning "No module files found - statusline may not work correctly"
    else
        print_success "Installed $module_count module files"
    fi

    local generated="$staged_runtime/cortado.conf"
    if ! generate_config "$generated" || [ ! -f "$generated" ] || [ -L "$generated" ]; then
        print_error "Could not generate Cortado config" >&2
        exit 1
    fi
    validate_config "$generated" || exit 1

    # Carry over the user's Barista settings before the test run below.
    local migrated
    if migrated=$(migrate_legacy_user_config) && [ -n "$migrated" ]; then
        print_success "Migrated $LEGACY_USER_CONFIG -> $migrated"
    fi

    # Test installation BEFORE applying to settings.json
    echo ""
    print_info "Testing statusline before applying..."

    local test_json quoted_path test_output
    if [ -z "$HOME" ]; then
        print_error "Could not prepare statusline test: HOME is empty. Settings not modified." >&2
        exit 1
    fi
    # Claude Code runs the command through a shell. Quote its absolute path.
    # shellcheck disable=SC2016 # $path is a jq variable.
    if ! test_json=$(statusline_test_payload "$HOME") ||
       ! quoted_path=$(jq -nr --arg path "$installed_dir/cortado.sh" '$path | @sh'); then
        print_error "Could not prepare statusline test. Settings not modified." >&2
        exit 1
    fi

    if ! test_output=$(render_statusline_sample "$staged_runtime/cortado.sh" "$test_json"); then
        print_error "Installation aborted. Settings not modified."
        print_info "Fix the errors above and try again."
        exit 1
    fi

    if ! test_statusline_directory "$staged_runtime/cortado.sh" "$test_json" "$HOME"; then
        print_error "Statusline test FAILED - sample directory missing or could not be checked" >&2
        print_error "Installation aborted. Settings not modified." >&2
        exit 1
    fi

    # Check for valid output
    if [ -z "$test_output" ] || [ ${#test_output} -lt 5 ]; then
        print_error "Statusline test FAILED - no output produced"
        echo ""
        print_error "Installation aborted. Settings not modified."
        # shellcheck disable=SC2016 # $payload is a jq variable.
        local quoted_payload=$(jq -nr --arg payload "$test_json" '$payload | @sh')
        # shellcheck disable=SC2016 # $path is a jq variable.
        local quoted_source=$(jq -nr --arg path "$SCRIPT_DIR/cortado.sh" '$path | @sh')
        printf '%b %s\n' "${BLUE}i${NC}" "Try running manually: printf '%s\\n' $quoted_payload | $quoted_source"
        exit 1
    fi

    print_success "Statusline test passed!"
    echo ""
    echo "Sample output:"
    echo "  $test_output"
    echo ""

    # Swap the runtime under the lock --update takes. It names this subshell,
    # which does the work; the installer only waits for it.
    _UPD_OWNER=$(exec sh -c 'echo "$PPID"')
    install_lock="${installed_dir%/*}/.cortado-update.lock"
    _update_lock "${installed_dir%/*}" || exit 1
    if [ -d "$CORTADO_DIR" ] && ! mv -- "$CORTADO_DIR" "$runtime_stage/previous/"; then
        print_error "Could not move the previous runtime at $CORTADO_DIR" >&2
        exit 1
    fi
    if ! mv -- "$staged_runtime" "$CLAUDE_DIR/"; then
        print_error "Could not install the staged runtime in $CLAUDE_DIR" >&2
        exit 1
    fi
    runtime_promoted=true
    print_success "Copied statusline files to $CORTADO_DIR"

    # Update settings.json only after successful test and promotion.
    print_info "Applying configuration to settings.json..."

    write_statusline_settings "$quoted_path" || exit 1
    runtime_committed=true
    if [ -f "$CLAUDE_DIR/cortado.sh" ]; then
        rm -- "$CLAUDE_DIR/cortado.sh" || print_warning "Could not remove the older $CLAUDE_DIR/cortado.sh"
    fi

    if [ -n "$pending_backup" ]; then
        if ! mv -f "$pending_backup/manifest.json" "$BACKUP_DIR/"; then
            print_warning "Could not replace the backup manifest. The new backup is in $pending_backup."
        fi
        pending_backup=""
    fi

    # The cortado command links to the runtime now in place.
    install_cortado_command "$installed_dir/cortado.sh"

    # Final message
    echo ""
    echo "================================================================"
    echo "                   Installation Complete!                       "
    echo "================================================================"
    echo ""
    print_success "Restart Claude Code to see your new statusline"
    echo ""
    echo "Configuration:"
    echo "  Edit:     $CORTADO_DIR/cortado.conf"
    if [ "$_CORTADO_COMMAND_ON_PATH" = true ]; then
        printf '  Or run:   %s\n' 'cortado config'
    else
        printf '  Or run:   %s config\n' "$quoted_path"
    fi
    echo "  Modules:  $CORTADO_DIR/modules/"
    echo ""
    echo "Per-directory overrides:"
    echo "  Create .cortado.conf in any project directory (.barista.conf is still read)"
    echo ""

    if [ -d "$LEGACY_DIR" ] || [ -f "$LEGACY_USER_CONFIG" ] || [ -d "$CLAUDE_DIR/barista-cache" ]; then
        echo "Old Barista files were left in place so --uninstall can restore them:"
        [ -d "$LEGACY_DIR" ] && echo "  $LEGACY_DIR"
        [ -f "$LEGACY_USER_CONFIG" ] && echo "  $LEGACY_USER_CONFIG"
        [ -d "$CLAUDE_DIR/barista-cache" ] && echo "  $CLAUDE_DIR/barista-cache"
        echo "  Remove them once you're happy with Cortado. A Homebrew install: brew uninstall barista"
        echo ""
    fi

    if [ -f "$BACKUP_MANIFEST" ]; then
        echo -e "${GREEN}Your previous statusline was backed up.${NC}"
        printf 'To restore it, run: %b%s --uninstall%b\n' "$CYAN" "$0" "$NC"
        echo ""
    fi
    exit 0
)

# =============================================================================
# HELP
# =============================================================================
show_help() {
    show_banner
    local ver=$(get_local_version)
    echo "Cortado v$ver"
    echo ""
    echo "Usage: $0 [OPTIONS]"
    echo ""
    echo -e "${BOLD}Installation Options:${NC}"
    echo "  (none)             Interactive install with multiselect module picker"
    echo "  --defaults         Install with core modules enabled (default order)"
    echo "  --minimal          Quick install with minimal modules"
    echo "  --force            Same as --defaults, no confirmation prompts"
    echo ""
    echo -e "${BOLD}Display Options:${NC}"
    echo "  --no-emoji         Disable emojis in installer and generated config"
    echo "  --no-color         Disable colors in installer output"
    echo ""
    echo -e "${BOLD}Update Options:${NC}"
    echo "  --check-update, --check  Check if a newer version is available"
    echo "  --update           Download and install the latest version"
    echo "  --skip-update-check  Skip automatic update check during install"
    echo "  --version, -v      Show current version"
    echo ""
    echo -e "${BOLD}Other Options:${NC}"
    echo "  --uninstall        Uninstall, remove the cortado command, optionally restore previous statusline"
    echo "  --help, -h         Show this help message"
    echo ""
    echo -e "${BOLD}Examples:${NC}"
    echo "  $0                      # Interactive installation"
    echo "  $0 --check-update       # Check for updates"
    echo "  $0 --no-emoji           # Install without emojis"
    echo "  $0 --minimal --no-emoji # Minimal install, no emojis"
    echo ""
    echo -e "${BOLD}Available Modules:${NC}"
    echo ""
    echo -e "${CYAN}Core (enabled by default):${NC}"
    for mod_def in "${CORE_MODULES[@]}"; do
        local name=$(get_module_name "$mod_def")
        local desc=$(get_module_description "$mod_def")
        echo "  $name - $desc"
    done
    echo ""
    echo -e "${CYAN}System Monitoring:${NC}"
    for mod_def in "${SYSTEM_MODULES[@]}"; do
        local name=$(get_module_name "$mod_def")
        local desc=$(get_module_description "$mod_def")
        echo "  $name - $desc"
    done
    echo ""
    echo -e "${CYAN}Development Tools:${NC}"
    for mod_def in "${DEV_MODULES[@]}"; do
        local name=$(get_module_name "$mod_def")
        local desc=$(get_module_description "$mod_def")
        echo "  $name - $desc"
    done
    echo ""
    echo -e "${CYAN}Extra:${NC}"
    for mod_def in "${EXTRA_MODULES[@]}"; do
        local name=$(get_module_name "$mod_def")
        local desc=$(get_module_description "$mod_def")
        echo "  $name - $desc"
    done
    echo ""
}

# =============================================================================
# ARGUMENT PARSING
# =============================================================================
parse_args() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --no-emoji)
                USE_EMOJI="false"
                shift
                ;;
            --no-color)
                USE_COLOR="false"
                shift
                ;;
            --uninstall)
                INSTALL_MODE="uninstall"
                shift
                ;;
            --force)
                INSTALL_MODE="force"
                shift
                ;;
            --defaults)
                INSTALL_MODE="defaults"
                shift
                ;;
            --minimal)
                INSTALL_MODE="minimal"
                shift
                ;;
            --update)
                INSTALL_MODE="update"
                shift
                ;;
            --check-update|--check)
                INSTALL_MODE="check-update"
                shift
                ;;
            --skip-update-check)
                SKIP_UPDATE_CHECK="true"
                shift
                ;;
            --version|-v)
                INSTALL_MODE="version"
                shift
                ;;
            --help|-h)
                INSTALL_MODE="help"
                shift
                ;;
            *)
                print_error "Unknown option: $1"
                echo "Run '$0 --help' for usage information"
                exit 1
                ;;
        esac
    done
}

# =============================================================================
# MAIN
# =============================================================================
# Installer-owned files are executable code. Add group and other write
# protection to the caller's umask, keeping any stricter bits it already has.
_restrict_umask() {
    local current
    current=$(umask) || return 1
    umask "$(printf '%04o' $(( 8#$current | 8#022 )))"
}

# An installer inside an installed copy (<X>/cortado/install.sh, as cortado
# update and uninstall run it) changes only that copy's config directory <X>.
_installer_refuse_other_config() {
    local owner config
    cortado_runtime_config_dir "$SCRIPT_DIR" || return 0
    owner="$REPLY"
    config=$(CDPATH='' cd -P -- "$CLAUDE_DIR" 2>/dev/null && pwd)
    [ "$config" != "$owner" ] || return 0
    print_error "This installer belongs to the Cortado copy installed in $owner, but the config directory is $CLAUDE_DIR. Nothing was changed. Run it with CLAUDE_CONFIG_DIR=$owner, or run cortado update or cortado uninstall." >&2
    exit 1
}

main() {
    _restrict_umask
    parse_args "$@"
    setup_colors

    case "$INSTALL_MODE" in
        update|check-update|uninstall) _installer_refuse_other_config ;;
    esac

    # Handle version display
    if [ "$INSTALL_MODE" = "version" ]; then
        local ver=$(get_local_version)
        echo "Cortado v$ver"
        exit 0
    fi

    # Handle explicit release checks and updates
    if [[ "$INSTALL_MODE" = "check-update" || "$INSTALL_MODE" = "update" ]]; then
        if ! command -v jq >/dev/null 2>&1; then
            print_error "jq is required to check for Cortado updates" >&2
            exit 1
        fi
        show_banner
        print_info "Checking for updates..."
        if check_for_updates; then
            if [ "$INSTALL_MODE" = "update" ]; then
                do_update "$@"
            else
                prompt_update "$@"
            fi
            exit $?
        elif [ "$?" -eq 2 ]; then
            print_warning "Could not determine the latest version"
            exit 1
        else
            local ver=$(get_local_version) current=false
            if [ "$INSTALL_MODE" = "update" ]; then
                if [ "$ver" = "${REMOTE_TAG#v}" ] && [ -f "$SCRIPT_DIR/VERSION" ] &&
                    ! _is_homebrew_prefix "$SCRIPT_DIR"; then
                    _refresh_managed_runtime "$REMOTE_TAG" || exit 1
                    current=true
                fi
                if [ "$_UPD_REFRESHED" != true ]; then
                    print_success "Already up to date ($ver)"
                fi
                # Every update restarts the release's installer, which lands
                # here, so this is where an update adds the cortado command,
                # even one an older installer performed.
                if [ "$current" = true ]; then
                    _update_cortado_command
                fi
            else
                print_success "You have the latest version ($ver)"
            fi
        fi
        exit 0
    fi

    # Check for updates before install (unless skipped)
    if [ "$SKIP_UPDATE_CHECK" != "true" ] && [ "$INSTALL_MODE" != "uninstall" ] && [ "$INSTALL_MODE" != "help" ]; then
        # In interactive mode, show banner first and ask user if they want to check
        if [ "$INSTALL_MODE" = "interactive" ]; then
            show_banner
            interactive_update_check "$@" || exit $?
        else
            # Non-interactive modes: silent check, only prompt if update available
            if check_for_updates; then
                setup_colors  # Ensure colors are set before prompt
                prompt_update "$@" || exit $?
            fi
        fi
    fi

    if [ "$INSTALL_MODE" != uninstall ] && ! init_installer_catalog; then
        print_error "Could not read module catalog" >&2
        return 1
    fi

    case "$INSTALL_MODE" in
        uninstall)
            do_uninstall
            ;;
        help)
            show_help
            ;;
        force|defaults)
            do_install "defaults"
            ;;
        minimal)
            do_install "minimal"
            ;;
        *)
            do_install "interactive"
            ;;
    esac
}

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
    main "$@"
fi
