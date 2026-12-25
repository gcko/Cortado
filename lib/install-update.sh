# shellcheck shell=bash
# install.sh sources this file; nothing else does. It finds and compares
# releases, and updates the source tree and the installed copy. It uses
# install.sh's paths, options and print helpers, and copy_runtime_files.

# =============================================================================
# VERSION MANAGEMENT
# =============================================================================
GITHUB_REPO="gcko/Cortado"
LOCAL_VERSION=""
REMOTE_VERSION=""
REMOTE_TAG=""

# Homebrew formula pins tagged tarballs; never overwrite Cellar/opt via --update.
_is_homebrew_prefix() {
    local dir="${1:-$SCRIPT_DIR}"
    case "$dir" in
        */Cellar/cortado/*|*/opt/cortado|*/opt/cortado/*)
            return 0
            ;;
    esac
    return 1
}

# Read local version
get_local_version() {
    if [ -f "$SCRIPT_DIR/VERSION" ]; then
        LOCAL_VERSION=$(cat "$SCRIPT_DIR/VERSION" | tr -d '[:space:]')
    elif [ -f "$CORTADO_DIR/VERSION" ]; then
        LOCAL_VERSION=$(cat "$CORTADO_DIR/VERSION" | tr -d '[:space:]')
    else
        LOCAL_VERSION="0.0.0"
    fi
    echo "$LOCAL_VERSION"
}

# Latest published GitHub release (same source as modules/update.sh and brew livecheck).
check_remote_version() {
    REMOTE_TAG=""
    REMOTE_VERSION=""
    if ! command -v curl &> /dev/null; then
        return 1
    fi

    local response http_code body
    response=$(curl -q -s --connect-timeout 5 --max-time 8 --max-redirs 3 --proto =https \
        -w "\n%{http_code}" \
        -H "Accept: application/vnd.github+json" \
        "https://api.github.com/repos/${GITHUB_REPO}/releases/latest" 2>/dev/null) || return 1

    http_code=$(printf '%s\n' "$response" | tail -1)
    body=$(printf '%s\n' "$response" | sed '$d')

    if [ "$http_code" != "200" ] || [ -z "$body" ]; then
        return 1
    fi

    local release_pattern='\Av?[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?([+][0-9A-Za-z.-]+)?\z'
    REMOTE_TAG=$(printf '%s\n' "$body" | jq -ers --arg pattern "$release_pattern" \
        'select(length == 1) | .[0] | objects | .tag_name | strings | select(test($pattern))' 2>/dev/null) || return 1

    # Compare and display the numeric version, but fetch the exact published tag.
    REMOTE_VERSION="${REMOTE_TAG#v}"
    REMOTE_VERSION="${REMOTE_VERSION%%[-+]*}"
}

# Leading digits of one semver component (safe for bash arithmetic).
# Check for updates: 0 = newer, 1 = no newer release, 2 = could not check.
check_for_updates() {
    local local_ver=$(get_local_version)

    if ! check_remote_version; then
        return 2
    fi

    version_lt "$local_ver" "$REMOTE_VERSION"
}

# Prompt user to update
prompt_update() {
    local local_ver=$(get_local_version)

    echo ""
    print_header "$(emoji '🆕' '[NEW]') Update Available!"
    echo ""
    echo -e "  Current version: ${YELLOW}$local_ver${NC}"
    echo -e "  Latest version:  ${GREEN}$REMOTE_VERSION${NC}"
    echo ""
    echo "  View changes: https://github.com/$GITHUB_REPO/releases"
    echo ""

    read -rp "Would you like to update now? [Y/n]: " update_choice

    if [ "$update_choice" != "n" ] && [ "$update_choice" != "N" ]; then
        do_update "$@"
        return $?
    fi

    return 0
}

# Interactive startup update check - prompts user before checking
interactive_update_check() {
    local local_ver=$(get_local_version)

    echo ""
    read -rp "Check for updates? [Y/n]: " check_choice

    if [ "$check_choice" = "n" ] || [ "$check_choice" = "N" ]; then
        echo ""
        return 0
    fi

    echo ""
    print_info "Checking for updates..."

    if ! check_remote_version; then
        print_warning "Could not check for updates"
        echo ""
        return 0
    fi

    if version_lt "$local_ver" "$REMOTE_VERSION"; then
        echo ""
        echo -e "  ${YELLOW}Installed:${NC} v${local_ver}"
        echo -e "  ${GREEN}Available:${NC} ${REMOTE_TAG} $(emoji '🆕' '[NEW]')"
        echo ""
        echo "  View changes: https://github.com/$GITHUB_REPO/releases"
        echo ""

        read -rp "Update now before installing? [Y/n]: " update_choice

        if [ "$update_choice" != "n" ] && [ "$update_choice" != "N" ]; then
            do_update "$@"
            return $?
        fi
    else
        echo ""
        echo -e "  ${GREEN}Installed:${NC} v${local_ver}"
        echo -e "  ${DIM}Latest:${NC}    ${REMOTE_TAG}"
        print_success "You have the latest version!"
        echo ""
    fi

    return 0
}

# Test seams: tests redefine these to record argv / skip network.
_reexec_installer() {
    exec "$SCRIPT_DIR/install.sh" "$@"
}

_cortado_git() {
    git "$@"
}

_download_release_asset() {
    local tag="$1" asset="$2" dest="$3" status
    curl -q -fsL --connect-timeout 5 --max-time 60 --max-redirs 3 \
        --proto =https --proto-redir =https \
        "https://github.com/$GITHUB_REPO/releases/download/$tag/$asset" -o "$dest" 2>/dev/null
    status=$?
    case "$status" in
        0) return 0 ;;
        28) print_error "Download timed out for $asset." ;;
        *) print_error "Could not download $asset. A verified update requires both release assets." ;;
    esac
    return 1
}

_release_archive_digest() {
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 < "$1"
    else
        sha256sum < "$1"
    fi
}

_stage_release_archive() {
    local tag="$1" dir="$2" extract_dir="$3"
    local release_version="${tag#v}" archive_name="Cortado-source.zip" expected actual archive_ver

    _download_release_asset "$tag" SHA256SUMS "$dir/SHA256SUMS" || return 1
    if ! expected=$(awk -v archive="$archive_name" '
        $2 == archive || $2 == "*" archive {
            count++
            if (NF == 2 && length($1) == 64 && $1 !~ /[^0-9A-Fa-f]/)
                digest = tolower($1)
        }
        END {
            if (count != 1 || digest == "") exit 1
            print digest
        }
    ' "$dir/SHA256SUMS" 2>/dev/null); then
        print_error "SHA256SUMS must contain one valid checksum for $archive_name."
        return 1
    fi

    _download_release_asset "$tag" "$archive_name" "$dir/$archive_name" || return 1
    if ! actual=$(_release_archive_digest "$dir/$archive_name" 2>/dev/null); then
        print_error "Could not compute SHA-256 for $archive_name. Check that shasum or sha256sum is available."
        return 1
    fi
    if [ "${actual%% *}" != "$expected" ]; then
        print_error "Checksum mismatch for $archive_name. Aborting update."
        return 1
    fi

    if ! unzip -q "$dir/$archive_name" -d "$dir" >/dev/null 2>&1; then
        print_error "Downloaded file is not a valid ZIP archive or could not be extracted. Aborting update."
        return 1
    fi
    if [ ! -f "$extract_dir/cortado.sh" ] || [ ! -f "$extract_dir/VERSION" ]; then
        print_error "Downloaded archive is missing essential files. Aborting update."
        return 1
    fi

    archive_ver=$(tr -d '[:space:]' < "$extract_dir/VERSION")
    if [ "$archive_ver" != "$release_version" ]; then
        print_error "Archive VERSION ($archive_ver) does not match release $release_version."
        return 1
    fi
}

_copy_staged_release() {
    local extract_dir="$1" entry
    # Publish VERSION last so a failed copy can be retried.
    for entry in "$extract_dir/"*; do
        [ "${entry##*/}" != VERSION ] || continue
        cp -R "$entry" "$SCRIPT_DIR/" || return 1
    done
    cp "$extract_dir/VERSION" "$SCRIPT_DIR/"
}

