#!/bin/bash
# ABOUTME: Exercise the command saved by the installer through sh, with a
# ABOUTME: sandboxed config, and verify backup and restore preserve it.

umask 077
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/assert.sh
. "$REPO_ROOT/tests/lib/assert.sh" indented-unquoted
# shellcheck source=tests/lib/sections.sh
. "$REPO_ROOT/tests/lib/sections.sh"

# Each section installs into its own config directories and spends its time
# running the installer, so a full run starts each one as its own copy of this
# suite in INSTALL_TEST_JOBS lanes (default 4), slowest first.
section="${INSTALL_TEST_SECTION:-all}"
if [ "$section" = all ]; then
    run_sections INSTALL_TEST_SECTION "${INSTALL_TEST_JOBS:-4}" "${BASH_SOURCE[0]}" \
        newer own own-kept own-calls own-works own-damaged first plan own-again faults-settings invalid reinstall faults-probe sample fresh generation restore backup publish
fi

TEST_BASE=$(mktemp -d) || exit 1
# The interrupted installs run in process groups of their own, so stop one here.
interrupted_group=""
trap '[ -z "$interrupted_group" ] || kill -KILL -- "-$interrupted_group" 2>/dev/null; rm -rf "$TEST_BASE"' EXIT
export HOME="$TEST_BASE/home"
export CORTADO_PATH_TEST="expanded"
mkdir -p "$HOME"
run_installer() {
    local config_dir="$1"
    shift
    local bash_options=()
    if [ "${INSTALLER_XPG_ECHO:-}" = "true" ]; then
        bash_options=(-O xpg_echo)
    fi
    CLAUDE_CONFIG_DIR="$config_dir" CACHE_DIR="$config_dir/cortado-cache" \
        /bin/bash "${bash_options[@]}" "${INSTALLER_TREE:-$REPO_ROOT}/install.sh" --skip-update-check --no-color --no-emoji "$@"
}

install_minimal() {
    local config_dir="$1"
    if ! run_installer "$config_dir" --minimal > "$TEST_BASE/install.log" 2>&1; then
        fail "install completes in ${config_dir##*/}"
        cat "$TEST_BASE/install.log"
        return 1
    fi
}

assert_statusline_runs() {
    local desc="$1" settings="$2" cmd output render_dir
    local payload='{"workspace":{"current_dir":"/"},"model":{"display_name":"Opus[1m]"},"context_window":{"context_window_size":200000,"current_usage":{"input_tokens":50000}}}'
    if ! cmd=$(jq -er '.statusLine.command' "$settings"); then
        fail "$desc (no saved command)"
        return
    fi
    render_dir=$(mktemp -d "$TEST_BASE/render.XXXXXX") || exit 1
    if output=$(cd / && printf '%s' "$payload" | CLAUDE_CONFIG_DIR="$render_dir" \
        CACHE_DIR="$render_dir/cortado-cache" TERMINAL_WIDTH=200 /bin/sh -c "$cmd" 2>"$render_dir/stderr"); then
        case "$output" in
            *"25%"*"MODEL: Opus[1m]"*)
                pass "$desc"
                return
                ;;
        esac
    fi
    fail "$desc"
    printf '    stdout: %s\n' "$output"
    if [ -s "$render_dir/stderr" ]; then
        printf '    stderr:\n'
        cat "$render_dir/stderr"
    fi
}

fresh_install() {
    local name="$1" config_dir="$TEST_BASE/$1"
    install_minimal "$config_dir"
    assert_eq "fresh install sets the statusLine type [$name]" "command" \
        "$(jq -r '.statusLine.type' "$config_dir/settings.json")"
    assert_statusline_runs "fresh install renders through sh [$name]" "$config_dir/settings.json"
}

quoted_home="$TEST_BASE/quote\"home"
mkdir -p "$quoted_home" || exit 1
old_settings='{"statusLine":{"type":"command","command":"old-command","padding":4},"other":true}'

if section_is fresh; then
    # The restore section installs 'with space' itself, then reinstalls over it.
    for name in "apostrophe's" 'double"quote' "literal\$CORTADO_PATH_TEST" 'literal`tick'; do
        fresh_install "$name"
    done

    relative_dir='rel space'
    if (cd "$TEST_BASE" && install_minimal "$relative_dir"); then
        assert_statusline_runs 'relative config saves a statusline command runnable from /' \
            "$TEST_BASE/$relative_dir/settings.json"
    else
        fail 'relative config installs successfully'
    fi

    launch_dir="$TEST_BASE/removable launch"
    mkdir "$launch_dir" || exit 1
    if (cd "$launch_dir" && install_minimal ../sibling-config); then
        rmdir "$launch_dir" || exit 1
        assert_statusline_runs 'sibling config command survives removal of the launch directory' \
            "$TEST_BASE/sibling-config/settings.json"
    else
        fail 'sibling config installs successfully'
    fi

    linked_config="$TEST_BASE/linked-config"
    physical_config="$TEST_BASE/physical-config"
    mkdir "$physical_config" || exit 1
    ln -s "$physical_config" "$linked_config" || exit 1
    if install_minimal "$linked_config"; then
        rm "$linked_config" || exit 1
        assert_statusline_runs 'saved command follows the physical directory after the config symlink is removed' \
            "$physical_config/settings.json"
    fi
fi

if section_is sample; then
    HOME="$quoted_home" install_minimal "$TEST_BASE/quoted home"
    assert_file_contains 'self-test renders the quoted HOME directory' 'DIR: quote"home' "$TEST_BASE/install.log"
    assert_file_contains 'self-test renders the sample model with a quoted HOME' 'MODEL: Test' "$TEST_BASE/install.log"
    assert_rc 'fresh install makes no backup folder' 1 test -e "$TEST_BASE/quoted home/.cortado-backup"
    assert_not_contains 'fresh install with no restore point has no backup publication warning' \
        'Could not replace the backup manifest' "$(cat "$TEST_BASE/install.log")"

    for display in full-path short-directory wrap narrow-truncation; do
        config_dir=$(mktemp -d "$TEST_BASE/$display.XXXXXX") || exit 1
        case "$display" in
            full-path) HOME="$quoted_home" DIRECTORY_SHOW_FULL_PATH=true install_minimal "$config_dir" ;;
            short-directory) HOME="$quoted_home" DIRECTORY_MAX_LENGTH=5 install_minimal "$config_dir" ;;
            wrap) LAYOUT_MODE=wrap install_minimal "$config_dir" ;;
            narrow-truncation) LAYOUT_MODE=truncate TERMINAL_WIDTH=25 install_minimal "$config_dir" ;;
        esac
        assert_file_contains "sample passes under $display display settings" 'Statusline test passed!' "$TEST_BASE/install.log"
    done

    error_name_home="$TEST_BASE/syntax error"
    mkdir "$error_name_home" || exit 1
    HOME="$error_name_home" install_minimal "$TEST_BASE/error name"
    assert_file_contains 'shell diagnostic words are allowed in the sample directory name' \
        'DIR: syntax error' "$TEST_BASE/install.log"

    config_dir="$TEST_BASE/directory-disabled"
    mkdir "$config_dir" || exit 1
    printf '%s\n' 'MODULE_DIRECTORY="false"' > "$config_dir/cortado.conf" || exit 1
    chmod 600 "$config_dir/cortado.conf" || exit 1
    install_minimal "$config_dir"
    assert_file_contains 'user config can hide the directory in the sample' 'MODEL: Test' "$TEST_BASE/install.log"
    assert_not_contains 'sample honors the disabled directory' 'DIR: home' "$(cat "$TEST_BASE/install.log")"

    project_home="$TEST_BASE/project-disabled"
    mkdir "$project_home" || exit 1
    printf '%s\n' 'MODULE_DIRECTORY="false"' > "$project_home/.cortado.conf" || exit 1
    chmod 600 "$project_home/.cortado.conf" || exit 1
    HOME="$project_home" install_minimal "$TEST_BASE/project-disabled-config"
    assert_file_contains 'directory verification tolerates a project-level disable' 'MODEL: Test' "$TEST_BASE/install.log"
    assert_not_contains 'sample honors the project-level disable' 'DIR: project-disabled' "$(cat "$TEST_BASE/install.log")"
fi

assert_install_failure() {
    local desc="$1" config_dir="$2" diagnostic="$3" output
    if output=$(run_installer "$config_dir" --minimal 2>&1); then
        fail "$desc exits non-zero"
    else
        pass "$desc exits non-zero"
    fi
    assert_contains "$desc explains the failure" "$diagnostic" "$output"
    assert_not_contains "$desc does not report a settings update" 'Updated settings.json' "$output"
    assert_not_contains "$desc does not report settings creation" 'Created settings.json' "$output"
    assert_not_contains "$desc does not report installation complete" 'Installation Complete!' "$output"
    case "$diagnostic" in
        *'Statusline test'*|*'statusline test'*)
            assert_not_contains "$desc does not approve the sample" 'Statusline test passed!' "$output"
            ;;
    esac
    assert_empty "$desc cleans up staged settings" "$(find "$config_dir" -name '.settings.*')"
}

# Inject failures at the tool boundary so the real installer handles the
# exit status, empty output or bad candidate file.
fault_bin="$TEST_BASE/fault-bin"
mkdir "$fault_bin" || exit 1
FAULT_REAL_JQ=$(type -P jq) || exit 1
FAULT_STAGE_DIR=$(mktemp -d "$TEST_BASE/stage-fault.XXXXXX") || exit 1
FAULT_ERRORS_FILE=$(mktemp "$TEST_BASE/errors-fault.XXXXXX") || exit 1
FAULT_BACKUP_DIR=$(mktemp -d "$TEST_BASE/backup-fault.XXXXXX") || exit 1
export FAULT_REAL_JQ FAULT_STAGE_DIR FAULT_ERRORS_FILE FAULT_BACKUP_DIR
cat > "$fault_bin/jq" <<'SH'
#!/bin/bash
case "$1 ${2:-} ${3:-}" in
    '-nc --arg dir')
        if [ "$INSTALLER_TEST_FAULT" = payload ]; then
            "$FAULT_REAL_JQ" "$@"
            exit 1
        fi
        ;;
    '-nr --arg path')
        if [ "$INSTALLER_TEST_FAULT" = quote ]; then
            "$FAULT_REAL_JQ" "$@"
            exit 1
        fi
        ;;
    '-s --arg command')
        case "$INSTALLER_TEST_FAULT" in
            incomplete) printf '%s\n' '{"other":true}'; exit 0 ;;
            wrong-command) printf '%s\n' '{"statusLine":{"type":"command","command":"other"}}'; exit 0 ;;
            wrong-type)
                exec "$FAULT_REAL_JQ" -n --arg command "$4" '{statusLine:{type:"other",command:$command}}'
                ;;
            multiple-candidates) "$FAULT_REAL_JQ" "$@"; exec "$FAULT_REAL_JQ" "$@" ;;
            writer) "$FAULT_REAL_JQ" "$@"; exit 1 ;;
        esac
        ;;
    '--argjson config '*)
        if [ "$INSTALLER_TEST_FAULT" = backup-statusline ]; then
            "$FAULT_REAL_JQ" "$@"
            exit 1
        fi
        ;;
    '--arg types '*)
        if [ "$INSTALLER_TEST_FAULT" = backup-manifest ]; then
            "$FAULT_REAL_JQ" "$@"
            exit 1
        fi
        ;;
esac
exec "$FAULT_REAL_JQ" "$@"
SH
cat > "$fault_bin/mv" <<'SH'
#!/bin/bash
# The installer's renames, by point: publish (the restore point), previous (the
# copy it replaces), promote (the new one), settings, and undo-* for a rollback.
# signal-<before|after>-<point> signals the process group there, and again when
# the installer moves the restore point back. FAULT_UNDO fails one rollback.
point=""
case "$*" in
    *'/replaced/manifest.json '*|*'/.cortado-backup/manifest.json '*) point=undo-publish ;;
    *'/snapshot.'*'/manifest.json '*) point=publish ;;
    *'/previous/cortado '*) point=undo-previous ;;
    *'/.cortado-install.'*'/previous/') point=previous ;;
    *'/.cortado-install.'*'/cortado '*) point=promote ;;
    *'/cortado '*'/.cortado-install.'*) point=undo-promote ;;
    *'/.settings.'*'/settings.json '*) point=settings ;;
