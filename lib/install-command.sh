# shellcheck shell=bash
# install.sh sources this file; nothing else does. It uses install.sh's paths
# and print helpers, lib/platform.sh and, for an update, lib/install-update.sh.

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