# -----------------------------------------------------------------------------
# Update transaction: every path an update creates is recorded here before any
# file lands in it, so an error or a catchable signal removes it. Globals, so
# the trap handlers can read them from any call depth.
# -----------------------------------------------------------------------------
_UPD_DEPTH=0
_UPD_DEFER=false
_UPD_SIGNAL=""
_UPD_PREV_TRAPS=""
_UPD_PREV_EXIT_CMD=""
_UPD_TMP=""
_UPD_RUNTIME_TMP=""
_UPD_BACKUP=""
_UPD_BACKUP_DONE=false
_UPD_RT_DEST=""
_UPD_RT_STAGE=""
_UPD_RT_PREV=""
_UPD_RT_PUBLISHED=false
_UPD_REFRESHED=false
_UPD_LOCK=""
# The PID a lock names: this installer, or the fresh-install subshell doing the work.
_UPD_OWNER=""

# Remove a directory tree this update created, including read-only parts.
_update_remove_tree() {
    [ -n "$1" ] || return 0
    [ ! -L "$1" ] || return 1
    chmod -R u+rwX -- "$1" 2>/dev/null
    rm -rf -- "$1"
}

_update_cleanup() {
    if [ -n "$_UPD_RT_PREV" ]; then
        # The old runtime is deleted only once the new one is published or the
        # old one is back in place. Otherwise keep it and say where it is.
        if [ ! -e "$_UPD_RT_PREV/runtime" ] && [ ! -L "$_UPD_RT_PREV/runtime" ]; then
            _update_remove_tree "$_UPD_RT_PREV"
        elif [ "$_UPD_RT_PUBLISHED" = true ]; then
            _update_remove_tree "$_UPD_RT_PREV"
        elif [ ! -e "$_UPD_RT_DEST" ] && [ ! -L "$_UPD_RT_DEST" ] &&
            mv -- "$_UPD_RT_PREV/runtime" "$_UPD_RT_DEST"; then
            _update_remove_tree "$_UPD_RT_PREV"
        else
            print_error "Could not put the previous Cortado runtime back at $_UPD_RT_DEST. It is kept, unchanged, at $_UPD_RT_PREV/runtime; move it back to recover it and its cortado.conf."
        fi
    fi
    _update_remove_tree "$_UPD_RT_STAGE"
    _update_remove_tree "$_UPD_TMP"
    _update_remove_tree "$_UPD_RUNTIME_TMP"
    if [ "$_UPD_BACKUP_DONE" != true ]; then
        _update_remove_tree "$_UPD_BACKUP"
    fi
    _UPD_TMP=""
    _UPD_RUNTIME_TMP=""
    _UPD_BACKUP=""
    _UPD_BACKUP_DONE=false
    _UPD_RT_DEST=""
    _UPD_RT_STAGE=""
    _UPD_RT_PREV=""
    _UPD_RT_PUBLISHED=false
    # Release the lock last.
    _update_unlock "$_UPD_LOCK"
    _UPD_LOCK=""
}