esac
send_signal() {
    printf '%s\n' "$INSTALLER_TEST_FAULT" >> "$FAULT_SIGNAL_LOG"
    kill -"$FAULT_SIGNAL" 0
    sleep 1
}
[ "$point" != "${FAULT_UNDO:-none}" ] || exit 1
case "$INSTALLER_TEST_FAULT:$point" in
    signal-before-publish:publish|signal-before-settings:settings) send_signal ;;
    signal-after-"${point:-none}":*|signal-after-publish:undo-publish) /bin/mv "$@" || exit; send_signal; exit 0 ;;
    backup-publish:publish|promote:promote|rename:settings) exit 1 ;;
    rename-directory:settings) mkdir "$CLAUDE_CONFIG_DIR/settings.json" || exit 1 ;;
    backup-publish-directory:publish) mkdir "$CLAUDE_CONFIG_DIR/.cortado-backup/manifest.json" || exit 1 ;;
esac
exec /bin/mv "$@"
SH
cat > "$fault_bin/mkdir" <<'SH'
#!/bin/bash
case "$INSTALLER_TEST_FAULT:${2:-}" in
    backup-mkdir:*/.cortado-backup) /bin/mkdir "$@"; exit 1 ;;
    stage-mkdir:*/.cortado-install.*/previous) printf 'mkdir: no room for %s\n' "$1" >&2; exit 1 ;;
esac
exec /bin/mkdir "$@"
SH
cat > "$fault_bin/cp" <<'SH'
#!/bin/bash
case "$INSTALLER_TEST_FAULT:${!#}" in
    backup-modular:*/snapshot.*/cortado|backup-single:*/snapshot.*/cortado.sh)
        /bin/cp "$@"
        exit 1
        ;;
esac
exec /bin/cp "$@"
SH
cat > "$fault_bin/stat" <<'SH'
#!/bin/bash
case "$INSTALLER_TEST_FAULT:${3:-}" in
    config-metadata:*/cortado/cortado.conf) exit 1 ;;
esac
exec /usr/bin/stat "$@"
SH
cat > "$fault_bin/basename" <<'SH'
#!/bin/bash
case "$INSTALLER_TEST_FAULT" in
    empty-directory)
        if [ "${2:-}" = "$HOME" ]; then
            exit 0
        fi
        ;;
    expected-basename)
        if [ "$1" = -- ] && [ "${2:-}" = "$HOME" ]; then
            /usr/bin/basename "$@"
            exit 1
        fi
        ;;
esac
exec /usr/bin/basename "$@"
SH
cat > "$fault_bin/mktemp" <<'SH'
#!/bin/bash
if [ "$#" -eq 1 ] && [ "$1" = -d ]; then
    case "$INSTALLER_TEST_FAULT" in
        probe-temp) printf '%s\n' "$FAULT_PROBE_DIR"; exit 1 ;;
        probe-renderer|probe-mode) printf '%s\n' "$FAULT_PROBE_DIR"; exit 0 ;;
    esac
fi
case "${2:-}" in
    */.settings.*)
        if [ "$INSTALLER_TEST_FAULT" = stage ]; then
            printf '%s\n' "$FAULT_STAGE_DIR"
            exit 1
        fi
        ;;
    */.cortado-backup/snapshot.*)
        if [ "$INSTALLER_TEST_FAULT" = backup-temp ]; then
            printf '%s\n' "$FAULT_BACKUP_DIR"
            exit 1
        fi
        ;;
esac
case "$INSTALLER_TEST_FAULT:$1" in
    line-changes:*/cortado-test.*)
        printf '%s\n' '{"statusLine":{"type":"command","command":"changed-meanwhile"}}' > "$CLAUDE_CONFIG_DIR/settings.json"
        ;;
    diagnostic-temp:*/cortado-test.*) printf '%s\n' "$FAULT_ERRORS_FILE"; exit 1 ;;
    diagnostic-cleanup:*/cortado-test.*) printf '%s\n' "$FAULT_ERRORS_FILE"; exit 0 ;;
esac
exec /usr/bin/mktemp "$@"
SH
chmod +x "$fault_bin/"* || exit 1

# Bash reads this hook only in the fault cases below. Preserve valid output
# while failing the operation so each exit-status check has its own regression.
cat > "$TEST_BASE/fault-env" <<'SH'
case "$INSTALLER_TEST_FAULT" in
    directory|empty-directory)
        # A renderer whose directory module cannot read a name. The function is
        # read-only, so the module file cannot replace it.
        module_directory() {
            if [ "$INSTALLER_TEST_FAULT" = directory ]; then echo 'Dir: --'; else echo 'Dir: '; fi
        }
        readonly -f module_directory
        ;;
    generate|generate-header|missing-generated|symlink-generated)
        cat() {
            command cat "$@" || return
            if [ "$#" -eq 0 ] && [ -n "${config_file:-}" ]; then
                generator_calls=$(( ${generator_calls:-0} + 1 ))
                case "$INSTALLER_TEST_FAULT:$generator_calls" in
                    generate:2|generate-header:1) return 7 ;;
                    missing-generated:2) rm -f -- "$config_file" || return ;;
                    symlink-generated:2)
                        mv -- "$config_file" "$config_file.body" &&
                            ln -s cortado.conf.body "$config_file" || return
                        ;;
                esac
            fi
        }
        ;;
    generate-write)
        echo() {
            builtin echo "$@" || return
            if [ -n "${config_file:-}" ] && [ "$1" = '# Global Settings' ]; then return 7; fi
        }
        ;;
    physical-path)
        pwd() {
            builtin pwd "$@" || return
            case "${1:-}:$PWD" in -P:*/fault-physical-path) return 1 ;; esac
        }
        ;;
    probe-config)
        printf() {
            builtin printf "$@" || return
            [ "${2:-}" != 'MODULE_ORDER=directory' ]
        }
        ;;
    probe-renderer)
        if [ "$CLAUDE_CONFIG_DIR" = "$FAULT_PROBE_DIR" ]; then
            printf 'Dir: %s\n' "${HOME##*/}"
            exit 7
        fi
        ;;
    probe-mode)
        if [ "$CLAUDE_CONFIG_DIR" = "$FAULT_PROBE_DIR" ]; then
            LC_ALL=C ls -ld "$CLAUDE_CONFIG_DIR/cortado.conf" > "$FAULT_MODE_LOG"
        fi
        ;;
esac
SH

fault_case() {
    local fault="$1" config_dir="$TEST_BASE/fault-$1" diagnostic
    mkdir "$config_dir" || exit 1
    printf '%s\n' "$old_settings" > "$config_dir/settings.json" || exit 1
    cp "$config_dir/settings.json" "$TEST_BASE/previous-settings" || exit 1
    case "$fault" in
        stage) diagnostic='Could not stage settings.json' ;;
        writer) diagnostic='Could not prepare settings.json' ;;
        incomplete|wrong-command|wrong-type|multiple-candidates) diagnostic='Could not verify statusLine' ;;
        rename) diagnostic='Could not replace settings.json' ;;
        payload|quote) diagnostic='Could not prepare statusline test' ;;
        *directory|expected-basename|probe-*) diagnostic='Statusline test FAILED - sample directory missing' ;;
        physical-path) diagnostic='Could not resolve the installed directory' ;;
        diagnostic-temp) diagnostic='Could not capture statusline test diagnostics' ;;
    esac
    FAULT_PROBE_DIR=$(mktemp -d "$TEST_BASE/probe-fault.XXXXXX") || exit 1
    export FAULT_PROBE_DIR
    PATH="$fault_bin:$PATH" HOME="$quoted_home" INSTALLER_TEST_FAULT="$fault" \
        BASH_ENV="$TEST_BASE/fault-env" assert_install_failure "$fault failure" "$config_dir" "$diagnostic"
    assert_rc "$fault failure keeps original settings bytes" 0 cmp -s \
        "$TEST_BASE/previous-settings" "$config_dir/settings.json"
    # The line is still in settings.json, and may be another one by the next try.
    assert_rc "$fault failure leaves no backup folder" 1 test -e "$config_dir/.cortado-backup"
    if [ "$fault" = probe-renderer ]; then
        assert_rc 'failed directory probe cleans up its sandbox' 1 test -e "$FAULT_PROBE_DIR"
    fi
}

if section_is faults-settings; then
    for fault in stage writer incomplete wrong-command wrong-type multiple-candidates rename payload quote; do
        fault_case "$fault"
    done
fi

if section_is faults-probe; then
    for fault in directory empty-directory expected-basename probe-temp probe-config probe-renderer physical-path \
        diagnostic-temp; do
        fault_case "$fault"
    done
fi

if section_is invalid; then
    for invalid in empty whitespace null zero multiple; do
        case "$invalid" in
            empty) content='' ;;
            whitespace) content=$' \n\t' ;;
            null) content='null' ;;
            zero) content='0' ;;
            multiple) content=$'{}\n{}' ;;
        esac
        config_dir=$(mktemp -d "$TEST_BASE/invalid.XXXXXX") || exit 1
        printf '%s' "$content" > "$config_dir/settings.json" || exit 1
        cp "$config_dir/settings.json" "$TEST_BASE/previous-settings" || exit 1
        assert_install_failure "$invalid settings" "$config_dir" 'Could not prepare settings.json'
        assert_rc "$invalid settings stay byte-identical" 0 cmp -s \
            "$TEST_BASE/previous-settings" "$config_dir/settings.json"
    done

    config_dir="$TEST_BASE/dangling-settings"
    mkdir "$config_dir" || exit 1
    ln -s "$TEST_BASE/missing-settings.json" "$config_dir/settings.json" || exit 1
    assert_install_failure 'settings path with a missing symlink target' "$config_dir" 'Could not prepare settings.json'
    assert_eq 'failed install keeps the original settings symlink' "$TEST_BASE/missing-settings.json" \
        "$(readlink "$config_dir/settings.json")"

    config_dir="$TEST_BASE/fifo-settings"
    mkdir "$config_dir" || exit 1
    mkfifo "$config_dir/settings.json" || exit 1
    assert_install_failure 'settings path is a FIFO' "$config_dir" 'Could not prepare settings.json'
    assert_rc 'failed install keeps the original settings FIFO' 0 test -p "$config_dir/settings.json"

    config_dir="$TEST_BASE/read-only"
    mkdir -p "$config_dir/cortado" "$config_dir/.cortado-backup" || exit 1
    printf '%s\n' "$old_settings" > "$config_dir/settings.json" || exit 1
    cp "$config_dir/settings.json" "$TEST_BASE/previous-settings" || exit 1
    chmod 500 "$config_dir" || exit 1
    if [ ! -w "$config_dir" ]; then
        assert_install_failure 'read-only config directory' "$config_dir" 'Could not stage Cortado runtime'
        assert_rc 'read-only config keeps the original settings bytes' 0 cmp -s \
            "$TEST_BASE/previous-settings" "$config_dir/settings.json"
        assert_rc 'read-only config leaves no restore point' 1 test -e "$config_dir/.cortado-backup/manifest.json"
    else
        printf '  SKIP: current user can write to a chmod 500 directory\n'
    fi
    chmod 700 "$config_dir" || exit 1

    config_dir=$(mktemp -d "$TEST_BASE/rename-target.XXXXXX") || exit 1
    PATH="$fault_bin:$PATH" INSTALLER_TEST_FAULT=rename-directory \
        assert_install_failure 'directory appearing at the settings destination' "$config_dir" 'Could not replace settings.json'
    assert_rc 'rename fixture presents a directory at settings.json' 0 test -d "$config_dir/settings.json"
    assert_rc 'failed publication leaves no nested settings file' 1 test -e "$config_dir/settings.json/settings.json"

    config_dir=$(mktemp -d "$TEST_BASE/settings-mode.XXXXXX") || exit 1
    (umask 022; install_minimal "$config_dir")
    assert_match 'settings mode is 0600 under umask 022' '^-rw-------' \
        "$(LC_ALL=C ls -ld "$config_dir/settings.json")"

    FAULT_PROBE_DIR=$(mktemp -d "$TEST_BASE/probe-mode.XXXXXX") || exit 1
    FAULT_MODE_LOG="$TEST_BASE/probe-mode.log"
    export FAULT_PROBE_DIR FAULT_MODE_LOG
    config_dir=$(mktemp -d "$TEST_BASE/probe-driver.XXXXXX") || exit 1
    if (
        umask 002
        export CLAUDE_CONFIG_DIR="$config_dir" CACHE_DIR="$config_dir/cortado-cache"
        # shellcheck source=install.sh
        . "$REPO_ROOT/install.sh"
        payload=$(statusline_test_payload "$HOME") || exit 1
        PATH="$fault_bin:$PATH" INSTALLER_TEST_FAULT=probe-mode BASH_ENV="$TEST_BASE/fault-env" \
            test_statusline_directory "$REPO_ROOT/cortado.sh" "$payload" "$HOME"
    ); then
        pass 'directory probe works in isolation under umask 002'
    else
        fail 'directory probe works in isolation under umask 002'
    fi
    assert_match 'directory probe config mode is 0600 under umask 002' '^-rw-------' "$(cat "$FAULT_MODE_LOG")"
