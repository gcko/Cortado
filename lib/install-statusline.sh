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