# Remove the update lock at $1, only while it names this installer.
_update_unlock() {
    [ -n "$1" ] || return 0
    if [ "$(readlink "$1" 2>/dev/null)" = "${_UPD_OWNER:-$$}" ]; then
        rm -f -- "$1"
    fi
}

# Restore the caller's traps after cleanup.
_update_restore_traps() {
    trap - EXIT HUP INT TERM
    eval "$_UPD_PREV_TRAPS"
    _UPD_DEPTH=0
}

# A second signal during cleanup is held, so cleanup never re-enters itself
# and the first signal sets the exit status.
_update_on_signal() {
    if [ "$_UPD_DEFER" = true ]; then
        _UPD_SIGNAL="$1"
        return
    fi
    _UPD_DEFER=true
    _update_cleanup
    _update_restore_traps
    exit "$1"
}

_update_on_exit() {
    _update_cleanup
    eval "$_UPD_PREV_EXIT_CMD"
}

# Set REPLY to the command in one line of `trap -p` output:
#   trap -- 'command' EXIT
_trap_command() {
    REPLY=""
    [ -n "$1" ] || return 0
    eval "set -- $1"
    REPLY="$3"
}

# Start (or join) an update transaction.
_update_begin() {
    _UPD_DEPTH=$((_UPD_DEPTH + 1))
    [ "$_UPD_DEPTH" -eq 1 ] || return 0
    _UPD_PREV_TRAPS=$(trap -p EXIT HUP INT TERM)
    _trap_command "$(trap -p EXIT)"
    _UPD_PREV_EXIT_CMD="$REPLY"
    _UPD_SIGNAL=""
    _UPD_DEFER=false
    trap '_update_on_exit' EXIT
    trap '_update_on_signal 129' HUP
    trap '_update_on_signal 130' INT
    trap '_update_on_signal 143' TERM
}