fi

if section_is backup; then
    for backup_fault in backup-mkdir backup-temp backup-statusline backup-modular \
        backup-single backup-manifest backup-publish backup-publish-directory; do
        config_dir="$TEST_BASE/$backup_fault"
        mkdir -p "$config_dir/cortado" || exit 1
        printf '%s\n' 'original modular payload' > "$config_dir/cortado/original" || exit 1
        printf '%s\n' 'original single-file payload' > "$config_dir/cortado.sh" || exit 1
        printf '%s\n' "$old_settings" > "$config_dir/settings.json" || exit 1
        cp "$config_dir/settings.json" "$TEST_BASE/previous-settings" || exit 1
        case "$backup_fault" in
            backup-mkdir|backup-temp) diagnostic='Could not stage a statusline backup' ;;
            backup-publish*) diagnostic='Could not save backup manifest' ;;
            *) diagnostic='Could not prepare a statusline backup' ;;
        esac
        PATH="$fault_bin:$PATH" INSTALLER_TEST_FAULT="$backup_fault" BASH_ENV="$TEST_BASE/fault-env" \
            assert_install_failure "$backup_fault failure before replacing runtime" "$config_dir" "$diagnostic"
        assert_rc "$backup_fault preserves settings bytes" 0 cmp -s \
            "$TEST_BASE/previous-settings" "$config_dir/settings.json"
        assert_file_contains "$backup_fault preserves the original modular payload" \
            'original modular payload' "$config_dir/cortado/original"
        assert_file_contains "$backup_fault preserves the original single payload" \
            'original single-file payload' "$config_dir/cortado.sh"
        if [ "$backup_fault" = backup-publish ]; then
            assert_rc 'a failed first backup publication leaves no backup folder' 1 test -e "$config_dir/.cortado-backup"
        elif [ "$backup_fault" = backup-publish-directory ]; then
            assert_rc 'failed first backup publication leaves no nested manifest' 1 test -e \
                "$config_dir/.cortado-backup/manifest.json/manifest.json"
        fi
    done
fi

if section_is reinstall; then
    config_dir="$TEST_BASE/failed-reinstall"
    settings="$config_dir/settings.json"
    manifest="$config_dir/.cortado-backup/manifest.json"
    mkdir -p "$config_dir/cortado" || exit 1
    printf '%s\n' 'original modular payload' > "$config_dir/cortado/original" || exit 1
    printf '%s\n' 'original single-file payload' > "$config_dir/cortado.sh" || exit 1
    printf '%s\n' '{"statusLine":{"type":"command","command":"original"}}' > "$settings" || exit 1
    install_minimal "$config_dir" || exit 1
    cp "$manifest" "$TEST_BASE/saved-manifest" || exit 1
    printf '\n# Later local edit\n' >> "$config_dir/cortado/cortado.conf" || exit 1
    cp "$config_dir/cortado/cortado.conf" "$TEST_BASE/previous-config" || exit 1
    cp "$settings" "$TEST_BASE/previous-settings" || exit 1
    fault_tree="$TEST_BASE/metadata-tree"
    mkdir -p "$fault_tree/lib" || exit 1
    cp "$REPO_ROOT/"{install.sh,cortado.sh,VERSION} "$fault_tree/" || exit 1
    ln -s "$REPO_ROOT/modules" "$fault_tree/modules" || exit 1
    # Link every other shipped library, so the copy installs like a checkout.
    for lib_file in "$REPO_ROOT"/lib/*.sh; do
        [ "${lib_file##*/}" = config-permissions.sh ] || ln -s "$lib_file" "$fault_tree/lib/" || exit 1
    done
    sed 's@/usr/bin/stat @command stat @g' "$REPO_ROOT/lib/config-permissions.sh" \
        > "$fault_tree/lib/config-permissions.sh" || exit 1
    PATH="$fault_bin:$PATH" INSTALLER_TEST_FAULT=config-metadata INSTALLER_TREE="$fault_tree" \
        assert_install_failure 'unreadable replacement config metadata' "$config_dir" 'refusing to source config'
    assert_rc 'validation failure keeps the active config bytes' 0 cmp -s \
        "$TEST_BASE/previous-config" "$config_dir/cortado/cortado.conf"
    assert_rc 'validation failure keeps the settings bytes' 0 cmp -s "$TEST_BASE/previous-settings" "$settings"
    assert_rc 'validation failure keeps the published restore manifest' 0 cmp -s "$TEST_BASE/saved-manifest" "$manifest"
    assert_statusline_runs 'the old command still renders after validation failure' "$settings"

    printf '%s\n' 'later single-file payload' > "$config_dir/cortado.sh" || exit 1
    for fault in empty rename promote; do
        if [ "$fault" = empty ]; then
            : > "$settings"
            diagnostic='Could not prepare settings.json'
        else
            printf '%s\n' '{"statusLine":{"type":"command","command":"second"}}' > "$settings"
            if [ "$fault" = rename ]; then
                diagnostic='Could not replace settings.json'
            else
                diagnostic='Could not install the staged runtime'
            fi
        fi
        cp "$settings" "$TEST_BASE/previous-settings" || exit 1
        PATH="$fault_bin:$PATH" INSTALLER_TEST_FAULT="$fault" \
            assert_install_failure "$fault reinstall" "$config_dir" "$diagnostic"
        assert_rc "$fault reinstall keeps settings bytes" 0 cmp -s "$TEST_BASE/previous-settings" "$settings"
        assert_rc "$fault reinstall keeps the original restore manifest bytes" 0 cmp -s \
            "$TEST_BASE/saved-manifest" "$manifest"
        assert_rc "$fault reinstall restores the active config bytes" 0 cmp -s \
            "$TEST_BASE/previous-config" "$config_dir/cortado/cortado.conf"
        assert_file_contains "$fault reinstall preserves the later single-file payload" \
            'later single-file payload' "$config_dir/cortado.sh"
        assert_eq "$fault reinstall keeps only the published backup generation" 1 \
            "$(find "$config_dir/.cortado-backup" -type d -name 'snapshot.*' | wc -l | tr -d ' ')"
    done
    # Uninstall restores only over Cortado's own line.
    jq -n --arg path "$config_dir/cortado/cortado.sh" \
        '{statusLine: {type: "command", command: ($path | @sh)}}' > "$settings" || exit 1
    printf '1\nn\n' | run_installer "$config_dir" --uninstall > "$TEST_BASE/uninstall.log" 2>&1
    assert_eq 'restore after failed reinstalls recovers the original command' original \
        "$(jq -r '.statusLine.command' "$settings")"
    assert_file_contains 'restore after failed reinstalls recovers the original modular file' \
        'original modular payload' "$config_dir/cortado/original"
    assert_file_contains 'restore after failed reinstalls recovers the original single file' \
        'original single-file payload' "$config_dir/cortado.sh"
fi

# interrupted <signal> <point>: send the installer's whole process group a signal
# at a rename, as Ctrl-C, a closing terminal or a crash would.
export FAULT_SIGNAL_LOG="$TEST_BASE/signal.log"
interrupted() {
    local tries=0
    PATH="$fault_bin:$PATH" INSTALLER_TEST_FAULT="signal-$2" FAULT_SIGNAL="$1" \
        CLAUDE_CONFIG_DIR="$config_dir" CACHE_DIR="$config_dir/cortado-cache" \
        perl -e 'setpgrp(0, 0); alarm 60; exec @ARGV' /bin/bash "$REPO_ROOT/install.sh" \
        --skip-update-check --no-color --no-emoji --minimal > "$TEST_BASE/install.log" 2>&1 &
    interrupted_group=$!
    wait "$interrupted_group" 2>/dev/null
    # The shell that undoes the install outlives the one that started it.
    while kill -0 -- "-$interrupted_group" 2>/dev/null && [ "$tries" -lt 200 ]; do
        sleep 0.1
        tries=$((tries + 1))
    done
    [ "$tries" -ge 200 ] || interrupted_group=""
    assert_not_contains "$1 $2 stops the install" 'Installation Complete!' "$(cat "$TEST_BASE/install.log")"
    assert_file_contains "$1 $2 reached its point" "signal-$2" "$FAULT_SIGNAL_LOG"
    : > "$FAULT_SIGNAL_LOG"
}

# uninstall_as <answers>: uninstall from $config_dir, with the output in uninstall.log.
uninstall_as() { printf '%b' "$1" | run_installer "$config_dir" --uninstall > "$TEST_BASE/uninstall.log" 2>&1; }

