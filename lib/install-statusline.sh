# shellcheck shell=bash
# install.sh sources this file; nothing else does. It finds, backs up, sets,
# restores and removes the statusLine, and prints what it did. The edits to
# settings.json are in lib/statusline-settings.sh, which cortado.sh shares.
# It uses install.sh's paths and print helpers.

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

# plan_backup: decide what this install does with the restore point. Set
# RESTORE_PLAN (statusline_restore_plan), BACKUP_SAVES to true when there is
# something to take a copy of, and BACKUP_LINE to the statusLine this saw.
plan_backup() {
    local older_files=false
    ! _older_files_unsaved || older_files=true
    BACKUP_LINE=$(current_statusline)
    statusline_restore_plan "$SETTINGS_FILE" "$BACKUP_MANIFEST" "$CLAUDE_DIR" "$older_files"
    RESTORE_PLAN="$REPLY"
    BACKUP_SAVES=true
    if [ ! -d "$CORTADO_DIR" ] && [ ! -f "$CLAUDE_DIR/cortado.sh" ]; then
        case "$STATUSLINE_SAVED:$STATUSLINE_KIND" in
            true:*|*:none|*:unreadable) BACKUP_SAVES=false ;;
        esac
    fi
}

# Print the statusLine in settings.json as JSON; nothing when it cannot be read.
current_statusline() {
    [ ! -f "$SETTINGS_FILE" ] || jq -c '.statusLine' "$SETTINGS_FILE" 2>/dev/null
}

# True when installing replaces a file or directory that a restore would put back
# and the restore point does not hold as it is now. One it holds may be what an
# interrupted install had not got to yet, so it must not become all there is.
_older_files_unsaved() {
    local path backup
    for path in "$CORTADO_DIR" "$CLAUDE_DIR/cortado.sh"; do
        if [ "$path" = "$CORTADO_DIR" ]; then
            statusline_restores_dir "$SETTINGS_FILE" statusLine "$CLAUDE_DIR" "$path" || continue
        elif [ ! -f "$path" ]; then
            continue
        fi
        [ -f "$BACKUP_MANIFEST" ] || return 0
        backup=$(jq -r --arg path "$path" '.files[] | select(.original == $path) | .backup' "$BACKUP_MANIFEST" 2>/dev/null)
        diff -r -- "$backup" "$path" >/dev/null 2>&1 || return 0
    done
    return 1
}

# True when the restore point holds something a restore would put back.
backup_restores_something() {
    statusline_backup_readable "$BACKUP_MANIFEST" &&
        ! statusline_backup_overwritten "$BACKUP_MANIFEST" "$CLAUDE_DIR" &&
        jq -e '.settings_statusline != null or (.files | length > 0)' "$BACKUP_MANIFEST" >/dev/null 2>&1
}

# Say, before anything is asked, what installing does to the statusline there is.
explain_backup_plan() {
    if [ "$RESTORE_PLAN" = save ]; then
        echo -e "${YELLOW}${BOLD}WARNING:${NC} Installing will overwrite your existing statusline."
        echo -e "Your current statusline will be ${GREEN}backed up${NC} and can be ${GREEN}restored${NC}."
        return
    fi
    echo -e "${YELLOW}${BOLD}WARNING:${NC} Installing will replace what is there now."
    if backup_restores_something; then
        echo -e "The statusline backed up earlier is kept and can still be ${GREEN}restored${NC}."
    elif [ -e "$BACKUP_MANIFEST" ] && ! statusline_backup_readable "$BACKUP_MANIFEST"; then
        printf 'The backup in %s could not be read. It is left as it is.\n' "$BACKUP_MANIFEST"
    else
        echo "There is no earlier statusline to restore."
    fi
    if [ "$BACKUP_SAVES" = true ]; then
        printf 'A copy of what is there now will be kept in %s.\n' "$BACKUP_DIR"
    fi
}

# backup_existing_statusline <snapshot>: copy the statusLine and the files that
# installing replaces into <snapshot> (statusline_snapshot), and say which of
# them a restore puts back.
backup_existing_statusline() {
    local item
    print_info "Backing up existing statusline configuration..."
    statusline_snapshot "$SETTINGS_FILE" "$CLAUDE_DIR" "$1" true || return 1
    jq -r '(.settings_statusline | values | "statusLine config from settings.json"), .files[].original' "$1/manifest.json" |
        while IFS= read -r item; do print_success "Backed up $item"; done
}