# Clean up and hand the traps back once the outermost caller finishes.
_update_end() {
    [ "$_UPD_DEPTH" -gt 0 ] || return 0
    _UPD_DEPTH=$((_UPD_DEPTH - 1))
    [ "$_UPD_DEPTH" -eq 0 ] || return 0
    # Deliver a signal held during the last step, such as the publish rename.
    _update_take_signal
    _update_cleanup
    _update_restore_traps
}

# mktemp -d with signals deferred until the caller has recorded the path.
# Usage: _update_mktemp_dir VAR template
_update_mktemp_dir() {
    local made status=0
    _UPD_DEFER=true
    made=$(mktemp -d "$2") || status=$?
    [ "$status" -ne 0 ] || eval "$1=\$made"
    _UPD_DEFER=false
    return "$status"
}

# Deliver a signal that arrived while an allocation was deferred.
_update_take_signal() {
    local status="$_UPD_SIGNAL"
    [ -n "$status" ] || return 0
    _UPD_SIGNAL=""
    _update_on_signal "$status"
}

# -----------------------------------------------------------------------------
# One runtime update at a time. The lock is a symlink beside the runtime whose
# target is the PID of the installer that holds it, so the lock and its owner
# appear in one step and a SIGKILL never leaves a lock without an owner.
# -----------------------------------------------------------------------------

# Take the update lock in directory $1, or say why not and fail.
_update_lock() {
    local lock="$1/.cortado-update.lock" holder made attempt
    for attempt in 1 2 3; do
        if [ -e "$lock" ] && [ ! -L "$lock" ]; then
            print_error "$lock is not a Cortado update lock. If no update is running, remove it and run the update again."
            return 1
        fi
        made=false
        _UPD_DEFER=true
        if ln -sn -- "${_UPD_OWNER:-$$}" "$lock" 2>/dev/null; then
            _UPD_LOCK="$lock"
            made=true
        fi
        _UPD_DEFER=false
        _update_take_signal
        [ "$made" = false ] || return 0
        # Gone already: its holder finished, so try again.
        [ -L "$lock" ] || continue
        # Released since the check above: try again.
        holder=$(readlink "$lock" 2>/dev/null) || continue
        case "$holder" in
            ''|0*|*[!0-9]*)
                print_error "The update lock at $lock does not name an installer process. If no update is running, remove it and run the update again."
                return 1
                ;;
        esac
        if kill -0 "$holder" 2>/dev/null; then
            print_error "Another Cortado update (process $holder) is changing the runtime. Wait for it to finish. If no update is running, remove $lock and run the update again."
            return 1
        fi
        _update_break_stale_lock "$lock" "$holder"
    done
    print_error "Could not take the update lock at $lock."
    return 1
}

# Remove the lock at $1 only while it names the exited installer $2. It is
# renamed aside first, so of two installers breaking it only one removes it,
# and a lock that a running update has taken since is handed back. Signals
# wait until the lock is back, so one never strands it aside.
_update_break_stale_lock() {
    local lock="$1" stale="$2" aside="$1.$$" taken
    _UPD_DEFER=true
    if mv -- "$lock" "$aside" 2>/dev/null; then
        taken=$(readlink "$aside" 2>/dev/null)
        if [ "$taken" != "$stale" ]; then
            ln -sn -- "$taken" "$lock" 2>/dev/null
        fi
        rm -f -- "$aside"
    fi
    _UPD_DEFER=false
    _update_take_signal
}