if section_is newer; then
    # A line set since the first install replaces the restore point. Each case
    # stops that install at one point, starting from the same directory.
    config_dir="$TEST_BASE/newer"
    settings="$config_dir/settings.json"
    manifest="$config_dir/.cortado-backup/manifest.json"
    newer='{"type":"command","command":"newer-command","padding":2}'
    mkdir "$config_dir" || exit 1
    printf '%s\n' "$old_settings" > "$settings" || exit 1
    install_minimal "$config_dir" || exit 1
    jq --argjson line "$newer" '.statusLine = $line' "$settings" > "$TEST_BASE/new.json" &&
        mv "$TEST_BASE/new.json" "$settings" || exit 1
    printf '# my edit\n' >> "$config_dir/cortado/cortado.conf" || exit 1
    cp -pR "$config_dir" "$TEST_BASE/newer.saved" || exit 1

    start_over() { rm -rf "$config_dir" && cp -pR "$TEST_BASE/newer.saved" "$config_dir" || exit 1; }
    # The render cache is not the installer's to keep.
    assert_unchanged() {
        assert_empty "$1 changes nothing" "$(diff -r -x cortado-cache "$TEST_BASE/newer.saved" "$config_dir" 2>&1)"
    }
    saved_lines() {
        find "$config_dir/.cortado-backup" -name '*manifest.json' ! -path '*/replaced/*' \
            -exec jq -r .settings_statusline.command {} \; | sort | tr '\n' ' '
    }

    for fault in stage-mkdir backup-publish rename promote; do
        start_over
        case "$fault" in
            stage-mkdir) diagnostic='mkdir: no room' ;;
            backup-publish) diagnostic='Could not save backup manifest' ;;
            rename) diagnostic='Could not replace settings.json' ;;
            promote) diagnostic='Could not install the staged runtime' ;;
        esac
        PATH="$fault_bin:$PATH" INSTALLER_TEST_FAULT="$fault" \
            assert_install_failure "$fault with a newer line" "$config_dir" "$diagnostic"
        assert_unchanged "$fault with a newer line"
    done

    # A line set while the installer works was never backed up, so it stays.
    start_over
    PATH="$fault_bin:$PATH" INSTALLER_TEST_FAULT=line-changes \
        assert_install_failure 'a line that changes during the install' "$config_dir" 'changed during the install'
    assert_eq 'a line that changes during the install stays' changed-meanwhile "$(jq -r .statusLine.command "$settings")"
    assert_rc 'a line that changes during the install leaves the restore point' 0 cmp -s \
        "$TEST_BASE/newer.saved/.cortado-backup/manifest.json" "$manifest"

    for signal in TERM KILL; do
        for point in before-publish after-publish after-previous after-promote before-settings after-settings; do
            start_over
            interrupted "$signal" "$point"
            assert_contains "$signal $point: the first line is on disk" old-command "$(saved_lines)"
            if [ "$point" = after-settings ]; then
                assert_contains "$signal $point: settings.json runs Cortado" cortado.sh "$(jq -r .statusLine.command "$settings")"
                assert_rc "$signal $point: the copy it runs is there" 0 test -x "$config_dir/cortado/cortado.sh"
                assert_eq "$signal $point: the newer line is the restore point" newer-command \
                    "$(jq -r .settings_statusline.command "$manifest")"
                assert_not_contains "$signal $point: nothing is rolled back" 'Could not' "$(cat "$TEST_BASE/install.log")"
            else
                assert_rc "$signal $point: settings.json is unchanged" 0 cmp -s "$TEST_BASE/newer.saved/settings.json" "$settings"
                [ "$signal" = KILL ] || { assert_unchanged "$signal $point"; continue; }
            fi
            # Whatever was left behind, installing and uninstalling works as usual.
            install_minimal "$config_dir"
            assert_contains "$signal $point, then an install: the first line is on disk" old-command "$(saved_lines)"
            uninstall_as '1\nn\n'
            assert_eq "$signal $point, then an install: uninstall restores the newer line" "$newer" \
                "$(jq -c .statusLine "$settings")"
        done
    done

    # A rollback that fails too deletes nothing it could not put back.
    for undo in undo-publish undo-promote undo-previous; do
        start_over
        case "$undo" in
            undo-publish) diagnostic='Could not undo the new backup' ;;
            undo-promote) diagnostic='Could not roll back the new runtime' ;;
            undo-previous) diagnostic='Could not restore' ;;
        esac
        PATH="$fault_bin:$PATH" INSTALLER_TEST_FAULT=rename FAULT_UNDO="$undo" \
            assert_install_failure "a failed $undo" "$config_dir" "$diagnostic"
        assert_contains "a failed $undo: the first line is on disk" old-command "$(saved_lines)"
        assert_rc "a failed $undo: the newer line is still set" 0 cmp -s "$TEST_BASE/newer.saved/settings.json" "$settings"
        assert_contains "a failed $undo: the copy it replaced is on disk" cortado.conf \
            "$(grep -rlx '# my edit' "$config_dir")"
        # The new restore point goes only once the files it lists are back.
        assert_eq "a failed $undo: the newer line stays the one to restore" newer-command \
            "$(jq -r .settings_statusline.command "$manifest")"
    done

    # With no restore point there is no backup folder to leave behind either.
    start_over
    rm -r "$config_dir/.cortado-backup" || exit 1
    jq -n --arg path "$config_dir/cortado/cortado.sh" '{statusLine: {type: "command", command: $path}}' > "$settings"
    PATH="$fault_bin:$PATH" INSTALLER_TEST_FAULT=rename \
        assert_install_failure 'a reinstall with nothing to restore' "$config_dir" 'Could not replace settings.json'
    assert_rc 'a failed reinstall with nothing to restore leaves no backup folder' 1 test -e "$config_dir/.cortado-backup"

    # What may be at the restore point's path instead of a backup from here.
    for shape in garbage linked dangling; do
        start_over
        elsewhere="$TEST_BASE/elsewhere-$shape.json"
        case "$shape" in
            garbage) printf 'garbage\n' > "$manifest" ;;
            linked) mv "$manifest" "$elsewhere" && ln -s "$elsewhere" "$manifest" || exit 1 ;;
            dangling) rm "$manifest" && ln -s "$elsewhere" "$manifest" || exit 1 ;;
        esac
        before=$(cat "$elsewhere" 2>/dev/null)
        cp -pR "$config_dir" "$TEST_BASE/before-$shape" || exit 1
        PATH="$fault_bin:$PATH" INSTALLER_TEST_FAULT=rename \
            assert_install_failure "a $shape restore point, settings not written" "$config_dir" 'Could not replace settings.json'
        assert_empty "a $shape restore point goes back as it was" \
            "$(diff -r -x cortado-cache "$TEST_BASE/before-$shape/.cortado-backup" "$config_dir/.cortado-backup" 2>&1 |
                grep -v 'No such file')"
        assert_eq "a $shape restore point goes back as the link or file it was" \
            "$(readlink "$TEST_BASE/before-$shape/.cortado-backup/manifest.json")" "$(readlink "$manifest")"
        install_minimal "$config_dir"
        assert_eq "a $shape restore point: the newer line is saved" newer-command \
            "$(jq -r .settings_statusline.command "$manifest")"
        assert_rc "a $shape restore point: the new one is a file here" 1 test -L "$manifest"
        assert_empty "a $shape restore point: no working copy is left" "$(find "$config_dir/.cortado-backup" -name replaced)"
        assert_eq "a $shape restore point: nothing is written where the link leads" "$before" "$(cat "$elsewhere" 2>/dev/null)"
        case "$shape" in
            garbage) assert_eq 'a garbage restore point is kept beside the new one' garbage \
                "$(cat "$config_dir"/.cortado-backup/snapshot.*/earlier-manifest.json)" ;;
            linked) assert_contains 'a linked restore point is kept readable' old-command "$(saved_lines)" ;;
        esac
    done
    start_over
    printf 'garbage\n' > "$manifest"
    jq -n --arg path "$config_dir/cortado/cortado.sh" '{statusLine: {type: "command", command: $path}}' > "$settings"
    install_minimal "$config_dir"
    assert_eq "an unreadable restore point is left alone when the line is Cortado's" garbage "$(cat "$manifest")"
    assert_file_contains 'the installer says it could not read the restore point' 'could not be read' "$TEST_BASE/install.log"
    assert_not_contains 'the installer does not promise a restore from it' 'still backed up' "$(cat "$TEST_BASE/install.log")"
    printf '#!/bin/sh\necho older\n' > "$config_dir/cortado.sh" || exit 1
    jq -n --arg path "$config_dir/cortado.sh" '{statusLine: {type: "command", command: $path}}' > "$settings"
    install_minimal "$config_dir"
    assert_eq 'an unreadable restore point gives way to an older single-file line' "$config_dir/cortado.sh" \
        "$(jq -r .settings_statusline.command "$manifest" 2>/dev/null)"
fi

if section_is first; then
    # A first install over a hand-made script, its directory and the line that runs
    # it, stopped at each rename.
    config_dir="$TEST_BASE/first"
    settings="$config_dir/settings.json"
    mkdir -p "$config_dir/cortado" || exit 1
    printf '#!/bin/sh\necho mine\n' | tee "$config_dir/cortado.sh" > "$config_dir/cortado/cortado.sh"
    printf 'my notes\n' > "$config_dir/cortado/notes"
    chmod +x "$config_dir/cortado.sh" "$config_dir/cortado/cortado.sh" || exit 1
    set_first_line() { jq -n --arg c "$1" '{statusLine: {type: "command", command: $c}, other: true}' > "$settings"; }
    # What a stopped install leaves beside the user's files is not compared.
    assert_as_before() {
        assert_empty "$1" "$(diff -r -x cortado-cache -x .cortado-backup -x '.cortado-install.*' -x '.settings.*' -x .cortado-update.lock \
            "$TEST_BASE/first.saved" "$config_dir" 2>&1)"
    }
    for line in single directory; do
        case "$line" in
            single) set_first_line "$config_dir/cortado.sh" ;;
            directory) set_first_line "$config_dir/cortado/cortado.sh" ;;
        esac
        rm -rf "$TEST_BASE/first.saved" && cp -pR "$config_dir" "$TEST_BASE/first.saved" || exit 1
        for point in before-publish after-publish after-previous after-promote after-settings; do
            interrupted KILL "$point"
            install_minimal "$config_dir"
            uninstall_as '1\nn\n'
            assert_as_before "a first install killed $point ($line), then another: uninstall restores everything"
            rm -rf "$config_dir" && cp -pR "$TEST_BASE/first.saved" "$config_dir" || exit 1
        done
    done
    for point in after-promote before-settings; do
        interrupted TERM "$point"
        assert_empty "a first install stopped by TERM $point changes nothing" \
            "$(diff -r -x cortado-cache "$TEST_BASE/first.saved" "$config_dir" 2>&1)"
        rm -rf "$config_dir" && cp -pR "$TEST_BASE/first.saved" "$config_dir" || exit 1
    done
    # A backup folder that was already there stays, empty as it was.
    mkdir "$config_dir/.cortado-backup" || exit 1
    interrupted TERM before-settings
    assert_rc 'a stopped install leaves an empty backup folder that was there' 0 test -d "$config_dir/.cortado-backup"
    assert_empty 'a stopped install leaves that folder empty' "$(ls -A "$config_dir/.cortado-backup" 2>/dev/null)"
fi

case "$section" in plan | own*)
    # Each case starts from a finished install whose backup is good (it holds
    # old-command), overwritten (as 2.2.0 left it after a reinstall) or not there.
    config_dir="$TEST_BASE/plan"
    # So that ~/.claude names it.
    [ "$section" = plan ] || config_dir="$HOME/.claude"
    settings="$config_dir/settings.json"
    manifest="$config_dir/.cortado-backup/manifest.json"
    mkdir "$config_dir" && printf '%s\n' "$old_settings" > "$settings" || exit 1
    install_minimal "$config_dir" || exit 1
    assert_empty 'a first install over a line and no files leaves no folder but the backup' \
        "$(find "$config_dir/.cortado-backup" -mindepth 1 ! -name manifest.json)"
    assert_not_contains 'a first install over a line and no files names no folder' 'A copy of what this install replaced' \
        "$(cat "$TEST_BASE/install.log")"
    own_line=$(jq -c .statusLine "$settings")
    cp -pR "$config_dir" "$TEST_BASE/saved.good" && cp -pR "$config_dir" "$TEST_BASE/saved.none" &&
        rm -r "$TEST_BASE/saved.none/.cortado-backup" && cp -pR "$config_dir" "$TEST_BASE/saved.overwritten" || exit 1
    old_snapshot=.cortado-backup/snapshot.old/cortado
    mkdir "$TEST_BASE/saved.overwritten/.cortado-backup/snapshot.old" &&
        cp -R "$config_dir/cortado" "$TEST_BASE/saved.overwritten/$old_snapshot" &&
        jq -n --argjson line "$own_line" --arg b "$config_dir/$old_snapshot" --arg o "$config_dir/cortado" \
            '{timestamp: "t", files: [{original: $o, backup: $b, type: "directory"}], settings_statusline: $line}' \
            > "$TEST_BASE/saved.overwritten/.cortado-backup/manifest.json" || exit 1
    start_from() { rm -rf "$config_dir" && cp -pR "$TEST_BASE/saved.$1" "$config_dir" || exit 1; }
    set_line() {
        jq --arg c "$1" '.statusLine = {type: "command", command: $c}' "$settings" > "$TEST_BASE/new.json" &&
            mv "$TEST_BASE/new.json" "$settings" || exit 1
    }
    line() { jq -r '.statusLine.command // empty' "$settings"; }
    restore_point() { jq -r '.settings_statusline.command' "$manifest" 2>/dev/null; }
    # The line is in some manifest of the backup folder, restore point or not.
    kept_lines() { find "$config_dir/.cortado-backup" -name '*manifest.json' -exec jq -r .settings_statusline.command {} +; }
    snapshots() { find "$config_dir/.cortado-backup" -name 'snapshot.*' 2>/dev/null; }
    ;;
esac

# shellcheck disable=SC1003,SC2016,SC2088 # Command text, not to be expanded here.
case "$section" in own*)
    # Scripts of the user's own that are named, or kept, as Cortado's are.
    my_script() { mkdir -p "${1%/*}" && printf '#!/bin/sh\necho %s\n' "$2" > "$1" && chmod +x "$1" || exit 1; }
    # What the statusLine shows, run as Claude Code runs it.
    shows() { (cd / && CLAUDE_CONFIG_DIR="$config_dir" /bin/sh -c "$(line)" < /dev/null 2>&1); }
    config_real=$(cd "$config_dir" && pwd -P) || exit 1

    # my_line <description> <line>: with a good backup, that line is newer. It
    # becomes the one to restore, and works once Cortado is gone.
    my_line() {
        local want
        set_line "$2"
        want=$(shows)
        assert_match "$1 shows something before the install" '^MY-' "$want"
        install_minimal "$config_dir"
        assert_eq "$1 becomes the one to restore" "$2" "$(restore_point)"
        uninstall_as '1\ny\n'
        assert_eq "$1: the line is back" "$2" "$(line)"
        assert_eq "$1: it works" "$want" "$(shows)"
        assert_not_contains "$1: uninstall has no warning about it" 'Check the restored' "$(cat "$TEST_BASE/uninstall.log")"
        assert_rc "$1: the backup goes when told to" 1 test -e "$config_dir/.cortado-backup"
    }
    # my_wrapper <path> <words that run Cortado>
    my_wrapper() { mkdir -p "${1%/*}" && printf '#!/bin/bash\necho "MY-WRAP $(%s)"\n' "$2" > "$1" && chmod +x "$1" || exit 1; }
    calls_copy="calls Cortado, so its statusLine"
    ;;
esac

