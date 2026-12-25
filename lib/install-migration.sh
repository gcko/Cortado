# shellcheck shell=bash
# install.sh sources this file; nothing else does. It uses install.sh's paths
# and print helpers, and lib/config-permissions.sh.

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