# With the lock held: when no runtime is at $1, put back the newest runtime an
# interrupted update moved aside, so its cortado.conf and other files carry
# over as usual. Staging and empty leftovers only hold copies and are removed;
# any other moved-aside runtime is kept and named, never deleted.
_update_recover_runtime() {
    local dest="$1" parent="${1%/*}" dir newest=""
    if [ ! -e "$dest" ] && [ ! -L "$dest" ]; then
        for dir in "$parent"/.cortado-previous.*; do
            [ ! -L "$dir" ] && [ -d "$dir/runtime" ] && [ ! -L "$dir/runtime" ] || continue
            if [ -z "$newest" ] || [ "$dir" -nt "$newest" ]; then
                newest="$dir"
            fi
        done
        if [ -n "$newest" ]; then
            if ! mv -- "$newest/runtime" "$dest"; then
                print_error "Could not restore the Cortado runtime that an interrupted update left at $newest/runtime. Move it back to $dest to recover it and its cortado.conf."
                return 1
            fi
            print_warning "Recovered the Cortado runtime and its cortado.conf that an interrupted update left at $newest/runtime."
        fi
    fi
    for dir in "$parent"/.cortado-runtime.*; do
        # _update_remove_tree refuses a symlink.
        [ -d "$dir" ] || continue
        _update_remove_tree "$dir"
    done
    # A SIGKILL while a stale lock was set aside leaves it as
    # .cortado-update.lock.<pid>; remove it once that installer has exited.
    for dir in "$parent"/.cortado-update.lock.*; do
        [ -L "$dir" ] || continue
        case "${dir##*.}" in
            ''|0*|*[!0-9]*) continue ;;
        esac
        kill -0 "${dir##*.}" 2>/dev/null || rm -f -- "$dir"
    done
    for dir in "$parent"/.cortado-previous.*; do
        [ ! -L "$dir" ] && [ -d "$dir" ] || continue
        rmdir -- "$dir" 2>/dev/null && continue
        [ -L "$dir/runtime" ] || [ ! -d "$dir/runtime" ] || dir="$dir/runtime"
        print_warning "An interrupted update left an earlier Cortado runtime at $dir. Cortado does not use it. Copy what you need from it, such as cortado.conf, then remove it."
    done
}

_publish_release_archive() {
    local tag="$1" refresh="${2:-false}" extract_dir rc=1
    _update_begin
    if ! _update_mktemp_dir _UPD_TMP "${TMPDIR:-/tmp}/cortado-update.XXXXXX"; then
        _update_take_signal
        print_error "Could not create a temporary directory for the update."
        _update_end
        return 1
    fi
    _update_take_signal

    extract_dir="$_UPD_TMP/Cortado-${tag#v}"
    if _stage_release_archive "$tag" "$_UPD_TMP" "$extract_dir"; then
        if ! _update_mktemp_dir _UPD_BACKUP "$SCRIPT_DIR.backup.XXXXXX"; then
            _update_take_signal
            print_error "Could not create a source backup in the parent of $SCRIPT_DIR."
        elif _update_take_signal && ! cp -R "$SCRIPT_DIR/." "$_UPD_BACKUP/"; then
            print_error "Could not back up the source to $_UPD_BACKUP."
        else
            _UPD_BACKUP_DONE=true
            if ! _copy_staged_release "$extract_dir"; then
                print_error "Could not copy the release to $SCRIPT_DIR. The source backup is at $_UPD_BACKUP."
                # Keep the completed backup for recovery.
                _UPD_BACKUP=""
            else
                # Mark the backup removable before deleting it, so a signal
                # part-way through removes the rest.
                _UPD_BACKUP_DONE=false
                _update_remove_tree "$_UPD_BACKUP"
                _UPD_BACKUP=""
                rc=0
                # Build the runtime from the verified tree, not the overlaid source.
                if [ "$refresh" = true ] && ! _refresh_managed_runtime "$tag" "$extract_dir"; then
                    rc=1
                fi
            fi
        fi
    fi

    _update_end
    return "$rc"
}

# Stage the exact bytes of release $1 below $2 and set REPLY to the tree.
# A Git checkout reads the tag itself, never its working tree; any other
# source downloads and verifies the published archive.
_stage_release_tree() {
    local tag="$1" dir="$2" tree release_ver
    tree="$dir/Cortado-${tag#v}"
    if [ -d "$SCRIPT_DIR/.git" ]; then
        if ! _cortado_git -C "$SCRIPT_DIR" rev-parse -q --verify "refs/tags/$tag^{commit}" >/dev/null 2>&1; then
            _cortado_git -C "$SCRIPT_DIR" fetch -q origin --tags --force >/dev/null 2>&1
        fi
        if ! { mkdir "$tree" &&
            _cortado_git -C "$SCRIPT_DIR" archive --format=tar -o "$dir/release.tar" "refs/tags/$tag" 2>/dev/null &&
            tar -xf "$dir/release.tar" -C "$tree"; }; then
            print_error "Could not read release $tag from the Git checkout at $SCRIPT_DIR."
            return 1
        fi
        if [ ! -f "$tree/cortado.sh" ] || [ ! -f "$tree/VERSION" ]; then
            print_error "Release $tag is missing essential files."
            return 1
        fi
        release_ver=$(tr -d '[:space:]' < "$tree/VERSION")
        if [ "$release_ver" != "${tag#v}" ]; then
            print_error "Release VERSION ($release_ver) does not match release ${tag#v}."
            return 1
        fi
    else
        _stage_release_archive "$tag" "$dir" "$tree" || return 1
    fi
    REPLY="$tree"
}