# shellcheck disable=SC1003,SC2016,SC2088 # Command text, not to be expanded here.
if section_is own; then
    my_script "$HOME/dotfiles/status.sh" MY-DOTFILE
    mkdir "$HOME/bin" && ln -s "$HOME/dotfiles/status.sh" "$HOME/bin/cortado.sh" || exit 1
    # shellcheck disable=SC2016,SC2088 # Command text, not to be expanded here.
    for line in '~/.claude/cortado.sh --compact' "'$config_dir/cortado.sh' --compact 2>/dev/null" \
        '"$HOME/.claude/cortado.sh" | head -1' 'bash "${CLAUDE_CONFIG_DIR}/cortado.sh" --compact'; do
        start_from good
        my_script "$config_dir/cortado.sh" MY-SINGLE
        my_line "my own script as $line" "$line"
        assert_rc "my own script as $line: Cortado is gone" 1 test -e "$config_dir/cortado"
    done
    # shellcheck disable=SC2088
    for line in '~/.claude/cortado.sh' '~/bin/cortado.sh' '~/bin/cortado.sh --compact'; do
        start_from good
        ln -s "$HOME/dotfiles/status.sh" "$config_dir/cortado.sh" || exit 1
        my_line "a link to my own script as $line" "$line"
        assert_rc "a link to my own script as $line: Cortado is gone" 1 test -e "$config_dir/cortado"
    done

    # Without a line, files edited since the last uninstall are the newest.
    start_from good
    uninstall_as '1\nn\n'
    for version in MY-FIRST MY-SECOND; do
        jq 'del(.statusLine)' "$settings" > "$TEST_BASE/new.json" && mv "$TEST_BASE/new.json" "$settings" || exit 1
        my_script "$config_dir/cortado.sh" "$version"
        install_minimal "$config_dir"
        uninstall_as '1\nn\n'
        assert_file_contains "no line and my script edited to $version: that one is back" "$version" "$config_dir/cortado.sh"
        assert_empty "no line and my script edited to $version: no line is back" "$(line)"
    done

    # Whether a copy is Cortado's does not depend on its cortado.conf, which the
    # user may edit or replace.
    edit_config() {
        case "$1" in
            stripped) grep -v '^#' "$2" > "$TEST_BASE/new.conf" ;;
            crlf) sed $'s/$/\r/' "$2" > "$TEST_BASE/new.conf" ;;
            shipped) cp "$REPO_ROOT/cortado.conf" "$TEST_BASE/new.conf" ;;
            deleted) rm "$2"; return ;;
        esac
        cp "$TEST_BASE/new.conf" "$2" || exit 1
    }
    for edit in stripped crlf shipped deleted; do
        for backup in none overwritten; do
            start_from "$backup"
            edit_config "$edit" "$config_dir/cortado/cortado.conf"
            [ "$backup" = none ] || edit_config "$edit" "$config_dir/$old_snapshot/cortado.conf"
            install_minimal "$config_dir"
            uninstall_as '1\ny\n'
            assert_rc "a $edit cortado.conf, backup $backup: Cortado is not put back" 1 test -e "$config_dir/cortado"
            assert_empty "a $edit cortado.conf, backup $backup: the statusLine is removed" "$(line)"
        done
    done
    start_from good
    own_command=$(line)
    my_script "$config_dir/cortado/cortado.sh" MY-REWRITE
    my_line "my own script in Cortado's place" "$own_command"
    # A clone or a release has the tests the installer leaves out.
    start_from none
    mkdir "$config_dir/cortado/tests" || exit 1
    install_minimal "$config_dir"
    uninstall_as '1\nn\n'
    assert_rc 'a clone in place is put back' 0 test -d "$config_dir/cortado/tests"
    assert_eq 'a clone in place: its line is back' "$own_command" "$(line)"
fi

# shellcheck disable=SC1003,SC2016,SC2088 # Command text, not to be expanded here.
if section_is own-kept; then
    # A script kept in the installed copy: the directory returns with its line.
    # shellcheck disable=SC2016,SC2088
    for line in '~/.claude/cortado/mine.sh' "bash '$config_dir/cortado/mine.sh'" "$config_real/cortado/mine.sh --x" \
        '"$HOME"/.claude/cortado/mine.sh | head -1' '${CLAUDE_CONFIG_DIR:-$HOME/.claude}/cortado/mine.sh'; do
        start_from good
        my_script "$config_dir/cortado/mine.sh" MY-ADDED
        set_line "$line"
        install_minimal "$config_dir"
        uninstall_as '1\nn\n'
        assert_eq "$line works after an uninstall" MY-ADDED "$(shows)"
        my_script "$config_dir/cortado/mine.sh" MY-EDIT
        my_line "$line, edited since" "$line"
    done
    start_from good
    my_script "$HOME/work/.claude/cortado/mine.sh" MY-WORK
    # shellcheck disable=SC2088
    my_line 'a script in the cortado directory of another config' '~/work/.claude/cortado/mine.sh'
    assert_rc 'a script in the cortado directory of another config: Cortado is not put back' 1 test -e "$config_dir/cortado"

    # A backup that 2.2.0 overwrote with a longer line around its own copy.
    # shellcheck disable=SC2088
    for current in '~/.claude/cortado/cortado.sh' 'timeout 5 ~/.claude/cortado/cortado.sh'; do
        for again in no yes; do
            start_from overwritten
            jq '.settings_statusline.command = "timeout 5 ~/.claude/cortado/cortado.sh"' "$manifest" > "$TEST_BASE/new.json" &&
                mv "$TEST_BASE/new.json" "$manifest" || exit 1
            set_line "$current"
            [ "$again" = no ] || install_minimal "$config_dir"
            uninstall_as '1\nn\n'
            what="an overwritten backup of a longer line (now $current, reinstalled: $again)"
            assert_rc "$what: Cortado is gone" 1 test -e "$config_dir/cortado"
            assert_file_contains "$what: uninstall says why" \
                "No earlier statusline can be restored: the one saved in $config_dir/.cortado-backup runs Cortado." "$TEST_BASE/uninstall.log"
            # The user's own longer line is still theirs to remove.
            [ "$current$again" = 'timeout 5 ~/.claude/cortado/cortado.shno' ] || assert_empty "$what: the line is removed" "$(line)"
        done
    done

    # A path with an apostrophe, in every way the shell takes it.
    my_script "$HOME/it's mine/cortado.sh" MY-APOSTROPHE
    for line in "'$HOME/it'\''s mine/cortado.sh'" '"$HOME/it'"'"'s mine/cortado.sh"' '~/it\'"'"'s\ mine/cortado.sh' \
        '~/"it'"'"'s mine"/cortado.sh --compact'; do
        start_from good
        my_line "my own script as $line" "$line"
        # Set after the install, it is the current line that uninstall keeps.
        start_from good
        set_line "$line"
        uninstall_as '1\n'
        assert_eq "$line set since the install stays" "$line" "$(line)"
        assert_rc "$line set since the install: Cortado is gone" 1 test -e "$config_dir/cortado"
    done
fi

# shellcheck disable=SC1003,SC2016,SC2088 # Command text, not to be expanded here.
if section_is own-damaged; then
    # A damaged copy is still Cortado: no uninstall puts it back, or leaves it.
    damage() {
        case "$2" in
            missing) rm "$1/cortado.sh" ;;
            empty) : > "$1/cortado.sh" ;;
            cut) sed -n 1,200p "$REPO_ROOT/cortado.sh" > "$1/cortado.sh" ;;
        esac || exit 1
    }
    for shape in missing empty cut; do
        for backup in good none; do
            for again in no yes; do
                start_from "$backup"
                damage "$config_dir/cortado" "$shape"
                [ "$again" = no ] || install_minimal "$config_dir"
                uninstall_as '1\ny\n'
                what="a copy with cortado.sh $shape, backup $backup, reinstalled: $again"
                assert_rc "$what: Cortado is gone" 1 test -e "$config_dir/cortado"
                assert_eq "$what: the line" "$([ "$backup" = none ] || echo old-command)" "$(line)"
                assert_not_contains "$what: uninstall says nothing else" 'it does not hold Cortado' "$(cat "$TEST_BASE/uninstall.log")"
            done
        done
        # As 2.2.0 saved one.
        start_from overwritten
        damage "$config_dir/$old_snapshot" "$shape"
        uninstall_as '1\ny\n'
        assert_rc "a saved copy with cortado.sh $shape is not put back" 1 test -e "$config_dir/cortado"
        assert_empty "a saved copy with cortado.sh $shape: the line is removed" "$(line)"
    done
    # A script of the user's own is not a damaged copy, wherever it is.
    for with in '' lib; do
        rm -rf "$config_dir" || exit 1
        my_script "$config_dir/cortado/cortado.sh" MY-OWN
        [ -z "$with" ] || { mkdir "$config_dir/cortado/lib" && : > "$config_dir/cortado/lib/config-tui.sh" || exit 1; }
        uninstall_as ''
        assert_file_contains "my own cortado/cortado.sh${with:+ beside lib/} is left alone" MY-OWN "$config_dir/cortado/cortado.sh"
    done
    for shape in missing empty; do
        rm -rf "$config_dir" && mkdir -p "$config_dir/cortado/lib" && : > "$config_dir/cortado/lib/mine.sh" || exit 1
        [ "$shape" = missing ] || : > "$config_dir/cortado/cortado.sh"
        uninstall_as ''
        assert_rc "a directory of my own with cortado.sh $shape is left alone" 0 test -e "$config_dir/cortado/lib/mine.sh"
    done
fi

# shellcheck disable=SC1003,SC2016,SC2088 # Command text, not to be expanded here.
if section_is own-calls; then
    # A script of the user's own that calls the installed copy goes dead with it,
    # so uninstall puts back the line from before that script.
    while IFS=@ read -r script line words <&3; do
        for again in no yes; do
            start_from good
            my_wrapper "$HOME/$script" "$words"
            cp -p "$HOME/$script" "$TEST_BASE/my-wrapper" || exit 1
            set_line "$line"
            [ "$again" = no ] || install_minimal "$config_dir"
            uninstall_as '1\nn\n'
            what="$line around '$words', reinstalled: $again"
            assert_eq "$what: the line from before it is back" old-command "$(line)"
            assert_rc "$what: Cortado is gone" 1 test -e "$config_dir/cortado"
            assert_rc "$what: the script is unchanged" 0 cmp -s "$TEST_BASE/my-wrapper" "$HOME/$script"
            assert_file_contains "$what: uninstall says so" "Your script $HOME/$script $calls_copy" "$TEST_BASE/uninstall.log"
        done
    done 3<<'LINES'
