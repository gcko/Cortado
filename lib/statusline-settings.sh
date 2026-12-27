# shellcheck shell=bash
# =============================================================================
# Claude Code's settings.json - the statusLine Cortado writes and its backup
# =============================================================================
# Shared by install.sh and cortado.sh (`cortado setup`, `update`, `uninstall`).
# The statusLine is {type: "command", command: <the @sh-quoted path>}, and the
# statusLine it replaces is kept in .cortado-backup/manifest.json, which
# `./install.sh --uninstall` (and `cortado uninstall`) restores.
# =============================================================================

# statusline_settings_target <dir>
# Find the file <dir>/settings.json names, following a chain of symbolic
# links, so a linked settings.json (dotfiles) stays a link and its target is
# written in place. 0: REPLY is that regular file. 1: there is none yet, and
# REPLY is the path to create. 2: refuse, with the reason in REPLY.
statusline_settings_target() {
    local path="$1/settings.json" target dir hops=0
    while [ -L "$path" ]; do
        hops=$((hops + 1))
        [ "$hops" -le 40 ] || break
        target=$(readlink "$path") || break
        case "$target" in
            /*) path="$target" ;;
            *)
                dir=$(CDPATH='' cd -P -- "${path%/*}/" 2>/dev/null && pwd) || break
                path="${dir%/}/$target"
                ;;
        esac
    done
    if [ -f "$path" ] && [ ! -L "$path" ]; then
        REPLY="$path"
        return 0
    fi
    if [ "$hops" -gt 0 ]; then
        REPLY="$1/settings.json is a symbolic link that does not lead to a regular file"
        return 2
    fi
    if [ -e "$path" ]; then
        REPLY="$1/settings.json is not a regular file"
        return 2
    fi
    REPLY="$path"
    return 1
}

# statusline_settings_edit <dir> <function> [args...]
# Rewrite <dir>/settings.json (or the file a link there leads to). <function>
# is called as <function> <staged file> <current file, or empty when there is
# none> [args...]; it writes and verifies the staged file, or prints why not
# and fails. The staged file sits beside the
# real one (owner-only) and replaces it with one rename, so a failure changes
# nothing. Prints "Created" or "Updated", or why it failed.
statusline_settings_edit() (
    local dir="$1" edit="$2" target current="" status=0 result="Created" staged_settings
    shift 2
    statusline_settings_target "$dir" || status=$?
    case "$status" in
        0) target="$REPLY"; result="Updated" ;;
        1) target="$REPLY" ;;
        *)
            printf 'Could not prepare settings.json: %s\n' "$REPLY"
            return 1
            ;;
    esac
    [ "$status" -ne 0 ] || current="$target"

    # Not local: when a signal ends this subshell, Bash 3.2 runs the EXIT trap
    # without the function's variables.
    stage_dir=$(mktemp -d "${target%/*}/.settings.XXXXXX") || {
        printf 'Could not stage settings.json in %s\n' "${target%/*}"
        return 1
    }
    trap 'rm -rf "$stage_dir"' EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    umask 077
    staged_settings="$stage_dir/${target##*/}"
    "$edit" "$staged_settings" "$current" "$@" || return 1
    # Use the parent as the destination so mv cannot move inside a directory.
    if ! mv -f "$staged_settings" "${target%/*}/"; then
        printf 'Could not replace settings.json in %s\n' "${target%/*}"
        return 1
    fi
    printf '%s\n' "$result"
)

# Editors for statusline_settings_edit. With no settings file, jq reads the
# empty object from stdin.
_statusline_set_command() {
    local input=()
    [ -z "$2" ] || input=("$2")
    # shellcheck disable=SC2016 # $command is a jq variable.
    if ! jq -s --arg command "$3" '
        if length == 1 and (.[0] | type == "object") then
            .[0] | .statusLine = {type: "command", command: $command}
        else
            error("expected one settings object")
        end
    ' "${input[@]}" <<< '{}' > "$1" 2>/dev/null; then
        printf '%s\n' "Could not prepare settings.json: expected one readable JSON object"
        return 1
    fi
    # shellcheck disable=SC2016
    if ! jq -es --arg command "$3" '
        length == 1 and (.[0].statusLine == {type: "command", command: $command})
    ' "$1" >/dev/null 2>&1; then
        printf '%s\n' "Could not verify statusLine in staged settings.json"
        return 1
    fi
}

_statusline_set_saved() {
    local input=()
    [ -z "$2" ] || input=("$2")
    # shellcheck disable=SC2016 # $saved is a jq variable.
    if ! jq -s --argjson saved "$3" '
        if length == 1 and (.[0] | type == "object") then .[0] | .statusLine = $saved
        else error("expected one settings object") end
    ' "${input[@]}" <<< '{}' > "$1" 2>/dev/null ||
        ! jq -es --argjson saved "$3" 'length == 1 and (.[0].statusLine == $saved)' "$1" >/dev/null 2>&1; then
        printf '%s\n' "Could not prepare settings.json: expected one readable JSON object"
        return 1
    fi
}