# Set REPLY to the runtime directory when settings.json runs exactly this
# installer's managed command; fail for a custom command or no settings.
# Only the config directory is resolved, never the runtime path itself:
# return 2 when that path is a symlink or something other than a directory.
_managed_runtime_dest() {
    local dest parent
    [ -f "$SETTINGS_FILE" ] || return 1
    parent=$(CDPATH='' cd -- "$CLAUDE_DIR" 2>/dev/null && pwd -P) || return 1
    dest="$parent/cortado"
    # shellcheck disable=SC2016 # $path is a jq variable.
    jq -e --arg path "$dest/cortado.sh" --arg configured "$CORTADO_DIR/cortado.sh" '
        .statusLine | select(.type == "command") | .command as $command
        | [$path, $configured, ($path | @sh), ($configured | @sh)] | index($command) != null
    ' "$SETTINGS_FILE" >/dev/null 2>&1 || return 1
    REPLY="$dest"
    if [ -L "$dest" ] || { [ -e "$dest" ] && [ ! -d "$dest" ]; }; then
        return 2
    fi
}

# Set REPLY to the mode for the runtime published at $1: its current mode
# without group or other write when it is a directory, else the umask default.
_runtime_mode() {
    local current=""
    if [ -d "$1" ]; then
        current=$(stat -c '%a' "$1" 2>/dev/null) || current=$(stat -f '%Lp' "$1" 2>/dev/null)
    fi
    case "$current" in
        ''|*[!0-7]*) REPLY=$(printf '%o' $(( 8#777 & ~8#$(umask) ))) ;;
        *) REPLY=$(printf '%o' $(( (8#$current & 8#777 & ~8#022) | 8#700 ))) ;;
    esac
}

# Publish release tree $1 (version $3) as the runtime at $2. The new runtime
# is assembled and validated beside $2, then swapped in with two renames; the
# working runtime is moved back if the swap fails or a signal arrives.
_publish_managed_runtime() {
    local tree="$1" dest="$2" version="$3" parent entry staged_version mode status
    parent="${dest%/*}"
    if [ -L "$dest" ] || { [ -e "$dest" ] && [ ! -d "$dest" ]; }; then
        print_error "Will not replace $dest: it is not a runtime directory."
        return 1
    fi
    _update_begin
    _UPD_RT_DEST="$dest"
    # Hold the lock before reading or moving anything beside the runtime.
    if ! _update_lock "$parent" || ! _update_recover_runtime "$dest"; then
        _update_end
        return 1
    fi
    if ! _update_mktemp_dir _UPD_RT_STAGE "$parent/.cortado-runtime.XXXXXX" ||
        ! _update_take_signal ||
        ! _update_mktemp_dir _UPD_RT_PREV "$parent/.cortado-previous.XXXXXX" ||
        ! _update_take_signal; then
        _update_take_signal
        print_error "Could not stage a runtime beside $dest."
        _update_end
        return 1
    fi
    if ! copy_runtime_files "$tree" "$_UPD_RT_STAGE"; then
        print_error "Could not copy release ${version} into the staged runtime."
        _update_end
        return 1
    fi
    # Carry over everything the release does not own, such as cortado.conf.
    if [ -d "$dest" ] && { [ ! -r "$dest" ] || [ ! -x "$dest" ]; }; then
        print_error "Could not read the current runtime at $dest, so its files cannot be carried over."
        _update_end
        return 1
    fi
    if [ -d "$dest" ]; then
        for entry in "$dest"/* "$dest"/.[!.]* "$dest"/..?*; do
            [ -e "$entry" ] || [ -L "$entry" ] || continue
            case "${entry##*/}" in
                cortado.sh|install.sh|VERSION|modules|lib) continue ;;
            esac
            if ! cp -pR "$entry" "$_UPD_RT_STAGE/"; then
                print_error "Could not carry ${entry##*/} over to the staged runtime."
                _update_end
                return 1
            fi
        done
    fi
    staged_version=""
    if [ -f "$_UPD_RT_STAGE/VERSION" ]; then
        staged_version=$(tr -d '[:space:]' < "$_UPD_RT_STAGE/VERSION")
    fi
    _runtime_mode "$dest"
    mode="$REPLY"
    if [ ! -x "$_UPD_RT_STAGE/cortado.sh" ] || [ ! -f "$_UPD_RT_STAGE/lib/config-tui.sh" ] ||
        [ "$staged_version" != "$version" ] ||
        ! chmod "$mode" "$_UPD_RT_STAGE" || ! chmod -R go-w "$_UPD_RT_STAGE"; then
        print_error "The staged runtime for release ${version} is incomplete."
        _update_end
        return 1
    fi
    if [ -e "$dest" ] && ! mv -- "$dest" "$_UPD_RT_PREV/runtime"; then
        print_error "Could not move the current runtime at $dest aside."
        _update_end
        return 1
    fi
    # Record the publish together with the rename, so cleanup never restores
    # over (or deletes the old runtime before) a half-recorded publish.
    _UPD_DEFER=true
    status=0
    mv -- "$_UPD_RT_STAGE" "$dest" || status=$?
    if [ "$status" -eq 0 ]; then
        _UPD_RT_PUBLISHED=true
        _UPD_RT_STAGE=""
    fi
    _UPD_DEFER=false
    if [ "$status" -ne 0 ]; then
        print_error "Could not publish the staged runtime at $dest."
        _update_end
        return 1
    fi
    _update_end
}

# Refresh only the runtime managed by this installer to release $1, from the
# staged release tree $2 when the caller has one. Preserves its config and
# the statusLine command that Claude Code already uses.
_refresh_managed_runtime() {
    local tag="$1" tree="${2:-}" dest source_dir target installed_version="" rc=1 status=0
    _UPD_REFRESHED=false
    _managed_runtime_dest || status=$?
    case "$status" in
        0|2) dest="$REPLY" ;;
        *) return 0 ;;
    esac
    source_dir=$(CDPATH='' cd -- "$SCRIPT_DIR" && pwd -P) || return 1
    if [ "$status" -eq 2 ]; then
        # A link to this source clone or to Homebrew is used in place, as before.
        if [ -L "$dest" ] && target=$(CDPATH='' cd -- "$dest" 2>/dev/null && pwd -P) &&
            { [ "$target" = "$source_dir" ] || _is_homebrew_prefix "$target"; }; then
            return 0
        fi
        if [ -L "$dest" ]; then
            print_error "$CORTADO_DIR is a symbolic link. Cortado will not replace it or what it points to; update that runtime yourself, or remove the link and run ./install.sh."
        else
            print_error "$CORTADO_DIR is not a directory. Cortado will not replace it; move it aside and run ./install.sh."
        fi
        return 1
    fi
    if [ "$source_dir" = "$dest" ] || _is_homebrew_prefix "$dest"; then
        return 0
    fi
    if [ -f "$dest/VERSION" ]; then
        installed_version=$(tr -d '[:space:]' < "$dest/VERSION")
    fi
    # A current runtime is kept only when it holds every library this release
    # ships; the list comes from the release, so new libraries are covered too.
    if [ "$installed_version" = "${tag#v}" ] && [ -f "$dest/cortado.sh" ]; then
        local lib_file runtime_complete=true
        for lib_file in "${tree:-$source_dir}"/lib/*.sh; do
            [ -f "$dest/lib/${lib_file##*/}" ] || { runtime_complete=false; break; }
        done
        # So is the installer that `cortado update` runs.
        if [ -f "${tree:-$source_dir}/install.sh" ] && [ ! -f "$dest/install.sh" ]; then
            runtime_complete=false
        fi
        [ "$runtime_complete" = true ] && return 0
    fi

    _update_begin
    if [ -z "$tree" ]; then
        if ! _update_mktemp_dir _UPD_RUNTIME_TMP "${TMPDIR:-/tmp}/cortado-update.XXXXXX"; then
            _update_take_signal
            print_error "Could not create a temporary directory for the update."
            _update_end
            return 1
        fi
        _update_take_signal
        if _stage_release_tree "$tag" "$_UPD_RUNTIME_TMP"; then
            tree="$REPLY"
        fi
    fi
    if [ -n "$tree" ]; then
        if _publish_managed_runtime "$tree" "$dest" "${tag#v}"; then
            print_success "Refreshed the installed Cortado runtime at $dest"
            _UPD_REFRESHED=true
            rc=0
        else
            print_error "Could not refresh the installed Cortado runtime at $dest."
        fi
    fi
    _update_end
    return "$rc"
}