bin/wrap.sh@~/bin/wrap.sh@~/.claude/cortado/cortado.sh
bin/wrap.sh@bash "$HOME/bin/wrap.sh" --x 2>/dev/null@"$HOME/.claude/cortado/cortado.sh" --y
it's mine/wrap.sh@"$HOME/it's mine/wrap.sh" | head -1@"${CLAUDE_CONFIG_DIR:-$HOME/.claude}"/cortado/cortado.sh
.claude/wrap.sh@/bin/sh ~/.claude/wrap.sh@c=~/.claude//cortado/cortado.sh; "$c"
mine/cortado.sh@~/mine/cortado.sh@bash ~/.claude/cortado/cortado.sh | head -1
LINES
    # The physical path of a linked config directory is the same copy.
    start_from good
    my_wrapper "$HOME/bin/wrap.sh" "'$config_real/cortado/cortado.sh'"
    set_line '~/bin/wrap.sh'
    ln -s "$config_dir" "$HOME/linked config" || exit 1
    config_dir="$HOME/linked config"
    uninstall_as '1\nn\n'
    config_dir="$HOME/.claude"
    assert_eq 'a script that calls the installed copy by its physical path: the line from before it is back' old-command "$(line)"
    # Only the full path counts. Any other way to write it could be another copy,
    # so the line is kept.
    for words in '"$(dirname "$0")/cortado/cortado.sh"' 'd=~/.claude; "$d/cortado/cortado.sh"' \
        'cd ~/.claude; bash cortado/cortado.sh'; do
        start_from good
        my_wrapper "$config_dir/wrap.sh" "$words"
        set_line '~/.claude/wrap.sh'
        uninstall_as '1\nn\n'
        assert_eq "a script that calls the installed copy as '$words' is kept" '~/.claude/wrap.sh' "$(line)"
    done
    # Installing removes ~/.claude/cortado.sh, so a wrapper there is one to restore.
    for again in 1 2; do
        start_from good
        my_wrapper "$config_dir/cortado.sh" '~/.claude/cortado/cortado.sh'
        cp -p "$config_dir/cortado.sh" "$TEST_BASE/my-wrapper" || exit 1
        set_line '~/.claude/cortado.sh'
        install_minimal "$config_dir"
        [ "$again" = 1 ] || install_minimal "$config_dir"
        uninstall_as '1\ny\n'
        assert_eq "my own cortado.sh around Cortado, reinstalled $again: its line is back" '~/.claude/cortado.sh' "$(line)"
        assert_rc "my own cortado.sh around Cortado, reinstalled $again: the script is back" 0 \
            cmp -s "$TEST_BASE/my-wrapper" "$config_dir/cortado.sh"
    done
    # Setup removes nothing, so the script stays without being the one to restore.
    start_from good
    my_wrapper "$config_dir/cortado.sh" '~/.claude/cortado/cortado.sh'
    set_line '~/.claude/cortado.sh'
    assert_rc 'my own cortado.sh around Cortado, then setup: it works' 0 \
        env HOME="$HOME" CLAUDE_CONFIG_DIR="$config_dir" /bin/bash "$config_dir/cortado/cortado.sh" setup
    uninstall_as '1\nn\n'
    assert_eq 'my own cortado.sh around Cortado, then setup: the line from before it is back' old-command "$(line)"
    assert_rc 'my own cortado.sh around Cortado, then setup: the script stays' 0 test -f "$config_dir/cortado.sh"
    # The text is only searched: a mention in a comment counts as a call.
    start_from good
    my_script "$HOME/bin/comment.sh" 'MY-COMMENT # not ~/.claude/cortado/cortado.sh'
    set_line '~/bin/comment.sh'
    uninstall_as '1\nn\n'
    assert_eq 'a script that only mentions the installed copy counts as one that calls it' old-command "$(line)"
    # Only that choice, with an earlier line to put back, replaces the script's.
    my_wrapper "$HOME/bin/wrap.sh" '~/.claude/cortado/cortado.sh'
    for case in option-2 no-backup overwritten no-line same-line; do
        wrapper='~/bin/wrap.sh'
        answers='1\nn\n'
        start_from good
        set_line "$wrapper"
        case "$case" in
            option-2) answers='2\n' ;;
            overwritten) start_from overwritten; set_line "$wrapper" ;;
            no-backup) rm -r "$config_dir/.cortado-backup" || exit 1; answers='' ;;
            no-line | same-line)
                jq --arg c "$wrapper" --arg case "$case" '.settings_statusline =
                    if $case == "no-line" then null else {type: "command", command: $c} end' "$manifest" > "$TEST_BASE/new.json" &&
                    mv "$TEST_BASE/new.json" "$manifest" || exit 1 ;;
        esac
        uninstall_as "$answers"
        assert_eq "a script that calls Cortado, $case: its line is kept" "$wrapper" "$(line)"
        assert_not_contains "a script that calls Cortado, $case: uninstall claims no restore" "$calls_copy" "$(cat "$TEST_BASE/uninstall.log")"
        assert_not_contains "a script that calls Cortado, $case: nor does the menu offer one over it" \
            '1) Restore' "$([ "$case" = option-2 ] || cat "$TEST_BASE/uninstall.log")"
        [ "$case" = option-2 ] || continue
        assert_file_contains 'the menu says option 2 keeps the script as the statusLine' \
            '2) Just remove Cortado and keep your current statusline (no restore)' "$TEST_BASE/uninstall.log"
        assert_file_contains 'option 2 says the script may stop working' \
            'its script calls Cortado and may stop working without it' "$TEST_BASE/uninstall.log"
    done
    # A line set after the script is what is restored, whatever the script calls.
    start_from good
    set_line '~/bin/wrap.sh'
    install_minimal "$config_dir"
    set_line 'echo newest'
    install_minimal "$config_dir"
    uninstall_as '1\nn\n'
    assert_eq 'a line set after the script is the one restored' 'echo newest' "$(line)"
    assert_not_contains 'a line set after the script: uninstall does not bring up the script' "$calls_copy" \
        "$(cat "$TEST_BASE/uninstall.log")"
    # Replaced by two reinstalls, it is named once.
    start_from good
    for again in 1 2; do
        set_line '~/bin/wrap.sh'
        install_minimal "$config_dir"
    done
    uninstall_as '1\nn\n'
    assert_eq 'a script that two reinstalls replaced is named once' 1 "$(grep -c "$calls_copy" "$TEST_BASE/uninstall.log")"
    # A link into cortado/ goes dead, so nothing is said to be still there.
    start_from good
    my_wrapper "$config_dir/cortado/wrap.sh" '~/.claude/cortado/cortado.sh'
    ln -s "$config_dir/cortado/wrap.sh" "$HOME/bin/linked.sh" || exit 1
    set_line '~/bin/linked.sh'
    uninstall_as '1\nn\n'
    assert_eq 'a link to a script in cortado/: the line from before it is back' old-command "$(line)"
    assert_not_contains 'a link to a script in cortado/ is not called unchanged' "$calls_copy" "$(cat "$TEST_BASE/uninstall.log")"
    # Nor is a clone's cortado.sh a script of the user's own, whatever it says.
    mkdir -p "$HOME/src/clone" && { cat "$REPO_ROOT/cortado.sh"; echo '# ~/.claude/cortado/cortado.sh'; } > "$HOME/src/clone/cortado.sh" || exit 1
    start_from good
    set_line 'timeout 5 ~/src/clone/cortado.sh'
    uninstall_as '1\nn\n'
    assert_eq 'a longer line around a clone is kept' 'timeout 5 ~/src/clone/cortado.sh' "$(line)"
    start_from none
    set_line '~/src/clone/cortado.sh'
    install_minimal "$config_dir"
    assert_eq 'a line that runs a clone is saved' '~/src/clone/cortado.sh' "$(restore_point)"
    # A name without a path is not the file of that name that happens to be here.
    start_from good
    set_line 'wrap.sh --x'
    (cd "$HOME/bin" && uninstall_as '1\nn\n')
    assert_eq 'a command found on PATH is not a script in the current directory' 'wrap.sh --x' "$(line)"
    # With no line from before it, a reinstall leaves nothing to restore.
    start_from none
    set_line '~/bin/wrap.sh'
    install_minimal "$config_dir"
    assert_rc 'a script that calls Cortado and no first backup: no restore point' 1 test -e "$manifest"
    assert_eq 'a script that calls Cortado and no first backup: its line is in the backup folder' '~/bin/wrap.sh' "$(kept_lines)"
fi

# shellcheck disable=SC1003,SC2016,SC2088 # Command text, not to be expanded here.
if section_is own-works; then
    # A script that works without the installed copy is one to restore.
    for words in '~/src/cortado/cortado.sh' '"$HOME/src/cortado/cortado.sh"' '~/work/.claude/cortado/cortado.sh' \
        '~/.claude/cortado/cortado.sh.bak' '~/.claude/mycortado/cortado.sh' '"$HOME/My Projects/cortado/cortado.sh"' \
        's=$HOME/src; "$s/cortado/cortado.sh"' '"/backup$HOME/.claude/cortado/cortado.sh"'; do
        start_from good
        my_wrapper "$HOME/bin/other.sh" "$words 2>/dev/null"
        set_line '~/bin/other.sh'
        uninstall_as '1\nn\n'
        assert_eq "a script that calls $words: uninstall keeps its line" '~/bin/other.sh' "$(line)"
        start_from good
        my_line "a script that calls $words" '~/bin/other.sh'
    done
    # A space in the home directory changes none of that.
    # after_uninstall_in <home> <line>: print the line that uninstalling leaves there.
    after_uninstall_in() {
        local HOME="$1" config_dir="$1/.claude" settings="$1/.claude/settings.json"
        mkdir -p "$config_dir" && printf '%s\n' "$old_settings" > "$settings" && install_minimal "$config_dir" || exit 1
        my_wrapper "$HOME/bin/clone.sh" '~/src/cortado/cortado.sh'
        my_wrapper "$HOME/bin/wrap.sh" '"$HOME/.claude/cortado/cortado.sh"'
        set_line "$2"
        uninstall_as '1\nn\n'
        line
    }
    assert_eq 'a space in HOME: a script that calls a clone is kept' '~/bin/clone.sh' \
        "$(after_uninstall_in "$TEST_BASE/Jane Doe" '~/bin/clone.sh')"
    assert_eq 'a space in HOME: a script that calls the installed copy is not' old-command \
        "$(after_uninstall_in "$TEST_BASE/John Doe" '~/bin/wrap.sh')"
    # So is one in a cortado/ that the installer did not make, or that returns.
    start_from good
    mkdir "$config_dir/cortado/tests" || exit 1
    my_wrapper "$HOME/bin/wrap.sh" '~/.claude/cortado/cortado.sh'
    set_line '~/bin/wrap.sh'
    install_minimal "$config_dir"
    assert_eq 'a script that calls a clone in place becomes the one to restore' '~/bin/wrap.sh' "$(restore_point)"
    start_from good
    my_wrapper "$config_dir/cortado/wrap.sh" '~/.claude/cortado/cortado.sh'
    set_line '~/.claude/cortado/wrap.sh'
    install_minimal "$config_dir"
    uninstall_as '1\nn\n'
    assert_eq 'a script in cortado/ that calls Cortado comes back with it' '~/.claude/cortado/wrap.sh' "$(line)"
    assert_match 'a script in cortado/ that calls Cortado works' '^MY-WRAP .+' "$(shows)"
    # A FIFO is no script, nor a saved line, and reading it would wait forever.
    start_from good
    mkdir "$config_dir/.cortado-backup/snapshot.x" || exit 1
    mkfifo "$HOME/bin/fifo.sh" "$config_dir/.cortado-backup/snapshot.x/manifest.json" || exit 1
    set_line '~/bin/fifo.sh'
    printf '1\n' | CACHE_DIR="$config_dir/cortado-cache" CLAUDE_CONFIG_DIR="$config_dir" perl -e 'alarm 60; exec @ARGV' /bin/bash "$REPO_ROOT/install.sh" \
        --uninstall --no-color --no-emoji > "$TEST_BASE/uninstall.log" 2>&1
    assert_eq 'uninstall with a FIFO as the script exits 0' 0 "$?"
    : <> "$HOME/bin/fifo.sh"
    : <> "$config_dir/.cortado-backup/snapshot.x/manifest.json"
fi

# shellcheck disable=SC1003,SC2016,SC2088 # Command text, not to be expanded here.
if section_is own-again; then
    # Uninstalling again deletes nothing the first one put back.
    for answers in '1\ny\n' '2\n'; do
        rm -rf "$config_dir" && mkdir -p "$config_dir/cortado" && printf '{}\n' > "$settings" || exit 1
        my_script "$config_dir/cortado/personal.sh" MY-PERSONAL
        my_script "$config_dir/cortado.sh" MY-SINGLE
        # shellcheck disable=SC2088
        set_line '~/.claude/cortado/personal.sh'
        install_minimal "$config_dir"
        uninstall_as '1\nn\n'
        uninstall_as "$answers"
        assert_eq "a second uninstall (${answers%%\\*}): my line still works" MY-PERSONAL "$(shows)"
        assert_file_contains "a second uninstall (${answers%%\\*}): my single file is still there" MY-SINGLE "$config_dir/cortado.sh"
        assert_not_contains "a second uninstall (${answers%%\\*}) does not say it removed Cortado's directory" \
            'Removed Cortado directory' "$(cat "$TEST_BASE/uninstall.log")"
    done
    start_from good
    uninstall_as '1\nn\n'
    uninstall_as '2\n'
    assert_not_contains 'a second uninstall names no directory that is not there' "Left $config_dir/cortado" \
        "$(cat "$TEST_BASE/uninstall.log")"
    rm -rf "$config_dir" || exit 1
    my_script "$config_dir/cortado/other.sh" MY-OTHER
    # With no backup there is no menu.
    uninstall_as ''
    assert_file_contains 'an uninstall with no backup leaves a directory that is not Cortado' MY-OTHER "$config_dir/cortado/other.sh"
    assert_file_contains 'an uninstall with no backup says so' "Left $config_dir/cortado as it is" "$TEST_BASE/uninstall.log"

    # Uninstall names the folder with replaced files only when it holds some.
    start_from good
    uninstall_as '1\nn\n'
    assert_file_contains 'one install and a restore' 'Restored statusLine config' "$TEST_BASE/uninstall.log"
    assert_not_contains 'one install and a restore: there is nothing else to name' 'What installing replaced' \
        "$(cat "$TEST_BASE/uninstall.log")"
    start_from good
    install_minimal "$config_dir"
    uninstall_as '1\nn\n'
    assert_file_contains 'after a reinstall uninstall names the folder with what it replaced' 'What installing replaced' \
        "$TEST_BASE/uninstall.log"
fi