_statusline_delete() {
    local input=()
    [ -z "$2" ] || input=("$2")
    if ! jq -s '
        if length == 1 and (.[0] | type == "object") then .[0] | del(.statusLine)
        else error("expected one settings object") end
    ' "${input[@]}" <<< '{}' > "$1" 2>/dev/null ||
        ! jq -es 'length == 1 and (.[0] | has("statusLine") | not)' "$1" >/dev/null 2>&1; then
        printf '%s\n' "Could not prepare settings.json: expected one readable JSON object"
        return 1
    fi
}

# statusline_settings_write <dir> <command>: set statusLine to run <command>,
# keeping every other key.
statusline_settings_write() {
    statusline_settings_edit "$1" _statusline_set_command "$2"
}

# statusline_settings_restore <dir> <statusLine JSON>: put a saved statusLine back.
statusline_settings_restore() {
    statusline_settings_edit "$1" _statusline_set_saved "$2"
}

# statusline_settings_remove <dir>: remove statusLine, keeping every other key.
statusline_settings_remove() {
    statusline_settings_edit "$1" _statusline_delete
}

# statusline_kind <JSON file> [key]
# Set REPLY to what the statusLine under <key> (default: statusLine) is:
#   none        no file, or no statusLine in it
#   cortado     Cortado and nothing else, so uninstall may replace or remove it
#   mixed       calls Cortado among other things, or looks like it (an option's
#               value, as in --theme cortado, does not)
#   other       does not name Cortado, or runs a cortado.sh of someone's own
#   unreadable  the file is not one readable JSON object
# Cortado writes one word, the path of its cortado.sh, so cortado is that word
# in any quoting, or the cortado command, with bash or sh before it at most.
# Someone wrote anything longer, and uninstall keeps it. The command is only
# read, never run. The cortado command is known by the link it is, so ask
# before removing that link. _STATUSLINE_WORD is that word as the shell reads
# it, without following ~ or variables: for mixed, the first one that names a
# cortado.sh; for other, the first one.
statusline_kind() {
    local kind
    REPLY=none
    _STATUSLINE_WORD=""
    [ -e "$1" ] || return 0
    # A word has no $( ), ` `, #, or bare = (an assignment). \u0027 is a single quote.
    # shellcheck disable=SC2016 # jq variables, and shell text to match.
    kind=$(jq -rs --arg key "${2:-statusLine}" '
        def word: "(?:\u0027[^\u0027]*\u0027|\"(?:\\\\.|[^\"\\\\`$]|[$](?![(]))*\"|\\\\.|[^\\s\u0027\"\\\\;&|()<>`#=$]|[$](?![(]))+";
        def unquoted: [scan("\u0027[^\u0027]*\u0027|\"(?:\\\\.|[^\"\\\\])*\"|\\\\.|[^\u0027\"\\\\]+")
            | if startswith("\u0027") then .[1:-1]
              elif startswith("\"") then .[1:-1] | gsub("\\\\(?<c>[\"\\\\$`])"; .c)
              else ltrimstr("\\") end] | add // "";
        def shell: "\\A\\s*(?:(?:/[a-z/]*/)?(?:bash|sh)[ \\t]+)?";
        def before: "(?:\\A|[\\s\u0027\"`;&|()<>=]|";
        if length != 1 or (.[0] | type) != "object" then "unreadable"
        elif .[0][$key] == null then "none"
        else (.[0][$key] | if type == "object" then .command else null end) as $command
            | if ($command | type) != "string" then "other"
              else ([$command | capture(shell + "(?<word>" + word + ")\\s*\\z").word | unquoted] | first // "") as $only
                | ($only | split("/") | last) as $name
                | if $name == "cortado.sh" then "cortado:" + $only
                  elif $name == "cortado" then "link:" + $only
                  elif $command | gsub("--[\\w-]+[= ][\u0027\"]?cortado(?![\\w./-])"; "")
                    | test(before + "/)cortado[.]sh(?![\\w.-])|" + before + "bin/)cortado(?![\\w./-])") then
                    "mixed:" + ([$command | scan(word) | unquoted | select(endswith("/cortado.sh"))] | first // "")
                  else "other:" + ([$command | capture(shell + "(?<word>" + word + ")").word | unquoted] | first // "") end
              end
        end
    ' "$1" 2>/dev/null) || kind=unreadable
    case "$kind" in
        cortado:*|link:*)
            _STATUSLINE_WORD="${kind#*:}"
            if [ "${kind%%:*}" = cortado ] || _statusline_is_cortado_link "$_STATUSLINE_WORD"; then
                kind=cortado
            else
                kind=other
            fi
            ;;
        mixed:*|other:*)
            _STATUSLINE_WORD="${kind#*:}"
            kind="${kind%%:*}"
            ;;
    esac
    case "$kind" in
        cortado|mixed) ! _statusline_is_own_script || kind=other ;;
    esac
    REPLY="${kind:-unreadable}"
}

# Set REPLY to the path a command word names, as far as this can follow it.
_statusline_word_path() {
    local home="${HOME:-}"
    REPLY="$1"
    # shellcheck disable=SC2016,SC2088 # Literal text to match.
    case "$1" in
        '~/'*) REPLY="$home/${1#??}" ;;
        '$HOME/'*|'${HOME}/'*) REPLY="$home/${1#*/}" ;;
        '$CLAUDE_CONFIG_DIR/'*|'${CLAUDE_CONFIG_DIR}/'*) REPLY="${CLAUDE_CONFIG_DIR:-$home/.claude}/${1#*/}" ;;
        cortado)
            # Claude Code's PATH may have the directory this one lacks.
            REPLY=$(command -v cortado 2>/dev/null) || REPLY="$home/.local/bin/cortado"
            ;;
    esac
}

