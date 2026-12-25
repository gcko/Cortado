#!/bin/bash
# ABOUTME: The installer's own libraries, lib/install-*.sh: install.sh stops before it
# ABOUTME: changes anything when one is missing or broken, loads them all before it
# ABOUTME: starts, and each one's functions work when called directly.
# ABOUTME: Run with: /bin/bash tests/test_install_libs.sh

umask 022
export LC_ALL=C
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/assert.sh
. "$REPO_ROOT/tests/lib/assert.sh" indented

TEST_BASE=$(mktemp -d) || exit 1
trap 'rm -rf "$TEST_BASE"' EXIT
TEST_BASE=$(cd "$TEST_BASE" && pwd -P) || exit 1

INSTALL_LIBS="install-command.sh install-migration.sh install-statusline.sh install-update.sh"

# copy_tree <dir>: the files the installer runs from.
copy_tree() {
    mkdir -p "$1" &&
        cp -R "$REPO_ROOT/cortado.sh" "$REPO_ROOT/cortado.conf" "$REPO_ROOT/install.sh" \
            "$REPO_ROOT/VERSION" "$REPO_ROOT/lib" "$REPO_ROOT/modules" "$1/"
}

# snapshot <dir>: every path below it with its mode, and each file's checksum or link target.
snapshot() {
    find "$1" -print | sort | while IFS= read -r path; do
        mode=$(ls -ld "$path")
        if [ -L "$path" ]; then
            printf '%s %s -> %s\n' "${mode%% *}" "$path" "$(readlink "$path")"
        elif [ -f "$path" ]; then
            printf '%s %s %s\n' "${mode%% *}" "$path" "$(cksum < "$path")"
        else
            printf '%s %s\n' "${mode%% *}" "$path"
        fi
    done
}

mkdir "$TEST_BASE/bin" || exit 1
cat > "$TEST_BASE/bin/curl" <<'STUB'
#!/bin/bash
echo call >> "$CURL_CALLS"
exit 7
STUB
chmod +x "$TEST_BASE/bin/curl"
export CURL_CALLS="$TEST_BASE/curl-calls"
: > "$CURL_CALLS"
export PATH="$TEST_BASE/bin:$PATH"

# ==============================================================================
echo "=== a missing or broken library stops install.sh before it changes anything ==="
assert_eq 'this suite covers every installer library' "$INSTALL_LIBS" \
    "$(cd "$REPO_ROOT/lib" && echo install-*.sh)"

# A user with an installed copy, a cortado command and a Barista config to migrate.
home="$TEST_BASE/guard/home"
cfg="$home/.claude"
mkdir -p "$cfg" "$home/.local/bin" || exit 1
copy_tree "$cfg/cortado" || exit 1
ln -s "$cfg/cortado/cortado.sh" "$home/.local/bin/cortado"
printf '%s\n' "{\"statusLine\": {\"type\": \"command\", \"command\": \"'$cfg/cortado/cortado.sh'\"}}" > "$cfg/settings.json"
printf '%s\n' 'SEPARATOR=" ~~ "' > "$cfg/barista.conf"

tree="$TEST_BASE/guard/source"
copy_tree "$tree" || exit 1
before=$(snapshot "$home")

# assert_stops <what> <library> <args...>: install.sh in $tree prints its one message, exits 1.
assert_stops() {
    local what="$1" lib="$2" out status
    shift 2
    out=$(printf '1\ny\n' | HOME="$home" CLAUDE_CONFIG_DIR="$cfg" /bin/bash "$tree/install.sh" "$@" 2>&1)
    status=$?
    assert_eq "${1:-no option} with $lib $what exits 1" 1 "$status"
    assert_contains "${1:-no option} with $lib $what says which file" \
        "Cortado installer: cannot load $tree/lib/$lib. Run install.sh from a complete Cortado checkout or release." "$out"
}

for lib in $INSTALL_LIBS; do
    mv "$tree/lib/$lib" "$TEST_BASE/aside" || exit 1
    for option in --defaults --uninstall --update --version; do
        assert_stops missing "$lib" "$option"
    done
    assert_stops missing "$lib"
    assert_contains "sourcing install.sh with $lib missing returns 1" "after rc=1" \
        "$(CLAUDE_CONFIG_DIR="$cfg" /bin/bash -c '. "$1"; echo "after rc=$?"' _ "$tree/install.sh" 2>&1)"
    # Cut off inside a function, as an interrupted copy leaves it.
    { cat "$TEST_BASE/aside"; printf '%s\n' 'cut_off() {'; } > "$tree/lib/$lib"
    assert_stops 'cut off' "$lib" --defaults
    assert_stops 'cut off' "$lib" --uninstall
    mv "$TEST_BASE/aside" "$tree/lib/$lib" || exit 1
done
assert_eq 'an installer without a library changes nothing' "$before" "$(snapshot "$home")"
assert_empty 'an installer without a library makes no request' "$(cat "$CURL_CALLS")"

# ==============================================================================
echo "=== every library is loaded before the installer starts ==="
# An update replaces the installer's files while it runs, so nothing may be
# loaded later: every check from here on runs with lib/ gone.
home="$TEST_BASE/pieces/home"
cfg="$home/.claude"
mkdir -p "$cfg" || exit 1
export HOME="$home" CLAUDE_CONFIG_DIR="$cfg"
# shellcheck source=install.sh
. "$tree/install.sh" || exit 1
mv "$tree/lib" "$tree/lib.gone" || exit 1
setup_colors