if section_is plan; then
    # Which statusline a reinstall makes the one to restore.
    # The user's own ~/.claude/cortado.sh, which installing removes.
    for backup in good overwritten; do
        start_from "$backup"
        printf '#!/bin/sh\necho MY-SINGLE\n' > "$config_dir/cortado.sh" && chmod +x "$config_dir/cortado.sh" || exit 1
        cp -p "$config_dir/cortado.sh" "$TEST_BASE/my-single" || exit 1
        set_line "$config_dir/cortado.sh"
        install_minimal "$config_dir"
        uninstall_as '1\ny\n'
        assert_eq "my own cortado.sh with the backup $backup: the line is back" "$config_dir/cortado.sh" "$(line)"
        assert_rc "my own cortado.sh with the backup $backup: the script is back" 0 cmp -s "$TEST_BASE/my-single" "$config_dir/cortado.sh"
        assert_rc "my own cortado.sh with the backup $backup: Cortado is gone" 1 test -e "$config_dir/cortado"
    done

    # A line of the user's own set since the first install, and lines that are Cortado.
    mkdir "$TEST_BASE/tools" && printf '#!/bin/sh\necho mine\n' > "$TEST_BASE/tools/cortado.sh" || exit 1
    for line in "$TEST_BASE/tools/cortado.sh" 'my-statusline --theme cortado' "my-statusline --style='cortado'" \
        'my-statusline --style=cortado | head -1'; do
        start_from good
        set_line "$line"
        install_minimal "$config_dir"
        assert_eq "'$line' becomes the one to restore" "$line" "$(restore_point)"
        assert_eq "'$line': the copy of Cortado it replaces is not to be restored" '[]' "$(jq -c .files "$manifest")"
    done
    ln -s "$REPO_ROOT/cortado.sh" "$TEST_BASE/tools/cortado" || exit 1
    for line in "$REPO_ROOT/cortado.sh" "$TEST_BASE/tools/cortado" 'timeout 5 cortado' "timeout 5 $config_dir/cortado/cortado.sh"; do
        start_from good
        set_line "$line"
        install_minimal "$config_dir"
        assert_eq "'$line' is Cortado: the first backup stays the one to restore" old-command "$(restore_point)"
        assert_contains "'$line' is kept in the backup folder" "$line" "$(kept_lines)"
    done
    assert_contains 'the installer names the folder with the copy' "is in $(ls -d "$config_dir"/.cortado-backup/snapshot.*/manifest.json | sed 's|/manifest.json$||')" \
        "$(cat "$TEST_BASE/install.log")"

    # With no installed copy there are no files to save, but the line still is.
    padded=$(jq -c .statusLine.command <<< "{\"statusLine\":$own_line}")
    for line in "\"timeout 5 $REPO_ROOT/cortado.sh\"" "$padded"; do
        start_from good
        rm -r "$config_dir/cortado" && cp "$manifest" "$TEST_BASE/good-manifest" || exit 1
        jq --argjson c "$line" '.statusLine = {type: "command", command: $c, padding: 3}' "$settings" > "$TEST_BASE/new.json" &&
            mv "$TEST_BASE/new.json" "$settings" || exit 1
        replaced=$(jq -cS .statusLine "$settings")
        install_minimal "$config_dir"
        assert_eq "$line with no installed copy is kept in the backup folder" "$replaced" \
            "$(jq -cS .settings_statusline "$config_dir"/.cortado-backup/snapshot.*/manifest.json 2>/dev/null)"
        assert_rc "$line with no installed copy: the restore point stays" 0 cmp -s "$TEST_BASE/good-manifest" "$manifest"
        assert_file_contains "$line with no installed copy: the installer names the folder with it" \
            "A copy of what this install replaced is in $(snapshots)" "$TEST_BASE/install.log"
    done
    start_from good
    rm -r "$config_dir/cortado" || exit 1
    install_minimal "$config_dir"
    assert_empty "Cortado's own line alone needs no copy" "$(snapshots)"
    assert_not_contains "Cortado's own line alone: the installer names no folder" 'A copy of what this install replaced' \
        "$(cat "$TEST_BASE/install.log")"

    # With no line, the installed copy alone is nothing newer to restore.
    start_from good
    jq 'del(.statusLine)' "$settings" > "$TEST_BASE/new.json" && mv "$TEST_BASE/new.json" "$settings" || exit 1
    install_minimal "$config_dir"
    assert_eq 'no line and an installed copy: the first backup stays the one to restore' old-command "$(restore_point)"

    # An overwritten backup counts as none: whatever is there now is the earliest.
    start_from overwritten
    set_line "$REPO_ROOT/cortado.sh"
    install_minimal "$config_dir"
    assert_eq 'a line that runs a clone replaces an overwritten backup' "$REPO_ROOT/cortado.sh" "$(restore_point)"
    assert_rc 'the overwritten backup stays readable beside it' 0 cmp -s \
        "$TEST_BASE/saved.overwritten/.cortado-backup/manifest.json" "$config_dir"/.cortado-backup/snapshot.*/earlier-manifest.json

    # Before a first install, a line that calls another copy is the earlier one.
    start_from none
    rm -r "$config_dir/cortado" || exit 1
    set_line "timeout 5 $REPO_ROOT/cortado.sh"
    install_minimal "$config_dir"
    assert_eq 'a first install saves a line that calls a clone' "timeout 5 $REPO_ROOT/cortado.sh" "$(restore_point)"

    # With no first backup, a line that calls the installed copy came after it.
    # Restoring it would leave a statusline that runs nothing.
    start_from none
    wrapper="timeout 5 $config_dir/cortado/cortado.sh"
    set_line "$wrapper"
    install_minimal "$config_dir"
    assert_rc 'a wrapper with no first backup makes no restore point' 1 test -e "$manifest"
    assert_eq 'a wrapper with no first backup is kept in the backup folder' "$wrapper" "$(kept_lines)"
    uninstall_as ''
    assert_empty 'a wrapper with no first backup: uninstall removes the statusLine' "$(line)"

    # Older files and no statusLine, changed between an uninstall and an install.
    config_dir="$TEST_BASE/files-only"
    settings="$config_dir/settings.json"
    manifest="$config_dir/.cortado-backup/manifest.json"
    mkdir -p "$config_dir/cortado" && printf '{"other":true}\n' > "$settings" || exit 1
    printf 'old notes\n' > "$config_dir/cortado/notes"
    install_minimal "$config_dir"
    assert_file_contains 'the installer names the folder with the replaced files' 'A copy of what this install replaced is in ' \
        "$TEST_BASE/install.log"
    assert_file_contains 'the installer says files with no line can be restored' 'Your previous statusline was backed up' \
        "$TEST_BASE/install.log"
    uninstall_as '1\nn\n'
    assert_file_contains 'files with no line are restored' 'old notes' "$config_dir/cortado/notes"
    cp "$manifest" "$TEST_BASE/files-manifest" || exit 1
    install_minimal "$config_dir"
    assert_rc 'files that are already saved leave the restore point as it is' 0 cmp -s "$TEST_BASE/files-manifest" "$manifest"
    uninstall_as '1\nn\n'
    printf 'newest notes\n' > "$config_dir/cortado/notes"
    rm "$settings" || exit 1
    install_minimal "$config_dir"
    uninstall_as '1\nn\n'
    assert_file_contains 'files with no line, changed since: the newest are restored' 'newest notes' "$config_dir/cortado/notes"

    # A script made by hand that is laid out as Cortado is, but not installed by it.
    config_dir="$TEST_BASE/hand-made"
    settings="$config_dir/settings.json"
    mkdir -p "$config_dir/cortado/modules" || exit 1
    printf '#!/bin/sh\necho hand-made\n' > "$config_dir/cortado/cortado.sh" && chmod +x "$config_dir/cortado/cortado.sh" || exit 1
    printf '# mine\n' | tee "$config_dir/cortado/modules/utils.sh" > "$config_dir/cortado/cortado.conf"
    printf '{}\n' > "$settings"
    # The same command text as the installer writes.
    set_line "$(jq -nr --arg path "$(cd "$config_dir" && pwd -P)/cortado/cortado.sh" '$path | @sh')"
    cp -pR "$config_dir" "$TEST_BASE/hand-made.saved" || exit 1
    install_minimal "$config_dir"
    # A single file added since does not take that copy's place.
    printf 'added later\n' > "$config_dir/cortado.sh"
    install_minimal "$config_dir"
    uninstall_as '1\ny\n'
    assert_empty 'a hand-made copy with modules is restored, line and files' \
        "$(diff -r -x cortado-cache "$TEST_BASE/hand-made.saved" "$config_dir" 2>&1)"

    # A line whose copy is gone, and a single file: nothing to restore, or to lose.
    config_dir="$TEST_BASE/stale"
    settings="$config_dir/settings.json"
    mkdir "$config_dir" && printf '{}\n' > "$settings" && printf 'my single file\n' > "$config_dir/cortado.sh" || exit 1
    set_line "$config_dir/cortado/cortado.sh"
    install_minimal "$config_dir"
    assert_eq 'a single file beside a stale line is kept in the backup folder' 'my single file' \
        "$(cat "$config_dir"/.cortado-backup/snapshot.*/cortado.sh 2>/dev/null)"

    # A linked config directory: the line holds the physical path, not the link's.
    mkdir "$TEST_BASE/linked-physical" && ln -s "$TEST_BASE/linked-physical" "$TEST_BASE/linked" || exit 1
    config_dir="$TEST_BASE/linked"
    settings="$config_dir/settings.json"
    manifest="$config_dir/.cortado-backup/manifest.json"
    install_minimal "$config_dir"
    rm -r "$config_dir/cortado" || exit 1
    install_minimal "$config_dir"
    assert_rc "a linked config directory: a reinstall makes no restore point of Cortado's own line" 1 test -e "$manifest"
    mkdir -p "$config_dir/.cortado-backup" &&
        jq '{timestamp: "t", files: [], settings_statusline: .statusLine}' "$settings" > "$manifest" || exit 1
    uninstall_as '1\ny\n'
    assert_eq 'a linked config directory: uninstall leaves only settings.json' "settings.json" "$(ls -A "$config_dir")"
    assert_eq 'a linked config directory: uninstall removes the statusLine' '{}' "$(jq -c . "$settings")"

    # A FIFO where the restore point goes is refused, not read.
    config_dir="$TEST_BASE/plan"
    settings="$config_dir/settings.json"
    manifest="$config_dir/.cortado-backup/manifest.json"
    start_from good
    set_line newer-command
    rm "$manifest" && mkfifo "$manifest" || exit 1
    CLAUDE_CONFIG_DIR="$config_dir" CACHE_DIR="$config_dir/cortado-cache" perl -e 'alarm 30; exec @ARGV' /bin/bash \
        "$REPO_ROOT/install.sh" --minimal --skip-update-check --no-color --no-emoji > "$TEST_BASE/install.log" 2>&1
    assert_eq 'a FIFO at the restore point: the install fails' 1 "$?"
    # Opening it for both ends lets go of anything still waiting to read it.
    : <> "$manifest"
    assert_file_contains 'a FIFO at the restore point: the installer says why' 'Could not save backup manifest' "$TEST_BASE/install.log"
    assert_rc 'a FIFO at the restore point is left there' 0 test -p "$manifest"
    assert_eq 'a FIFO at the restore point: the line stays' newer-command "$(line)"

    # So is one at settings.json, with a copy of Cortado already there.
    start_from good
    rm "$settings" && mkfifo "$settings" || exit 1
    CLAUDE_CONFIG_DIR="$config_dir" CACHE_DIR="$config_dir/cortado-cache" perl -e 'alarm 30; exec @ARGV' /bin/bash \
        "$REPO_ROOT/install.sh" --minimal --skip-update-check --no-color --no-emoji > "$TEST_BASE/install.log" 2>&1
    assert_eq 'a FIFO at settings.json: the install fails' 1 "$?"
    : <> "$settings"
    assert_file_contains 'a FIFO at settings.json: the installer says why' 'is not a regular file' "$TEST_BASE/install.log"
    assert_rc 'a FIFO at settings.json: the installed copy stays' 0 test -x "$config_dir/cortado/cortado.sh"
fi