# True when a command word names a link to a cortado.sh, as the installer and
# Homebrew make for the cortado command, and not another program of that name.
# A word this cannot follow is not one.
_statusline_is_cortado_link() {
    local word
    _statusline_word_path "$1"
    word="$REPLY"
    case "$word" in
        /*) ;;
        *) return 1 ;;
    esac
    [ -L "$word" ] || return 1
    case "$(readlink "$word")" in
        */cortado.sh) return 0 ;;
    esac
    return 1
}

# statusline_runs_copy <JSON file> <key> <cortado.sh>...
# True when the statusLine under <key> is Cortado and nothing else, and runs one
# of these files, whether or not they still exist.
statusline_runs_copy() {
    local file="$1" key="$2" word target="" copy
    shift 2
    statusline_kind "$file" "$key"
    [ "$REPLY" = cortado ] || return 1
    _statusline_word_path "$_STATUSLINE_WORD"
    word="$REPLY"
    [ ! -L "$word" ] || target=$(readlink "$word")
    word=$(_statusline_plain_path "$word")
    target=$(_statusline_plain_path "$target")
    for copy in "$@"; do
        [ ! "$REPLY" -ef "$copy" ] || return 0
        copy=$(_statusline_plain_path "$copy")
        if [ "$word" = "$copy" ] || [ "$target" = "$copy" ]; then return 0; fi
    done
    return 1
}

# Print a path with single slashes, so that two spellings of it compare equal.
_statusline_plain_path() {
    printf '%s' "$1" | tr -s /
}

# statusline_runs_installed_copy <JSON file> <key> <config dir>
# True when that statusLine runs the copy the installer puts in <config dir>, in
# any form an installer or the docs have written it: quoted or not, with ~, or
# with the directory's own or its physical path.
statusline_runs_installed_copy() {
    local dir
    dir=$(CDPATH='' cd -P -- "$3" 2>/dev/null && pwd) || dir="$3"
    statusline_runs_copy "$1" "$2" "$3/cortado/cortado.sh" "$dir/cortado/cortado.sh"
}

# cortado_is_script <file>: true when it is Cortado's cortado.sh, of any release,
# and not a script of someone's own with that name. One that was cut off still
# has the header.
cortado_is_script() {
    [ -f "$1" ] && grep -q -e 'lib/config-tui[.]sh' -e '^# Cortado - Serving' "$1" 2>/dev/null
}

# True when the cortado.sh in _STATUSLINE_WORD is someone's own. An empty one,
# which shows nothing, is what is left of a copy.
_statusline_is_own_script() {
    _statusline_word_path "$_STATUSLINE_WORD"
    [ -f "$REPLY" ] && [ -s "$REPLY" ] && ! cortado_is_script "$REPLY"
}

# cortado_is_dir <dir>: true when it holds Cortado, also when its cortado.sh is
# empty or gone.
cortado_is_dir() {
    cortado_is_script "$1/cortado.sh" || { [ ! -s "$1/cortado.sh" ] && [ -f "$1/lib/config-tui.sh" ]; }
}

# cortado_is_installed_copy <dir>
# True when <dir> is a copy the installer made, or a backup of one. A link, or a
# clone or release (which has the tests the installer leaves out), was put there
# by hand.
cortado_is_installed_copy() {
    [ ! -L "$1" ] && [ ! -e "$1/tests" ] && cortado_is_dir "$1"
}

# _statusline_test_paths <config dir> <jq test> <file> [jq option]...
# Run a test that can use expanded: text without quotes and backslashes, where the
# home and config directories are followed, as in $given and $dir, two paths of
# <config dir>.
_statusline_test_paths() {
    local given="$1" test="$2" dir
    dir=$(CDPATH='' cd -P -- "$1" 2>/dev/null && pwd) || dir="$1"
    shift 2
    # shellcheck disable=SC2016 # jq variables, and shell text to match.
    jq -e --arg home "${HOME:-}" --arg given "$given" --arg dir "$dir" '
        def plain: gsub("[\u0027\"\\\\]"; "") | gsub("/+"; "/");
        def expanded: gsub("(?<![\\w./-])~(?=/)|[$]HOME|[$][{]HOME[}]"; $home)
            | gsub("[$]CLAUDE_CONFIG_DIR|[$][{]CLAUDE_CONFIG_DIR[^}]*[}]"; $given) | plain;
        '"$test" "$@" >/dev/null 2>&1
}

# statusline_uses_copy <JSON file> <key> <config dir>
# True when that command names a path in <config dir>/cortado, anywhere in it.
statusline_uses_copy() {
    # shellcheck disable=SC2016 # jq variables.
    _statusline_test_paths "$3" '(.[$key].command? // "" | expanded) as $command
        | any($given, $dir; (. + "/cortado/" | plain) as $path | $command | contains($path))' "$1" --arg key "$2"
}