# True when this installer runs from the runtime it installs ($CLAUDE_DIR/cortado),
# as `cortado update` runs it. Sets REPLY to that runtime's physical path.
_installer_is_runtime() {
    local source_dir parent
    source_dir=$(CDPATH='' cd -- "$SCRIPT_DIR" 2>/dev/null && pwd -P) || return 1
    parent=$(CDPATH='' cd -- "$CLAUDE_DIR" 2>/dev/null && pwd -P) || return 1
    [ "$source_dir" = "${parent%/}/cortado" ] || return 1
    REPLY="$source_dir"
}

# Replace the installed runtime at $2, which this installer runs from, with
# verified release $1: staged, locked and swapped as a refresh is, carrying
# over cortado.conf and anything else the release does not own.
_update_installed_runtime() {
    local tag="$1" dest="$2" rc=1
    _update_begin
    if ! _update_mktemp_dir _UPD_RUNTIME_TMP "${TMPDIR:-/tmp}/cortado-update.XXXXXX"; then
        _update_take_signal
        print_error "Could not create a temporary directory for the update."
        _update_end
        return 1
    fi
    _update_take_signal
    if _stage_release_tree "$tag" "$_UPD_RUNTIME_TMP"; then
        if _publish_managed_runtime "$REPLY" "$dest" "${tag#v}"; then
            rc=0
        else
            print_error "Could not update the installed Cortado runtime at $dest."
        fi
    fi
    _update_end
    return "$rc"
}