# uninstall_kind <overwritten>: set REPLY to the kind of the current statusLine
# (statusline_kind), or to script when it is a script of the user's own that calls
# the installed copy, and the backup holds a line from before it to put back.
uninstall_kind() {
    if [ "$1" = false ] && statusline_backup_readable "$BACKUP_MANIFEST" &&
        jq -es '.[0].settings_statusline != null and .[0].settings_statusline != .[1].statusLine' \
            "$BACKUP_MANIFEST" "$SETTINGS_FILE" >/dev/null 2>&1 &&
        statusline_script_calls_copy "$SETTINGS_FILE" statusLine "$CLAUDE_DIR"; then
        REPLY=script
    else
        statusline_kind "$SETTINGS_FILE"
    fi
}

# Print the user's own scripts that call the installed copy, whose statusLine is
# the current one or was replaced since the backup was made, by a reinstall that
# kept it. Ask while that copy is there.
scripts_around_copy() {
    local saved
    {
        ! statusline_script_calls_copy "$SETTINGS_FILE" statusLine "$CLAUDE_DIR" || printf '%s\n' "$REPLY"
        for saved in "$BACKUP_DIR"/snapshot.*/manifest.json; do
            [ "$saved" -nt "$BACKUP_MANIFEST" ] || continue
            ! statusline_script_calls_copy "$saved" settings_statusline "$CLAUDE_DIR" || printf '%s\n' "$REPLY"
        done
    } | sort -u
}

# restore_from_backup <kind> <overwritten>: put back the files and the statusLine
# the backup holds, over a current statusLine of that kind (statusline_kind) that
# is not someone else's. In an <overwritten> one that line is Cortado's, so
# remove the current one instead. Fails when the saved statusLine was not put
# back, so the caller keeps the backup.
restore_from_backup() {
    if [ ! -f "$BACKUP_MANIFEST" ]; then
        print_error "No backup manifest found at $BACKUP_MANIFEST"
        print_info "Cannot restore - no previous statusline was backed up"
        return 1
    fi

    local current_kind="$1" overwritten="$2" manifest
    manifest=$(cat "$BACKUP_MANIFEST") || {
        print_error "Could not read backup manifest"
        return 1
    }

    if [ "$overwritten" = false ]; then
        local timestamp=$(printf '%s\n' "$manifest" | jq -r '.timestamp // "unknown"')
        print_info "Restoring previous statusline from backup..."
        echo ""
        print_info "Restoring from backup created at: $timestamp"
    fi

    # Restore files
    printf '%s\n' "$manifest" | jq -c '.files[]' 2>/dev/null | while read -r file_info; do
        local original=$(printf '%s\n' "$file_info" | jq -r '.original')
        local backup=$(printf '%s\n' "$file_info" | jq -r '.backup')
        local type=$(printf '%s\n' "$file_info" | jq -r '.type')

        if [ -e "$backup" ]; then
            if [ "$type" = "directory" ] &&
                ! statusline_restores_dir "$BACKUP_MANIFEST" settings_statusline "$CLAUDE_DIR" "$backup"; then
                # Releases up to 2.2.0 saved the copy they replaced.
                print_info "Did not put back a copy of Cortado. It is in $backup"
            elif [ "$type" = "directory" ] && [ -e "$original" ]; then
                # `cortado setup` saved it and replaced nothing, so this one is newer.
                print_info "Left $original as it is. The one saved earlier is in $backup"
            elif [ "$type" = "directory" ]; then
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

    if [ "$overwritten" = true ]; then
        remove_cortado_statusline "$current_kind" "Removed statusLine from settings.json"
        return
    fi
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
        statusline_kind "$BACKUP_MANIFEST" settings_statusline
        if [ "$REPLY" = mixed ]; then
            statusline_keep_reason mixed
            print_warning "Check the restored statusLine: $REPLY"
        fi
        return 0
    else
        print_warning "Could not restore statusLine config"
    fi
    if statusline_saved_note "$BACKUP_MANIFEST" "$SETTINGS_FILE"; then
        print_info "$REPLY"
    fi
    return 1
}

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

# Point settings.json at command $1 (lib/statusline-settings.sh does the work).
write_statusline_settings() {
    local message
    if ! message=$(statusline_settings_write "$CLAUDE_DIR" "$1"); then
        print_error "$message" >&2
        return 1
    fi
    print_success "$message settings.json"
}