# statusline_script_calls_copy <JSON file> <key> <config dir>
# True when that statusLine runs a script of the user's own, outside
# <config dir>/cortado, that calls the copy the installer put there: a longer
# command around Cortado, kept in a file. Set REPLY to the script. Its text is only
# searched for the full path of that copy, so a comment that names it counts as a
# call, and a relative path or one that starts with another variable does not.
statusline_script_calls_copy() {
    [ -f "$1" ] && cortado_is_installed_copy "$3/cortado" || return 1
    statusline_kind "$1" "$2"
    if [ "$REPLY" != other ] || statusline_uses_copy "$1" "$2" "$3"; then return 1; fi
    _statusline_word_path "$_STATUSLINE_WORD"
    case "$REPLY" in
        /*) ;;
        *) return 1 ;;
    esac
    # The first word may be a large program, so jq reads only a file with a match.
    # shellcheck disable=SC2016 # jq variables.
    [ -f "$REPLY" ] && grep -q 'cortado/cortado[.]sh' "$REPLY" 2>/dev/null &&
        _statusline_test_paths "$3" 'expanded as $text
            | any($given, $dir; (. + "/cortado/cortado.sh" | plain) as $path | $text | split($path) as $parts
                | any(range(1; $parts | length); ($parts[. - 1][-1:] + " " + $parts[.][:1]) | test("\\A[^\\w.)}-]? [^\\w.-]?\\z")))' "$REPLY" -Rs
}

# statusline_restores_dir <JSON file> <key> <config dir> <dir>
# True when restoring that statusLine takes <dir>, its cortado directory, along:
# one the installer did not make, or one where the line runs a file of the user's.
statusline_restores_dir() {
    [ -d "$4" ] || return 1
    ! cortado_is_installed_copy "$4" || _statusline_runs_file_in_copy "$1" "$2" "$3"
}

# True when that statusLine runs a file of the user's in <config dir>/cortado.
_statusline_runs_file_in_copy() {
    [ -f "$1" ] && statusline_kind "$1" "$2" && [ "$REPLY" = other ] && statusline_uses_copy "$1" "$2" "$3"
}

# statusline_keep_reason <kind>: set REPLY to why uninstall leaves a statusLine.
statusline_keep_reason() {
    case "$1" in
        mixed) REPLY="it mentions Cortado and may stop working without it" ;;
        script) REPLY="its script calls Cortado and may stop working without it" ;;
        unreadable) REPLY="the file could not be read" ;;
        *) REPLY="it does not run Cortado directly" ;;
    esac
}

# statusline_saved_note <manifest> <settings_file>
# Set REPLY to where the statusLine from before Cortado is kept, for a message
# that says it was not put back. Fails when the backup holds none (Cortado's own
# line, which an older release saved on a reinstall, is not an earlier one), or
# when that line is already the current one, as after an uninstall that restored it.
statusline_saved_note() {
    if jq -es '.[0].settings_statusline != null and .[0].settings_statusline == .[1].statusLine' \
        "$1" "$2" >/dev/null 2>&1; then return 1; fi
    if statusline_backup_overwritten "$1" "${2%/*}"; then return 1; fi
    statusline_kind "$1" settings_statusline
    case "$REPLY" in
        other|mixed|cortado) REPLY="Your earlier statusLine was not put back. It is saved as settings_statusline in $1" ;;
        unreadable) REPLY="Could not read the backup in $1" ;;
        *) return 1 ;;
    esac
}

# statusline_backup_readable <manifest>: true when it is one backup manifest.
statusline_backup_readable() {
    [ -f "$1" ] && jq -es 'length == 1 and (.[0] | type == "object" and has("settings_statusline")
        and (.files | type == "array"))' "$1" >/dev/null 2>&1
}

# statusline_backup_overwritten <manifest> <config dir>
# True when the statusline in the backup is Cortado itself, or a line around the
# installed copy. Releases up to 2.2.0 saved what a reinstall replaced over the
# statusline from before Cortado. A copy made by hand is an earlier one.
statusline_backup_overwritten() {
    local copy
    statusline_backup_readable "$1" || return 1
    copy=$(jq -r '[.files[] | select(.type == "directory") | .backup | strings] | first // empty' "$1" 2>/dev/null)
    statusline_kind "$1" settings_statusline
    case "$REPLY" in
        none) [ -e "$copy" ] && jq -e '.files | length == 1' "$1" >/dev/null 2>&1 || return 1 ;;
        mixed) statusline_uses_copy "$1" settings_statusline "$2" || return 1 ;;
        *) statusline_runs_installed_copy "$1" settings_statusline "$2" || return 1 ;;
    esac
    [ ! -e "$copy" ] || cortado_is_installed_copy "$copy"
}

# statusline_overwritten_note <manifest>: set REPLY to what uninstall says then.
# Nothing in the backup shows whether there was an earlier statusline at all.
statusline_overwritten_note() {
    REPLY="No earlier statusline can be restored: the one saved in ${1%/*} runs Cortado. If you had another one before Cortado, reinstalling an earlier version overwrote it."
}

# statusline_restore_plan <settings_file> <manifest> <config dir> <older files>
# Decide what happens to the restore point (<manifest>) when Cortado takes over
# the statusLine. <older files> is true when it also replaces files that are not
# a copy the installer made and that the restore point does not hold. Set REPLY:
#   save  what is there now is the statusline to restore, in place of any other
#   keep  the restore point stays as it is; without one, there is still none
# A restore point that a reinstall overwrote with Cortado counts as none.
# STATUSLINE_KIND is the kind of the current line (statusline_kind; mixed also
# for a script of the user's own around the installed copy), and
# STATUSLINE_SAVED is true when that line needs no copy: the restore point holds
# it, or it is Cortado's with nothing added.
statusline_restore_plan() {
    local settings="$1" manifest="$2" dir="$3" older_files="$4" own=false good=false plan=keep current=null
    STATUSLINE_SAVED=false
    # Reading a FIFO would wait forever. The write refuses such a file.
    if [ -e "$settings" ] && [ ! -f "$settings" ]; then settings=/dev/null; fi
    if statusline_runs_installed_copy "$settings" statusLine "$dir" &&
        { [ ! -e "$dir/cortado" ] || cortado_is_installed_copy "$dir/cortado"; }; then
        own=true
    fi
    statusline_kind "$settings"
    STATUSLINE_KIND="$REPLY"
    if [ "$STATUSLINE_KIND" = unreadable ]; then
        # A line this could not classify, in a file it can read, is someone's own.
        ! jq -e '.statusLine != null' "$settings" >/dev/null 2>&1 || STATUSLINE_KIND=other
    elif statusline_script_calls_copy "$settings" statusLine "$dir" &&
        { [ "$older_files" = false ] || ! [ "$REPLY" -ef "$dir/cortado.sh" ]; }; then
        # Installing removes <config dir>/cortado.sh, so only a restore point keeps that one. Setup does not.
        STATUSLINE_KIND=mixed
    fi
    if statusline_backup_readable "$manifest" && ! statusline_backup_overwritten "$manifest" "$dir"; then
        good=true
        [ ! -e "$settings" ] || current=$(jq -cS .statusLine "$settings" 2>/dev/null)
        [ "$current" != "$(jq -cS .settings_statusline "$manifest" 2>/dev/null)" ] || STATUSLINE_SAVED=true
    fi
    if [ "$own" = true ]; then
        ! jq -e '.statusLine | keys == ["command", "type"]' "$settings" >/dev/null 2>&1 || STATUSLINE_SAVED=true
    else
        case "$STATUSLINE_SAVED:$STATUSLINE_KIND" in
            # As after an uninstall: only the files can be newer than the saved ones.
            true:*|*:none|*:unreadable) [ "$older_files" = false ] || plan=save ;;
            *:other) plan=save ;;
            # Cortado is not newer than a good backup, nor is a line around the installed copy.
            *:mixed) [ "$good" = true ] || cortado_is_installed_copy "$dir/cortado" || plan=save ;;
            *) [ "$good" = true ] || plan=save ;;
        esac
    fi
    REPLY="$plan"
}

# statusline_publish_backup <snapshot> <backup dir>
# Make <snapshot>/manifest.json the restore point, with one rename. The one it
# replaces stays readable as <snapshot>/earlier-manifest.json, and, until the
# caller settles, as it was (a link stays a link) for statusline_unpublish_backup.
statusline_publish_backup() (
    current="$2/manifest.json"
    umask 077
    if [ -e "$current" ] || [ -L "$current" ]; then
        if [ -d "$current" ] || { [ -e "$current" ] && [ ! -f "$current" ]; }; then return 1; fi
        mkdir "$1/replaced" && cp -pRP -- "$current" "$1/replaced/manifest.json" || return 1
        if [ -e "$current" ]; then
            cat -- "$current" > "$1/earlier-manifest.json" || return 1
        fi
    fi
    mv -f -- "$1/manifest.json" "$2/"
)

# Undo statusline_publish_backup, unless it had not got as far as the rename.
statusline_unpublish_backup() {
    [ ! -e "$1/manifest.json" ] || return 0
    if [ -e "$1/replaced/manifest.json" ] || [ -L "$1/replaced/manifest.json" ]; then
        mv -f -- "$1/replaced/manifest.json" "$2/"
    else
        mv -f -- "$2/manifest.json" "$1/"
    fi
}

# Keep what statusline_publish_backup published, and no empty <snapshot>.
statusline_settle_backup() {
    rm -rf -- "$1/replaced"
    rmdir -- "$1" 2>/dev/null
}

# statusline_backup_manifest <settings_file> <timestamp>
# Print the backup manifest the installer keeps, with the statusLine now in
# <settings_file> (null when there is none). Returns 0 when a statusLine was
# recorded, 1 when there was none, and 2 when the manifest could not be built.
statusline_backup_manifest() {
    local settings="$1" statusline_config manifest
    # Keep JSON backslashes literal even when Bash enables xpg_echo.
    manifest="{\"timestamp\": \"$2\", \"files\": [], \"settings_statusline\": null}"
    if [ -f "$settings" ]; then
        statusline_config=$(jq '.statusLine' "$settings" 2>/dev/null)
        if [ "$statusline_config" != "null" ] && [ -n "$statusline_config" ]; then
            # shellcheck disable=SC2016 # $config is a jq variable.
            manifest=$(printf '%s\n' "$manifest" | jq --argjson config "$statusline_config" \
                '.settings_statusline = $config' 2>/dev/null) || return 2
            printf '%s\n' "$manifest"
            return 0
        fi
    fi
    printf '%s\n' "$manifest"
    return 1
}

# statusline_snapshot <settings_file> <config dir> <snapshot> <replaces>
# Copy the statusLine and the user's files that installing or a restore touches
# into <snapshot>, whose manifest.json lists the ones a restore puts back.
# <replaces> is true for the installer, which replaces cortado/: it copies that
# also when a restore leaves it out. Setup copies it only for a line that runs a
# file in it, so that a later install does not leave that line dead.
statusline_snapshot() {
    local dir="$2/cortado" copies="$4" types="" manifest status=0
    manifest=$(statusline_backup_manifest "$1" "$(date +%Y%m%d_%H%M%S)") || status=$?
    [ "$status" -le 1 ] || return 1
    if [ "$4" = true ]; then
        ! statusline_restores_dir "$1" statusLine "$2" "$dir" || types=directory
    elif _statusline_runs_file_in_copy "$1" statusLine "$2"; then
        copies=true
        types=directory
    fi
    if [ ! -d "$dir" ]; then
        types=""
    elif [ "$copies" = true ]; then
        cp -r "$dir" "$3/cortado" || return 1
    fi
    if [ -f "$dir.sh" ]; then
        cp "$dir.sh" "$3/cortado.sh" || return 1
        types="$types file"
    fi
    # shellcheck disable=SC2016 # jq variables.
    (umask 077; printf '%s\n' "$manifest" | jq --arg types "$types" --arg original "$dir" --arg backup "$3/cortado" '
        .files = [$types | split(" ")[] | select(. != "") | {directory: "", file: ".sh"}[.] as $end
            | {original: ($original + $end), backup: ($backup + $end), type: .}]' > "$3/manifest.json" 2>/dev/null)
}

# statusline_settings_check <dir> <command>
# 0: statusLine already runs <command>. 1: it can be written. 2: refuse, with
# the reason in REPLY (not a regular file, a link that leads to none, or not
# one JSON object).
statusline_settings_check() {
    local settings status=0
    statusline_settings_target "$1" || status=$?
    case "$status" in
        0) settings="$REPLY" ;;
        1) return 1 ;;
        *) return 2 ;;
    esac
    REPLY=""
    if ! jq -es 'length == 1 and (.[0] | type == "object")' "$settings" >/dev/null 2>&1; then
        REPLY="could not read $1/settings.json: expected one JSON object"
        return 2
    fi
    # shellcheck disable=SC2016 # $command is a jq variable.
    if jq -es --arg command "$2" '
        .[0].statusLine | type == "object" and .type == "command" and .command == $command
    ' "$settings" >/dev/null 2>&1; then
        return 0
    fi
    return 1
}

# cortado_stable_script_path <physical path of cortado.sh>
# Set REPLY to the path settings.json should run. A copy in Homebrew's
# versioned Cellar is run through its stable opt link, which survives
# `brew upgrade`; fail (REPLY names the opt path) when that link does not lead
# to this same file.
cortado_stable_script_path() {
    local path="$1" prefix rest
    REPLY="$path"
    case "$path" in
        */Cellar/cortado/*/*) ;;
        *) return 0 ;;
    esac
    prefix="${path%%/Cellar/cortado/*}"
    rest="${path#"$prefix"/Cellar/cortado/}"
    REPLY="$prefix/opt/cortado/${rest#*/}"
    [ "$REPLY" -ef "$path" ]
}

