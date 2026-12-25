# shellcheck shell=bash
# @cortado-module project
# @default true
# @args dir
# @ttl 0
# @timeout-ms 0
# @platforms darwin,linux
# @menu core 7
# @description Project type
# @config PROJECT_STYLE:string
# @config PROJECT_DEV_ICON:string
# @config PROJECT_BUILD_ICON:string
# @config PROJECT_ICON_ASTRO:string
# @config PROJECT_ICON_BUN:string
# @config PROJECT_ICON_DENO:string
# @config PROJECT_ICON_ELIXIR:string
# @config PROJECT_ICON_GO:string
# @config PROJECT_ICON_JAVA:string
# @config PROJECT_ICON_KOTLIN:string
# @config PROJECT_ICON_NEXTJS:string
# @config PROJECT_ICON_NODE:string
# @config PROJECT_ICON_NUXT:string
# @config PROJECT_ICON_PHP:string
# @config PROJECT_ICON_PYTHON:string
# @config PROJECT_ICON_REMIX:string
# @config PROJECT_ICON_RUBY:string
# @config PROJECT_ICON_RUST:string
# @config PROJECT_ICON_SVELTE:string
# @config PROJECT_ICON_SWIFT:string
# @config PROJECT_ICON_VITE:string
# =============================================================================
# Project Module - Detects project type and dev server status
# =============================================================================
# Configuration options:
#   PROJECT_STYLE           - "icon", "text", "both" (default: both)
#   PROJECT_SHOW_DEV_SERVER - Show dev server indicator (default: true)
#   PROJECT_SHOW_BUILD      - Show build indicator (default: true)
#   PROJECT_DEV_ICON        - Dev server icon (default: 🚀; (dev) with USE_ICONS=false)
#   PROJECT_BUILD_ICON      - Build icon (default: 🔨; (build) with USE_ICONS=false)
#   PROJECT_ICON_*          - Custom icons for each project type
# =============================================================================

# Get project icon (allows custom overrides). A theme may have one icon for
# every type, or none.
_project_icon_reply() {
    local project_type="$1"
    local default_icon="${_THEME_PROJECT_ICON-$2}"

    case "$project_type" in
        nuxt)    REPLY="${PROJECT_ICON_NUXT:-$default_icon}" ;;
        nextjs)  REPLY="${PROJECT_ICON_NEXTJS:-$default_icon}" ;;
        vite)    REPLY="${PROJECT_ICON_VITE:-$default_icon}" ;;
        svelte)  REPLY="${PROJECT_ICON_SVELTE:-$default_icon}" ;;
        astro)   REPLY="${PROJECT_ICON_ASTRO:-$default_icon}" ;;
        remix)   REPLY="${PROJECT_ICON_REMIX:-$default_icon}" ;;
        node)    REPLY="${PROJECT_ICON_NODE:-$default_icon}" ;;
        rust)    REPLY="${PROJECT_ICON_RUST:-$default_icon}" ;;
        go)      REPLY="${PROJECT_ICON_GO:-$default_icon}" ;;
        python)  REPLY="${PROJECT_ICON_PYTHON:-$default_icon}" ;;
        ruby)    REPLY="${PROJECT_ICON_RUBY:-$default_icon}" ;;
        php)     REPLY="${PROJECT_ICON_PHP:-$default_icon}" ;;
        swift)   REPLY="${PROJECT_ICON_SWIFT:-$default_icon}" ;;
        kotlin)  REPLY="${PROJECT_ICON_KOTLIN:-$default_icon}" ;;
        java)    REPLY="${PROJECT_ICON_JAVA:-$default_icon}" ;;
        elixir)  REPLY="${PROJECT_ICON_ELIXIR:-$default_icon}" ;;
        deno)    REPLY="${PROJECT_ICON_DENO:-$default_icon}" ;;
        bun)     REPLY="${PROJECT_ICON_BUN:-$default_icon}" ;;
        *)       REPLY="$default_icon" ;;
    esac
}

_get_project_icon() {
    _project_icon_reply "$@"
    echo "$REPLY"
}

# Format project output based on style
_format_project_reply() {
    local icon="$1"
    local name="$2"
    local style="${PROJECT_STYLE:-both}"

    # In ASCII mode, or under a theme without an icon here, the name stands alone.
    if [ "${USE_ICONS:-true}" != "true" ] || [ -z "$icon${_THEME_PROJECT_ICON-default}" ]; then
        REPLY=$name
        return
    fi

    case "$style" in
        icon)
            REPLY=$icon
            ;;
        text)
            REPLY=$name
            ;;
        *)  # both (default)
            REPLY="$icon $name"
            ;;
    esac
}

_format_project() {
    _format_project_reply "$@"
    echo "$REPLY"
}

# Set REPLY to the section for a project type, its default icon and its name.
_project_reply() {
    _project_icon_reply "$1" "$2"; echo_reply
    _format_project_reply "$REPLY" "$3"; echo_reply
}