if section_is generation; then
    for generation_fault in generate generate-header generate-write missing-generated symlink-generated; do
        fresh_config="$TEST_BASE/$generation_fault"
        mkdir "$fresh_config" || exit 1
        printf '%s\n' 'MODEL_ICON=Test' > "$fresh_config/cortado.conf" || exit 1
        chmod 600 "$fresh_config/cortado.conf" || exit 1
        INSTALLER_TEST_FAULT="$generation_fault" BASH_ENV="$TEST_BASE/fault-env" \
            assert_install_failure "$generation_fault failure" "$fresh_config" 'Could not generate Cortado config'
        assert_rc "$generation_fault failure leaves settings absent" 1 test -e "$fresh_config/settings.json"
    done

    blocked_config="$TEST_BASE/runtime-path-is-file"
    mkdir "$blocked_config" || exit 1
    printf '%s\n' 'Existing file at the runtime path' > "$blocked_config/cortado" || exit 1
    assert_install_failure 'a non-directory at the runtime path' "$blocked_config" 'Expected a directory'
    assert_file_contains 'the installer preserves a file at the runtime path' \
        'Existing file at the runtime path' "$blocked_config/cortado"

    dash_home="$TEST_BASE/quote\"parent/-n"
    mkdir -p "$dash_home" || exit 1
    for missing_dir in empty-home option-name; do
        config_dir=$(mktemp -d "$TEST_BASE/$missing_dir.XXXXXX") || exit 1
        printf '%s\n' "$old_settings" > "$config_dir/settings.json" || exit 1
        cp "$config_dir/settings.json" "$TEST_BASE/previous-settings" || exit 1
        case "$missing_dir" in
            empty-home) HOME="" assert_install_failure 'empty HOME' "$config_dir" 'Could not prepare statusline test: HOME is empty' ;;
            option-name) HOME="$dash_home" assert_install_failure 'quoted HOME with basename -n' \
                "$config_dir" 'Statusline test FAILED - sample directory missing' ;;
        esac
        assert_rc "$missing_dir settings stay byte-identical" 0 cmp -s \
            "$TEST_BASE/previous-settings" "$config_dir/settings.json"
    done

    config_dir="$TEST_BASE/renderer-error"
    mkdir "$config_dir" || exit 1
    printf '%s\n' 'printf "%s\n" "DIR: home | MODEL: Test"' 'exit 7' > "$config_dir/cortado.conf" || exit 1
    chmod 600 "$config_dir/cortado.conf" || exit 1
    # These renderer faults come from a Bash user config, so they opt in (#33).
    CORTADO_CONF_ALLOW_BASH=1 assert_install_failure 'nonzero renderer with output' "$config_dir" 'Statusline test FAILED'

    config_dir="$TEST_BASE/diagnostic-renderer"
    mkdir "$config_dir" || exit 1
    printf '%s\n' 'printf "%s\n" "syntax error" >&2' > "$config_dir/cortado.conf" || exit 1
    chmod 600 "$config_dir/cortado.conf" || exit 1
    printf '%s\n' "$old_settings" > "$config_dir/settings.json" || exit 1
    cp "$config_dir/settings.json" "$TEST_BASE/previous-settings" || exit 1
    PATH="$fault_bin:$PATH" INSTALLER_TEST_FAULT=diagnostic-cleanup CORTADO_CONF_ALLOW_BASH=1 \
        assert_install_failure 'zero-exit renderer with a syntax diagnostic on stderr' \
            "$config_dir" 'Statusline test FAILED - script errors detected'
    assert_rc 'zero-exit renderer with a diagnostic preserves settings bytes' 0 cmp -s \
        "$TEST_BASE/previous-settings" "$config_dir/settings.json"
    assert_rc 'failed sample removes temporary stderr capture' 1 test -e "$FAULT_ERRORS_FILE"
fi

if section_is restore; then
    space_dir="$TEST_BASE/with space"
    fresh_install 'with space'

    # A clone at the path the installer uses, so with the tests it leaves out,
    # and with an edited statusLine. Installing backs up both and preserves
    # other keys.
    mkdir "$space_dir/cortado/tests" || exit 1
    settings="$space_dir/settings.json"
    manifest="$space_dir/.cortado-backup/manifest.json"
    jq '.includeCoAuthoredBy = true | .statusLine.padding = 4' "$settings" > "$TEST_BASE/settings.json" || exit 1
    mv "$TEST_BASE/settings.json" "$settings" || exit 1
    original_statusline=$(jq -c '.statusLine' "$settings")

    install_minimal "$space_dir"
    assert_eq "reinstall backs up the complete statusLine" "$original_statusline" \
        "$(jq -c '.settings_statusline' "$manifest")"
    assert_eq "reinstall preserves unrelated settings" "true" \
        "$(jq -r '.includeCoAuthoredBy' "$settings")"
    assert_eq "reinstall replaces the statusLine object" "false" \
        "$(jq -r '.statusLine | has("padding")' "$settings")"
    assert_statusline_runs "reinstall renders through sh [with space]" "$settings"
    hint=$(sed -n 's/^  Or run: *//p' "$TEST_BASE/install.log")
    # Parse the hint as a shell command without launching the interactive config TUI.
    hint_args=$(/bin/sh -c "set -- $hint; printf '%s\n' \"\$#\" \"\$@\"")
    assert_eq "config hint names the installed executable and config argument" \
        "$(printf '2\n%s/cortado.sh\nconfig' "$(cd "$space_dir/cortado" && pwd -P)")" "$hint_args"

    printf '1\nn\n' | run_installer "$space_dir" --uninstall > "$TEST_BASE/uninstall.log" 2>&1
    assert_eq "uninstall restores the saved statusLine verbatim" "$original_statusline" \
        "$(jq -c '.statusLine' "$settings")"
    assert_statusline_runs "restored statusline renders through sh [with space]" "$settings"

    printf '2\n' | run_installer "$space_dir" --uninstall > "$TEST_BASE/uninstall.log" 2>&1
    assert_eq "uninstall without restore removes the statusLine key" "false" \
        "$(jq -r 'has("statusLine")' "$settings")"
    assert_eq "uninstall preserves unrelated settings" "true" \
        "$(jq -r '.includeCoAuthoredBy' "$settings")"

    # xpg_echo interprets backslashes in JSON escapes for the quoted command.
    config_dir="$TEST_BASE/restore apostrophe's"
    settings="$config_dir/settings.json"
    manifest="$config_dir/.cortado-backup/manifest.json"
    INSTALLER_XPG_ECHO=true install_minimal "$config_dir"
    mkdir "$config_dir/cortado/tests" || exit 1
    jq '.statusLine.padding = 7' "$settings" > "$TEST_BASE/settings.json" || exit 1
    mv "$TEST_BASE/settings.json" "$settings" || exit 1
    original_statusline=$(jq -ce '.statusLine' "$settings") || exit 1

    INSTALLER_XPG_ECHO=true install_minimal "$config_dir"
    if jq -es --argjson original "$original_statusline" --arg dir "$config_dir/cortado" '
        length == 1 and (.[0] | type == "object" and .settings_statusline == $original
            and any(.files[]; .type == "directory" and .original == $dir))
    ' "$manifest" >/dev/null; then
        pass "xpg_echo reinstall backs up the apostrophe path and complete statusLine"
    else
        fail "xpg_echo reinstall backs up the apostrophe path and complete statusLine"
    fi

    if ! printf '1\nn\n' | INSTALLER_XPG_ECHO=true run_installer "$config_dir" --uninstall > "$TEST_BASE/uninstall.log" 2>&1; then
        fail "xpg_echo uninstall completes with restore"
        cat "$TEST_BASE/uninstall.log"
    fi
    if [ -x "$config_dir/cortado/cortado.sh" ]; then
        pass "xpg_echo uninstall restores the executable"
    else
        fail "xpg_echo uninstall restores the executable"
    fi
    assert_eq "xpg_echo uninstall restores the complete statusLine" "$original_statusline" \
        "$(jq -c '.statusLine' "$settings")"
    assert_statusline_runs "xpg_echo restored statusline renders through sh" "$settings"
fi

if section_is publish; then

    # The saved command must trigger a backup even without old runtime files.
    config_dir="$TEST_BASE/settings only \$CORTADO_PATH_TEST"
    settings="$config_dir/settings.json"
    manifest="$config_dir/.cortado-backup/manifest.json"
    mkdir -p "$config_dir" || exit 1
    # shellcheck disable=SC2016 # $path is a jq variable.
    jq -n --arg path "$config_dir/my statusline's.sh" '
        {statusLine: {type: "command", command: ($path | @sh), padding: 11},
         includeCoAuthoredBy: false}
    ' > "$settings" || exit 1
    original_statusline=$(jq -ce '.statusLine' "$settings") || exit 1

    install_minimal "$config_dir"
    if jq -es --argjson original "$original_statusline" '
        length == 1 and (.[0] | type == "object" and .settings_statusline == $original)
    ' "$manifest" >/dev/null; then
        pass "settings-only install backs up the complete quoted statusLine"
    else
        fail "settings-only install backs up the complete quoted statusLine"
    fi
    assert_eq "settings-only install preserves unrelated settings" "false" \
        "$(jq -r '.includeCoAuthoredBy' "$settings")"
    assert_statusline_runs 'updated settings render through sh with a literal $ in the path' "$settings"

    # The line of a copy that is no longer there is Cortado's, not an earlier one.
    config_dir="$TEST_BASE/own line only"
    mkdir "$config_dir" || exit 1
    jq -n --arg path "$config_dir/cortado/cortado.sh" '{statusLine: {type: "command", command: ($path | @sh)}}' \
        > "$config_dir/settings.json" || exit 1
    install_minimal "$config_dir"
    assert_rc "Cortado's own line with nothing behind it makes no restore point" 1 test -e "$config_dir/.cortado-backup"
    assert_not_contains "Cortado's own line is not said to be backed up" 'backed up' "$(cat "$TEST_BASE/install.log")"

    # GNU syntax first: GNU stat -f succeeds (it reports the filesystem), so a BSD-first
    # fallback would never run there. BSD stat rejects -c and falls through.
    file_mode() {
        stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
    }

    config_dir="$TEST_BASE/group-write-umask"
    mkdir -p "$config_dir" && chmod 755 "$config_dir" || exit 1
    if (umask 002; LC_ALL=en_US.UTF-8 install_minimal "$config_dir"); then
        pass 'minimal install passes the UTF-8 sample under umask 002'
    else
        fail 'minimal install passes the UTF-8 sample under umask 002'
    fi
    assert_eq 'the generated config is owner-only under umask 002' '600' "$(file_mode "$config_dir/cortado/cortado.conf")"
    # shellcheck disable=SC2016 # $path is a jq variable.
    assert_eq 'umask 002 publishes the managed command' \
        "$(jq -nr --arg path "$(cd "$config_dir/cortado" 2>/dev/null && pwd -P)/cortado.sh" '$path | @sh')" \
        "$(jq -r '.statusLine.command' "$config_dir/settings.json" 2>/dev/null)"
    assert_statusline_runs 'the generated config renders through the command saved under umask 002' \
        "$config_dir/settings.json"
    assert_eq 'umask 002 keeps the existing config parent mode' 755 "$(file_mode "$config_dir")"
    for path in "$config_dir/cortado" "$config_dir/cortado/modules" "$config_dir/cortado/lib" \
        "$config_dir/cortado/cortado.sh" "$config_dir/cortado/VERSION" \
        "$config_dir/cortado/modules/"*.sh "$config_dir/cortado/lib/"*.sh; do
        mode=$(file_mode "$path")
        if [ -n "$mode" ] && (( (8#$mode & 8#022) == 0 )); then
            pass "umask 002 publishes ${path#"$config_dir"/} without group or other write ($mode)"
        else
            fail "umask 002 publishes ${path#"$config_dir"/} without group or other write ($mode)"
        fi
    done

    # Disable the only listed module to trigger the installer's manual test hint.
    config_dir="$TEST_BASE/manual hint's"
    mkdir -p "$config_dir" || exit 1
    printf '%s\n' 'MODULE_ORDER="model"' 'MODULE_MODEL="false"' > "$config_dir/cortado.conf" || exit 1
    chmod 600 "$config_dir/cortado.conf" || exit 1
    if run_installer "$config_dir" --minimal > "$TEST_BASE/install.log" 2>&1; then
        fail "empty statusline triggers the manual test hint"
    else
        hint=$(sed -n 's/^i Try running manually: //p' "$TEST_BASE/install.log")
        render_dir=$(mktemp -d "$TEST_BASE/render.XXXXXX") || exit 1
        if output=$(CLAUDE_CONFIG_DIR="$render_dir" CACHE_DIR="$render_dir/cortado-cache" \
            TERMINAL_WIDTH=200 /bin/sh -c "$hint" 2>"$render_dir/stderr") &&
            [[ "$output" == *"🤖 Test"* || "$output" == *"MODEL: Test"* ]]; then
            pass "manual test hint renders the sample through sh"
        else
            fail "manual test hint renders the sample through sh"
            printf '    hint: %s\n    stdout: %s\n' "$hint" "$output"
            cat "$render_dir/stderr"
        fi
    fi
fi

section_results