# True when path $1 lies in a Homebrew keg: <prefix>/Cellar/cortado/<version>/,
# or <prefix>/opt/cortado/ where opt/cortado is Homebrew's link into the Cellar.
# A plain /opt/cortado (a manual install) is not Homebrew.
cortado_is_homebrew_copy() {
    local prefix
    case "$1" in
        ?*/Cellar/cortado/?*/*) return 0 ;;
        ?*/opt/cortado/*)
            prefix="${1%%/opt/cortado/*}"
            # readlink prints nothing for a real directory.
            case "$(readlink "$prefix/opt/cortado" 2>/dev/null)" in
                *Cellar/cortado/?*) return 0 ;;
            esac
            ;;
    esac
    return 1
}

# cortado_runtime_config_dir <dir>
# When <dir> is a copy the installer made, <X>/cortado (no .git, no README.md,
# as a clone or release has), set REPLY to <X>, its config directory.
cortado_runtime_config_dir() {
    local dir
    dir=$(CDPATH='' cd -P -- "$1" 2>/dev/null && pwd) || return 1
    [ "${dir##*/}" = cortado ] || return 1
    if [ -e "$dir/.git" ] || [ -e "$dir/README.md" ]; then
        return 1
    fi
    REPLY="${dir%/*}"
    REPLY="${REPLY:-/}"
}