# --update and an update accepted from --check-update end with the managed
# runtime on the release. An update accepted before an install does not: the
# restarted installer replaces the runtime itself.
_update_refreshes_runtime() {
    case "$INSTALL_MODE" in
        update|check-update) return 0 ;;
    esac
    return 1
}

# Perform the update from the latest GitHub *release* tag (not unpinned main).
do_update() {
    print_info "Updating Cortado..."

    if _is_homebrew_prefix "$SCRIPT_DIR"; then
        print_error "This install is Homebrew-managed. Use: brew upgrade cortado"
        return 1
    fi

    if [ -z "$REMOTE_TAG" ]; then
        if ! check_remote_version; then
            print_error "Could not resolve the latest GitHub release."
            return 1
        fi
    fi

    local tag="$REMOTE_TAG"

    # Check if we're in a git repo
    if [ -d "$SCRIPT_DIR/.git" ]; then
        print_info "Checking out release $tag..."
        cd "$SCRIPT_DIR" || { print_error "Could not cd to $SCRIPT_DIR"; return 1; }

        _cortado_git stash -q 2>/dev/null
        if _cortado_git fetch origin --tags --force 2>/dev/null \
            && _cortado_git checkout -q "$tag" 2>/dev/null; then
            if _update_refreshes_runtime; then
                _refresh_managed_runtime "$tag" || return 1
            fi
            print_success "Updated to version $REMOTE_VERSION"
            echo ""
            print_info "Restarting installer with new version..."
            echo ""
            _reexec_installer "$@"
        else
            print_error "Could not check out $tag. Try: cd $SCRIPT_DIR && git fetch --tags && git checkout $tag"
            return 1
        fi
    else
        print_info "Downloading release $tag..."
        local refresh=false
        if _update_refreshes_runtime; then
            refresh=true
        fi
        if _installer_is_runtime; then
            # Run from the installed copy (cortado update): replace that copy
            # with the verified release as a whole, never by copying over it.
            _update_installed_runtime "$tag" "$REPLY" || return 1
        else
            _publish_release_archive "$tag" "$refresh" || return 1
        fi

        print_success "Updated to version ${tag#v}"
        echo ""
        print_info "Restarting installer with new version..."
        echo ""

        _reexec_installer "$@"
    fi
}