echo "--- lib/install-migration.sh"
assert_empty 'nothing to migrate prints nothing' "$(migrate_legacy_user_config 2>&1)"
printf '%s\n' 'SEPARATOR=" ~~ "' > "$cfg/barista.conf"
chmod 640 "$cfg/barista.conf"
assert_eq 'the migration prints the new config' "$cfg/cortado.conf" "$(migrate_legacy_user_config 2>&1)"
assert_eq 'the migration copies the settings' "$(cat "$cfg/barista.conf")" "$(cat "$cfg/cortado.conf")"
assert_eq 'the migration keeps the permissions' 640 "$(cortado_file_mode "$cfg/cortado.conf")"
printf '%s\n' 'SEPARATOR=" | "' > "$cfg/cortado.conf"
assert_empty 'an existing cortado.conf is not migrated over' "$(migrate_legacy_user_config 2>&1)"
assert_eq 'an existing cortado.conf is kept' 'SEPARATOR=" | "' "$(cat "$cfg/cortado.conf")"

echo "--- lib/install-statusline.sh"
assert_eq 'no statusline is detected before there is one' none "$(detect_existing_statusline)"
printf '%s\n' '{"model": "opus", "statusLine": {"type": "command", "command": "my-own-line"}}' > "$SETTINGS_FILE"
original=$(jq -S . "$SETTINGS_FILE")
assert_eq 'an existing statusline is detected with its command' "detected my-own-line " \
    "$(detect_existing_statusline | tr '\n' ' ' | sed 's/ $//')"
mkdir -p "$BACKUP_DIR/snapshot" || exit 1
out=$(backup_existing_statusline "$BACKUP_DIR/snapshot")
assert_contains 'the backup says what it saved' "Backed up statusLine config from settings.json" "$out"
mv "$BACKUP_DIR/snapshot/manifest.json" "$BACKUP_MANIFEST" || exit 1
assert_contains 'writing the statusLine says so' "Updated settings.json" "$(write_statusline_settings "'$cfg/cortado/cortado.sh'")"
assert_eq 'the statusLine written runs Cortado' "'$cfg/cortado/cortado.sh'" "$(jq -r .statusLine.command "$SETTINGS_FILE")"
out=$(restore_from_backup cortado)
assert_contains 'restoring says it is done' "Restore complete!" "$out"
assert_eq 'restoring puts settings.json back' "$original" "$(jq -S . "$SETTINGS_FILE")"
remove_cortado_statusline other 'not printed' > "$TEST_BASE/out"
assert_contains "someone else's statusLine is left with a reason" "Left statusLine in settings.json as it is" \
    "$(cat "$TEST_BASE/out")"
assert_eq "someone else's statusLine is unchanged" "$original" "$(jq -S . "$SETTINGS_FILE")"

echo "--- lib/install-command.sh"
command_link="$home/.local/bin/cortado"
_cortado_command_target || exit 1
target="$REPLY"
assert_eq 'the command runs the installed copy' "$cfg/cortado/cortado.sh" "$target"
assert_contains 'creating the command says so' "Created the cortado command: $command_link" "$(install_cortado_command "$target")"
assert_eq 'the command is a link to the installed copy' "$target" "$(readlink "$command_link")"
assert_contains 'removing the command says so' "Removed the cortado command: $command_link" "$(remove_cortado_command)"
assert_rc 'the command is gone' 1 test -L "$command_link"
printf '%s\n' 'my own cortado' > "$command_link"
assert_contains 'another cortado is not replaced' "it was not made by this installer" "$(install_cortado_command "$target")"
assert_contains 'another cortado is not removed' "it was not made by this installer" "$(remove_cortado_command)"
assert_eq 'another cortado is unchanged' 'my own cortado' "$(cat "$command_link")"

echo "--- lib/install-update.sh"
version=$(tr -d '[:space:]' < "$tree/VERSION")
assert_eq 'the installed version is read from VERSION' "$version" "$(get_local_version)"
check_for_updates
assert_eq 'a failed release lookup is not reported as current' 2 "$?"
# shellcheck disable=SC2329 # Replaces the lookup check_for_updates calls.
check_remote_version() { REMOTE_TAG="$fake_tag"; REMOTE_VERSION="${fake_tag#v}"; }
fake_tag=v99.0.0
assert_rc 'a newer release is an update' 0 check_for_updates
fake_tag="v$version"
assert_rc 'the same release is not an update' 1 check_for_updates
SCRIPT_DIR="$TEST_BASE/Cellar/cortado/9.9.9/libexec"
assert_contains 'a Homebrew copy is not updated here' "Use: brew upgrade cortado" "$(do_update)"
SCRIPT_DIR="$tree"

# A refresh stages and swaps the runtime with the libraries already loaded.
printf '%s\n' "{\"statusLine\": {\"type\": \"command\", \"command\": \"'$cfg/cortado/cortado.sh'\"}}" > "$SETTINGS_FILE"
mkdir -p "$cfg/cortado" || exit 1
printf '0.0.1\n' > "$cfg/cortado/VERSION"
printf '%s\n' '# kept' > "$cfg/cortado/cortado.conf"
mv "$tree/lib.gone" "$TEST_BASE/lib" || exit 1
release="$TEST_BASE/release"
copy_tree "$release" || exit 1
# Not in $( ): an update ends by restoring this shell's EXIT trap, and a subshell would run it.
_refresh_managed_runtime "v$version" "$release" > "$TEST_BASE/out"
assert_contains 'a refresh says so' "Refreshed the installed Cortado runtime at $cfg/cortado" "$(cat "$TEST_BASE/out")"
assert_empty 'a refresh installs every library the release has' "$(diff -rq "$release/lib" "$cfg/cortado/lib" 2>&1)"
assert_eq 'a refresh keeps the config' '# kept' "$(cat "$cfg/cortado/cortado.conf")"
assert_empty 'a refresh leaves no lock or staging behind' "$(find "$cfg" -name '.cortado-[upr]*')"

printf '\nResults: %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