# Set REPLY to the physical path of this copy's cortado.sh ($SCRIPT_DIR).
_cortado_self_path() {
    local dir
    dir=$(CDPATH='' cd -P -- "$SCRIPT_DIR" 2>/dev/null && pwd) || return 1
    REPLY="${dir%/}/cortado.sh"
}

# `cortado setup`: point Claude Code's statusLine at this copy.
cortado_setup_main() {
    local self stable command dir settings backup_dir snapshot="" status=0 message plan published=false
    if [ "$#" -gt 0 ]; then
        printf 'Usage: cortado setup\n' >&2
        return 2
    fi
    if ! command -v jq >/dev/null 2>&1; then
        printf 'cortado setup: jq is required. Nothing was changed.\n' >&2
        return 1
    fi
    if ! _cortado_self_path; then
        printf 'cortado setup: could not find this copy of cortado.sh. Nothing was changed.\n' >&2
        return 1
    fi
    self="$REPLY"
    if ! cortado_stable_script_path "$self"; then
        printf 'cortado setup: this Homebrew copy is not reachable at its stable path %s, so Claude Code would lose it on the next brew upgrade. Run brew reinstall cortado, then run cortado setup again. Nothing was changed.\n' "$REPLY" >&2
        return 1
    fi
    stable="$REPLY"
    # Claude Code runs the command through a shell. Quote its absolute path.
    # shellcheck disable=SC2016 # $path is a jq variable.
    command=$(jq -nr --arg path "$stable" '$path | @sh') || return 1

    dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
    case "$dir" in
        /*) ;;
        *) dir="$PWD/$dir" ;;
    esac
    settings="$dir/settings.json"
    if ! (umask 077; mkdir -p -- "$dir") 2>/dev/null; then
        printf 'cortado setup: could not create %s. Nothing was changed.\n' "$dir" >&2
        return 1
    fi

    statusline_settings_check "$dir" "$command" || status=$?
    case "$status" in
        0)
            printf 'Claude Code already runs %s. Nothing changed.\n' "$stable"
            return 0
            ;;
        1) ;;
        *)
            printf 'cortado setup: %s. Nothing was changed.\n' "$REPLY" >&2
            return 1
            ;;
    esac

    # Keep the statusLine this replaces, as the installer does. A line that runs
    # Cortado is never the one to restore; a copy of it is kept beside that one.
    backup_dir="$dir/.cortado-backup"
    statusline_restore_plan "$settings" "$backup_dir/manifest.json" "$dir" false
    plan="$REPLY"
    case "$STATUSLINE_KIND" in
        cortado|mixed) plan=keep ;;
    esac
    if [ "$plan" = save ] || { [ "$STATUSLINE_KIND" != none ] && [ "$STATUSLINE_SAVED" = false ]; }; then
        if ! (umask 077; mkdir -p -- "$backup_dir") 2>/dev/null ||
            ! snapshot=$(umask 077; mktemp -d "$backup_dir/snapshot.XXXXXX" 2>/dev/null) ||
            ! statusline_snapshot "$settings" "$dir" "$snapshot" false ||
            ! { [ "$plan" != save ] || statusline_publish_backup "$snapshot" "$backup_dir" 2>/dev/null; }; then
            [ -z "$snapshot" ] || rm -rf -- "$snapshot"
            printf 'cortado setup: could not back up the current statusLine in %s. Nothing was changed.\n' "$backup_dir" >&2
            return 1
        fi
        [ "$plan" != save ] || published=true
    fi

    if ! message=$(statusline_settings_write "$dir" "$command"); then
        printf 'cortado setup: %s\n' "$message" >&2
        if [ "$published" = true ] && ! statusline_unpublish_backup "$snapshot" "$backup_dir"; then
            printf 'cortado setup: could not undo the new backup in %s. What it replaced is in %s.\n' "$backup_dir" "$snapshot" >&2
        elif [ -n "$snapshot" ]; then
            rm -rf -- "$snapshot"
            rmdir -- "$backup_dir" 2>/dev/null
        fi
        return 1
    fi
    if [ "$published" = true ]; then
        printf 'Backed up the previous statusLine. cortado uninstall restores it.\n'
        statusline_settle_backup "$snapshot"
        if [ -e "$snapshot/earlier-manifest.json" ]; then
            printf 'The backup it replaces is kept in %s\n' "$snapshot/earlier-manifest.json"
        fi
    elif [ -n "$snapshot" ]; then
        printf 'Saved a copy of the statusLine this replaces in %s\n' "$snapshot/manifest.json"
    fi
    printf '%s %s\n' "$message" "$settings"
    printf 'Claude Code now runs %s. Restart Claude Code to see it.\n' "$stable"
}

# Set REPLY to the config directory `cortado` acts on outside an installed
# copy: CLAUDE_CONFIG_DIR as the environment gave it, else ~/.claude.
_cortado_env_config_dir() {
    REPLY="${CORTADO_ENV_CONFIG_DIR:-$HOME/.claude}"
    case "$REPLY" in
        /*) ;;
        *) REPLY="$PWD/$REPLY" ;;
    esac
}

# `cortado uninstall` from Homebrew: Homebrew owns the files, so delete none.
# Put back the statusLine saved before Cortado, or remove Cortado's own, and
# leave a statusLine that is anything more as it is.
_cortado_homebrew_uninstall() {
    local dir settings manifest kind saved="null" note="" message self="" stable=""
    if ! command -v jq >/dev/null 2>&1; then
        printf 'cortado uninstall: jq is required. Nothing was changed.\n' >&2
        return 1
    fi
    _cortado_env_config_dir
    dir="$REPLY"
    settings="$dir/settings.json"
    manifest="$dir/.cortado-backup/manifest.json"
    statusline_kind "$settings"
    kind="$REPLY"
    if [ "$kind" = none ]; then
        printf 'Claude Code has no statusLine in %s. Nothing to restore.\n' "$settings"
    elif [ "$kind" != cortado ]; then
        statusline_keep_reason "$kind"
        printf 'Left statusLine in %s as it is: %s.\n' "$settings" "$REPLY"
        if statusline_saved_note "$manifest" "$settings"; then
            printf '%s\n' "$REPLY"
        fi
    else
        if [ -f "$manifest" ]; then
            saved=$(jq -c '.settings_statusline | objects' "$manifest" 2>/dev/null)
            [ -n "$saved" ] || saved="null"
        fi
        # Nor is this copy an earlier statusline, when its line was saved.
        if _cortado_self_path; then
            self="$REPLY"
            cortado_stable_script_path "$self"
            stable="$REPLY"
        fi
        if statusline_backup_overwritten "$manifest" "$dir" || { [ -n "$self" ] && [ -f "$manifest" ] &&
            statusline_runs_copy "$manifest" settings_statusline "$self" "$stable"; }; then
            statusline_overwritten_note "$manifest"
            note="$REPLY"
            saved="null"
        fi
        if [ "$saved" != null ]; then
            if ! message=$(statusline_settings_restore "$dir" "$saved"); then
                printf 'cortado uninstall: %s\n' "$message" >&2
                return 1
            fi
            printf 'Restored the previous statusLine in %s.\n' "$settings"
        else
            if ! message=$(statusline_settings_remove "$dir"); then
                printf 'cortado uninstall: %s\n' "$message" >&2
                return 1
            fi
            printf 'Removed Cortado'"'"'s statusLine from %s.\n' "$settings"
            [ -z "$note" ] || printf '%s\n' "$note"
        fi
    fi
    printf 'This copy of Cortado is managed by Homebrew. To remove it: brew uninstall cortado\n'
}

# `cortado update` and `cortado uninstall` run this copy's install.sh, which
# carries the verified release update and the uninstaller. An installed copy
# (<X>/cortado) acts on its own config directory <X>, never on another one.
cortado_installer_main() {
    local action="$1" self arg owner env_dir
    local args=("--$1")
    shift
    for arg in "$@"; do
        case "$arg" in
            --no-color|--no-emoji) args+=("$arg") ;;
            *)
                printf 'Usage: cortado %s [--no-color] [--no-emoji]\n' "$action" >&2
                return 2
                ;;
        esac
    done
    self="$SCRIPT_DIR/cortado.sh"
    if _cortado_self_path; then
        self="$REPLY"
    fi
    if cortado_is_homebrew_copy "$self" || cortado_is_homebrew_copy "$SCRIPT_DIR/"; then
        if [ "$action" = update ]; then
            printf 'This copy of Cortado is managed by Homebrew. Update it with: brew upgrade cortado\n' >&2
            return 1
        fi
        _cortado_homebrew_uninstall
        return
    fi
    if [ ! -f "$SCRIPT_DIR/install.sh" ]; then
        if [ "$action" = update ]; then
            printf 'cortado update: this copy has no install.sh. Run ./install.sh --update from your Cortado clone once; the copy it installs includes install.sh, and cortado update works from then on.\n' >&2
        else
            printf 'cortado uninstall: this copy has no install.sh. Run ./install.sh --uninstall from your Cortado clone instead.\n' >&2
        fi
        return 1
    fi
    if cortado_runtime_config_dir "$SCRIPT_DIR"; then
        owner="$REPLY"
        if [ -n "${CORTADO_ENV_CONFIG_DIR:-}" ]; then
            env_dir=$(CDPATH='' cd -P -- "$CORTADO_ENV_CONFIG_DIR" 2>/dev/null && pwd)
            if [ "$env_dir" != "$owner" ]; then
                printf 'cortado %s: this copy is installed in %s, but CLAUDE_CONFIG_DIR is %s. Nothing was changed. Run it with CLAUDE_CONFIG_DIR=%s, or run the cortado installed in %s.\n' \
                    "$action" "$owner" "$CORTADO_ENV_CONFIG_DIR" "$owner" "$CORTADO_ENV_CONFIG_DIR" >&2
                return 1
            fi
        fi
        CLAUDE_CONFIG_DIR="$owner"
        export CLAUDE_CONFIG_DIR
    fi
    exec "${BASH:-bash}" "$SCRIPT_DIR/install.sh" "${args[@]}"
}