# Whether one of these paths is there, as `ls` found it: a directory only if it
# can be listed, and a link even if it leads nowhere.
_project_has_entry() {
    local path
    for path; do
        if [ -d "$path" ]; then
            [ ! -r "$path" ] || return 0
        elif [ -e "$path" ] || [ -L "$path" ]; then
            return 0
        fi
    done
    return 1
}

module_project() {
    local current_dir="$1"
    [ -n "$current_dir" ] || return 0

    local result=""
    local show_dev="${PROJECT_SHOW_DEV_SERVER:-true}"
    local show_build="${PROJECT_SHOW_BUILD:-true}"
    local dev_icon build_icon
    ascii_glyph_reply "${PROJECT_DEV_ICON:-🚀}" "🚀" "(dev)"; dev_icon=$REPLY
    ascii_glyph_reply "${PROJECT_BUILD_ICON:-🔨}" "🔨" "(build)"; build_icon=$REPLY

    # Detect project type
    if [ -f "$current_dir/package.json" ]; then
        if [ -f "$current_dir/nuxt.config.ts" ] || [ -f "$current_dir/nuxt.config.js" ]; then
            _project_reply nuxt "⚡" "Nuxt"; result=$REPLY
        elif [ -f "$current_dir/next.config.js" ] || [ -f "$current_dir/next.config.ts" ] || [ -f "$current_dir/next.config.mjs" ]; then
            _project_reply nextjs "▲" "Next.js"; result=$REPLY
        elif [ -f "$current_dir/vite.config.ts" ] || [ -f "$current_dir/vite.config.js" ]; then
            _project_reply vite "⚡" "Vite"; result=$REPLY
        elif [ -f "$current_dir/svelte.config.js" ]; then
            _project_reply svelte "🔥" "Svelte"; result=$REPLY
        elif [ -f "$current_dir/astro.config.mjs" ]; then
            _project_reply astro "🚀" "Astro"; result=$REPLY
        elif [ -f "$current_dir/remix.config.js" ]; then
            _project_reply remix "💿" "Remix"; result=$REPLY
        else
            _project_reply node "📦" "Node.js"; result=$REPLY
        fi
    elif [ -f "$current_dir/Cargo.toml" ]; then
        _project_reply rust "🦀" "Rust"; result=$REPLY
    elif [ -f "$current_dir/go.mod" ]; then
        _project_reply go "🐹" "Go"; result=$REPLY
    elif [ -f "$current_dir/requirements.txt" ] || [ -f "$current_dir/pyproject.toml" ] || [ -f "$current_dir/setup.py" ]; then
        _project_reply python "🐍" "Python"; result=$REPLY
    elif [ -f "$current_dir/Gemfile" ]; then
        _project_reply ruby "💎" "Ruby"; result=$REPLY
    elif [ -f "$current_dir/composer.json" ]; then
        _project_reply php "🐘" "PHP"; result=$REPLY
    elif _project_has_entry "$current_dir"/*.xcodeproj "$current_dir"/*.xcworkspace || [ -f "$current_dir/Package.swift" ]; then
        _project_reply swift "🍎" "Swift"; result=$REPLY
    elif [ -f "$current_dir/build.gradle" ] || [ -f "$current_dir/build.gradle.kts" ]; then
        if grep -q "kotlin" "$current_dir/build.gradle" 2>/dev/null || grep -q "kotlin" "$current_dir/build.gradle.kts" 2>/dev/null; then
            _project_reply kotlin "🟣" "Kotlin"; result=$REPLY
        elif [ -d "$current_dir/app/src/main/kotlin" ]; then
            _project_reply kotlin "🟣" "Kotlin"; result=$REPLY
        else
            _project_reply java "☕" "Java"; result=$REPLY
        fi
    elif [ -f "$current_dir/settings.gradle.kts" ]; then
        _project_reply kotlin "🟣" "Kotlin"; result=$REPLY
    elif [ -f "$current_dir/mix.exs" ]; then
        _project_reply elixir "💧" "Elixir"; result=$REPLY
    elif [ -f "$current_dir/deno.json" ] || [ -f "$current_dir/deno.jsonc" ]; then
        _project_reply deno "🦕" "Deno"; result=$REPLY
    elif [ -f "$current_dir/bun.lockb" ]; then
        _project_reply bun "🍞" "Bun"; result=$REPLY
    fi

    # Check for dev server / build process.
    # pgrep -f matches the full command line with ERE (macOS pgrep(1): "extended
    # regular expressions"). `|` is the alternation meta-character; a
    # backslash-pipe (`\|`) is a literal `|`, so the old escaped pattern never
    # matched and the indicator was silently invisible.
    if [ -n "$result" ]; then
        if [ "$show_dev" = "true" ] && pgrep -f "npm.*dev|yarn.*dev|pnpm.*dev|bun.*dev" >/dev/null 2>&1; then
            result="$result $dev_icon"
        elif [ "$show_build" = "true" ] && pgrep -f "npm.*build|yarn.*build|pnpm.*build" >/dev/null 2>&1; then
            result="$result $build_icon"
        fi
    fi

    echo "$result"
}
