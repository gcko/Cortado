#!/bin/bash
# ABOUTME: The installer end to end, run only as a user runs it: install.sh --defaults,
# ABOUTME: a render through the statusLine it wrote, an update to a fake release and an
# ABOUTME: uninstall, all in a sandbox HOME. Also an upgrade from the newest published
# ABOUTME: release, read from its Git tag. Only curl is replaced; no network.
# ABOUTME: Run with: /bin/bash tests/test_install_e2e.sh

umask 022
export LC_ALL=C
# A caller's GIT_DIR or the like (a hook, rebase -x) would send the fixture's
# commits into the caller's repository.
unset ${!GIT_@}
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/assert.sh
. "$REPO_ROOT/tests/lib/assert.sh" indented

TEST_BASE=$(mktemp -d) || exit 1
trap 'rm -rf "$TEST_BASE"' EXIT
TEST_BASE=$(cd "$TEST_BASE" && pwd -P) || exit 1

OLD_VERSION=$(tr -d '[:space:]' < "$REPO_ROOT/VERSION") || exit 1
NEW_VERSION=99.0.0
API=https://api.github.com/repos/gcko/Cortado/releases/latest
DOWNLOAD=https://github.com/gcko/Cortado/releases/download/v$NEW_VERSION
ARCHIVE=Cortado-source.zip
MARKER=lib/zz-release-marker.sh

# copy_tree <dir>: the files of this working tree that a release ships and runs.
copy_tree() {
    mkdir -p "$1" &&
        cp -R "$REPO_ROOT/cortado.sh" "$REPO_ROOT/cortado.conf" "$REPO_ROOT/install.sh" \
            "$REPO_ROOT/VERSION" "$REPO_ROOT/lib" "$REPO_ROOT/modules" "$1/"
}

# --- the fake release: this tree as $NEW_VERSION. Every shipped file differs from
# this tree's, so an update that leaves old code behind shows. ----------------
release="$TEST_BASE/release"
package="$TEST_BASE/package"
copy_tree "$package" || exit 1
mkdir "$release" || exit 1
package_git() {
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$package" \
        -c user.name=Fixture -c user.email=fixture@example.invalid \
        -c commit.gpgsign=false -c core.hooksPath=/dev/null \
        -c core.excludesFile=/dev/null "$@"
}
# A user's clone is taken at this version, before the release exists.
clone="$TEST_BASE/clone"
package_git init -q --template= &&
    package_git add -A &&
    package_git commit -qm installed &&
    package_git tag "v$OLD_VERSION" &&
    package_git clone -q "$package" "$clone" || exit 1
for part in "$package/cortado.sh" "$package/install.sh" "$package"/lib/*.sh "$package"/modules/*.sh; do
    printf '\n# release %s\n' "$NEW_VERSION" >> "$part"
done
printf '%s\n' "$NEW_VERSION" > "$package/VERSION"
printf '# only in release %s\n' "$NEW_VERSION" > "$package/$MARKER"
package_git add -A &&
    package_git commit -qm release &&
    package_git tag "v$NEW_VERSION" &&
    package_git archive --format=zip --prefix="Cortado-$NEW_VERSION/" -o "$release/good.zip" HEAD || exit 1
if command -v sha256sum >/dev/null 2>&1; then
    digest=$(sha256sum < "$release/good.zip")
else
    digest=$(shasum -a 256 < "$release/good.zip")
fi
printf '%s  %s\n' "${digest%% *}" "$ARCHIVE" > "$release/good.sums"
printf '%064d  %s\n' 0 "$ARCHIVE" > "$release/wrong.sums"

# --- the sandbox PATH: a curl that serves the release, the jq under test, and
# the system directories. A user's own cortado or config is nowhere on it.
shim="$TEST_BASE/bin"
mkdir "$shim" || exit 1
jq_bin=$(command -v jq) || { echo "jq missing from PATH" >&2; exit 1; }
ln -s "$jq_bin" "$shim/jq"
cat > "$shim/curl" <<'STUB'
#!/bin/bash
url="" output=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        https://*|http://*) url="$1" ;;
        -o) output="$2"; shift ;;
    esac
    shift
done
printf '%s\n' "$url" >> "$REQUEST_LOG"
# An update that restarts itself forever stops being answered, so the run fails
# instead of hanging. One sandbox user makes far fewer requests than this.
[ "$(grep -c . "$REQUEST_LOG")" -le 40 ] || exit 7
case "$url" in
    "$API") printf '{"tag_name":"v%s"}\n200\n' "$(cat "$LATEST")" ;;
    "$DOWNLOAD/SHA256SUMS") cat "$SUMS" > "$output" ;;
    "$DOWNLOAD/$ARCHIVE") cat "$ZIP" > "$output" ;;
    *) exit 7 ;;
esac
STUB
chmod +x "$shim/curl"

# new_user <name> <config dir below HOME>: a fresh sandbox user and source tree.
new_user() {
    user="$TEST_BASE/$1"
    home="$user/home"
    cfg="$home/$2"
    source_dir="$user/Cortado"
    project="$home/sample-project"
    request_log="$user/requests"
    mkdir -p "$home" "$project" "$user/tmp" || exit 1
    copy_tree "$source_dir" || exit 1
    : > "$request_log"
    printf '%s\n' "$OLD_VERSION" > "$user/latest"
    sums="$release/good.sums"
}

# as_user <command...>: run it with only the sandbox user's environment.
as_user() {
    (cd "$user" && env -i HOME="$home" CLAUDE_CONFIG_DIR="$cfg" CACHE_DIR="$cfg/cortado-cache" \
        TMPDIR="$user/tmp" PATH="$shim:/usr/bin:/bin:/usr/sbin:/sbin" LC_ALL=C \
        REQUEST_LOG="$request_log" LATEST="$user/latest" API="$API" DOWNLOAD="$DOWNLOAD" \
        ARCHIVE="$ARCHIVE" SUMS="$sums" ZIP="$release/good.zip" GIT_CONFIG_NOSYSTEM=1 "$@" 2>&1)
}

# run <command...>: as_user, keeping its output and status. A prompt that is
# not expected reads end of file.
run() {
    out=$(as_user "$@" < /dev/null)
    status=$?
}

# render: what Claude Code does, the configured command run by a shell with the
# session payload on stdin.
render() {
    local command payload
    command=$(jq -r '.statusLine.command // empty' "$cfg/settings.json")
    payload=$(jq -nc --arg dir "$project" '{workspace: {current_dir: $dir}, model: {display_name: "Fixture Model"},
        context_window: {context_window_size: 200000, current_usage: {input_tokens: 50000}}}')
    line=$(printf '%s' "$payload" | as_user /bin/sh -c "$command")
    status=$?
}

assert_line() {
    render
    assert_eq "$1: the statusLine command exits 0" 0 "$status"
    assert_contains "$1: it shows the directory" sample-project "$line"
    assert_contains "$1: it shows the model" "Fixture Model" "$line"
    assert_contains "$1: it shows the context used" "25%" "$line"
    assert_not_contains "$1: no config is refused or partly read" "Config " "$line"
}

# Every request the installer and the statusline made was one the release answers.
assert_only_release_requests() {
    assert_empty "$1: no request leaves the fake release" \
        "$(grep -vxF -e "$API" -e "$DOWNLOAD/SHA256SUMS" -e "$DOWNLOAD/$ARCHIVE" "$request_log")"
}

# listing <dir>: the names in a directory on one line, without Cortado's cache.
listing() {
    local entry
    for entry in "$1"/* "$1"/.[!.]* "$1"/..?*; do
        [ -e "$entry" ] || [ -L "$entry" ] || continue
        [ "${entry##*/}" = cortado-cache ] || printf '%s ' "${entry##*/}"
    done
}

# fingerprint <dir>...: every path below them with its mode, and each file's
# checksum or link target. The render cache is not the installer's to keep.
fingerprint() {
    find "$@" \( -name cortado-cache -prune \) -o -print | sort | while IFS= read -r path; do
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

# The installed (or source) tree at $2 holds the release's code, file for file.
assert_release_code() {
    local part
    assert_empty "$1" "$(for part in cortado.sh install.sh VERSION lib modules; do
        diff -rq "$package/$part" "$2/$part" 2>&1
    done)"
}

version_of() {
    tr -d '[:space:]' < "$1/VERSION" 2>/dev/null
}

managed_command() {
    jq -r '.statusLine.command // empty' "$cfg/settings.json"
}

# ==============================================================================
echo "=== an existing user: install, update, uninstall with restore ==="
new_user existing .claude
mkdir -p "$cfg/cortado-modules" "$cfg/cortado" || exit 1
cat > "$cfg/settings.json" <<'JSON'
{"model": "opus", "permissions": {"allow": ["Bash(ls:*)"]},
 "statusLine": {"type": "command", "command": "~/.claude/cortado.sh", "padding": 1}}
JSON
# An older, hand-made install: a single file and a directory with the user's notes.
printf '%s\n' '#!/bin/sh' 'echo older single file' > "$cfg/cortado.sh"
printf '%s\n' '#!/bin/sh' 'echo older directory' > "$cfg/cortado/cortado.sh"
printf '%s\n' 'my notes' > "$cfg/cortado/notes"
chmod +x "$cfg/cortado.sh" "$cfg/cortado/cortado.sh"
older=$(fingerprint "$cfg/cortado.sh" "$cfg/cortado")
printf '%s\n' 'SEPARATOR=" ~~ "' > "$cfg/cortado.conf"
printf '%s\n' '# my module' > "$cfg/cortado-modules/mine.sh"
jq -S . "$cfg/settings.json" > "$user/settings.before"
cp "$cfg/cortado.conf" "$user/user.conf"

run "$source_dir/install.sh" --defaults
assert_eq '--defaults exits 0' 0 "$status"
assert_contains '--defaults says it installed' "Installation Complete!" "$out"
assert_contains '--defaults asks for the latest release first' "$API" "$(cat "$request_log")"
assert_eq '--defaults installs this VERSION' "$OLD_VERSION" "$(version_of "$cfg/cortado")"
assert_contains 'settings.json runs the installed copy' "$cfg/cortado/cortado.sh" "$(managed_command)"
assert_eq '--defaults keeps the other settings' "$(jq -S 'del(.statusLine)' "$user/settings.before")" \
    "$(jq -S 'del(.statusLine)' "$cfg/settings.json")"
assert_eq '--defaults creates the cortado command' "$cfg/cortado/cortado.sh" "$(readlink "$home/.local/bin/cortado")"
assert_eq "--defaults leaves the user's own config alone" "$(cat "$user/user.conf")" "$(cat "$cfg/cortado.conf")"
assert_line 'after the install'
assert_contains "after the install: the user's own config applies" " ~~ " "$line"

run /usr/bin/env PATH="$home/.local/bin:$shim:/usr/bin:/bin" cortado doctor
assert_eq 'cortado doctor passes on the installed copy' 0 "$status"
assert_contains 'cortado doctor says the statusLine runs this copy' "statusLine: runs this copy" "$out"
assert_contains 'cortado doctor draws a sample line' "render: this copy draws a sample statusline" "$out"
run "$home/.local/bin/cortado" config --show
assert_eq 'cortado config --show exits 0' 0 "$status"
assert_contains "cortado config --show reads the user's config file" "Config file: $cfg/cortado.conf" "$out"
assert_contains "cortado config --show shows the user's setting" 'SEPARATOR=" ~~ "' "$out"

# --- a reinstall that fails changes nothing ----------------------------------
copy_tree "$user/broken" || exit 1
printf '%s\n' '#!/bin/bash' 'exit 3' > "$user/broken/cortado.sh"
before=$(fingerprint "$home")
run "$user/broken/install.sh" --defaults
assert_eq 'a failing install exits 1' 1 "$status"
assert_contains 'a failing install says settings are untouched' "Installation aborted. Settings not modified." "$out"
assert_eq 'a failing install changes nothing, the restore point included' "$before" "$(fingerprint "$home")"
assert_empty 'a failing install leaves no temporary files' "$(listing "$user/tmp")"

# A setting the user adds to the installed config must come through the update.
printf '%s\n' '# kept by the user' >> "$cfg/cortado/cortado.conf"
cp "$cfg/cortado/cortado.conf" "$user/installed.conf"

# --- an update whose archive does not match its checksum changes nothing ------
printf '%s\n' "$NEW_VERSION" > "$user/latest"
sums="$release/wrong.sums"
before=$(fingerprint "$home" "$source_dir")
beside=$(listing "$user")
run "$source_dir/install.sh" --update
assert_eq 'a wrong checksum: --update exits 1' 1 "$status"
assert_contains 'a wrong checksum: --update says so' "Checksum mismatch" "$out"
assert_contains 'a wrong checksum: the archive was downloaded' "$DOWNLOAD/$ARCHIVE" "$(cat "$request_log")"
assert_eq 'a wrong checksum: nothing on disk changes' "$before" "$(fingerprint "$home" "$source_dir")"
assert_empty 'a wrong checksum: no temporary files stay' "$(listing "$user/tmp")"
assert_eq 'a wrong checksum: nothing is left beside the source' "$beside" "$(listing "$user")"

# --- a good update ------------------------------------------------------------
sums="$release/good.sums"
run "$source_dir/install.sh" --update
assert_eq '--update exits 0' 0 "$status"
assert_contains '--update names the new version' "Updated to version $NEW_VERSION" "$out"
assert_eq '--update updates the installed copy' "$NEW_VERSION" "$(version_of "$cfg/cortado")"
assert_eq '--update updates the source tree' "$NEW_VERSION" "$(version_of "$source_dir")"
assert_eq '--update leaves no backup beside the source' "$beside" "$(listing "$user")"
assert_eq "--update installs the release's new file" "$(cat "$package/$MARKER")" "$(cat "$cfg/cortado/$MARKER" 2>/dev/null)"
assert_contains '--version reports the new version' "v$NEW_VERSION" \
    "$(as_user "$cfg/cortado/install.sh" --version </dev/null)"
assert_eq '--update keeps the installed config' "$(cat "$user/installed.conf")" "$(cat "$cfg/cortado/cortado.conf")"
assert_eq "--update keeps the user's own config" "$(cat "$user/user.conf")" "$(cat "$cfg/cortado.conf")"
assert_eq "--update keeps the user's module" '# my module' "$(cat "$cfg/cortado-modules/mine.sh")"
assert_eq '--update keeps the other settings' "$(jq -S 'del(.statusLine)' "$user/settings.before")" \
    "$(jq -S 'del(.statusLine)' "$cfg/settings.json")"
assert_release_code '--update leaves no old code in the installed copy' "$cfg/cortado"
assert_release_code '--update leaves no old code in the source tree' "$source_dir"
assert_line 'after the update'
assert_contains "after the update: the user's own config applies" " ~~ " "$line"

# --- uninstall: restore the previous statusline, remove the backup ------------
out=$(printf '1\ny\n' | as_user "$source_dir/install.sh" --uninstall)
status=$?
assert_eq '--uninstall exits 0' 0 "$status"
assert_contains '--uninstall says it finished' "Uninstall complete!" "$out"
assert_eq '--uninstall puts settings.json back as it was' "$(cat "$user/settings.before")" \
    "$(jq -S . "$cfg/settings.json")"
assert_eq '--uninstall leaves only what the user had' \
    "cortado cortado-modules cortado.conf cortado.sh settings.json " "$(listing "$cfg")"
assert_eq '--uninstall restores the older install, file for file' "$older" \
    "$(fingerprint "$cfg/cortado.sh" "$cfg/cortado")"
assert_eq "--uninstall keeps the user's own config" "$(cat "$user/user.conf")" "$(cat "$cfg/cortado.conf")"
assert_eq "--uninstall keeps the user's module" '# my module' "$(cat "$cfg/cortado-modules/mine.sh")"
assert_empty '--uninstall removes the cortado command' "$(listing "$home/.local/bin")"
assert_empty 'no temporary files stay' "$(listing "$user/tmp")"
assert_only_release_requests 'existing user'

# ==============================================================================
echo "=== a new user, a config dir with a space: cortado update and uninstall ==="
new_user fresh "claude config"

run "$source_dir/install.sh" --defaults
assert_eq 'new user: --defaults exits 0' 0 "$status"
assert_eq 'new user: settings.json holds only the statusLine' statusLine \
    "$(jq -r 'keys | join(" ")' "$cfg/settings.json")"
assert_line 'new user'

printf '%s\n' "$NEW_VERSION" > "$user/latest"
run "$home/.local/bin/cortado" update
assert_eq 'cortado update exits 0' 0 "$status"
assert_contains 'cortado update names the new version' "Updated to version $NEW_VERSION" "$out"
assert_eq 'cortado update updates the installed copy' "$NEW_VERSION" "$(version_of "$cfg/cortado")"
assert_eq "cortado update installs the release's new file" "$(cat "$package/$MARKER")" \
    "$(cat "$cfg/cortado/$MARKER" 2>/dev/null)"
assert_eq 'cortado update leaves the source tree alone' "$OLD_VERSION" "$(version_of "$source_dir")"
assert_eq 'cortado update leaves nothing beside the runtime' "cortado settings.json " "$(listing "$cfg")"
assert_release_code 'cortado update leaves no old code' "$cfg/cortado"
assert_line 'after cortado update'

run "$home/.local/bin/cortado" uninstall
assert_eq 'cortado uninstall exits 0' 0 "$status"
assert_eq 'cortado uninstall leaves only settings.json' "settings.json " "$(listing "$cfg")"
assert_eq 'cortado uninstall removes the statusLine' '{}' "$(jq -c . "$cfg/settings.json")"
assert_empty 'cortado uninstall removes the cortado command' "$(listing "$home/.local/bin")"
assert_empty 'new user: no temporary files stay' "$(listing "$user/tmp")"
assert_only_release_requests 'new user'

# ==============================================================================
echo "=== a user who installed from a git clone: --update checks out the release ==="
new_user cloned .claude
source_dir="$clone"

run "$source_dir/install.sh" --defaults
assert_eq 'clone: --defaults exits 0' 0 "$status"
printf '%s\n' "$NEW_VERSION" > "$user/latest"
run "$source_dir/install.sh" --update
assert_eq 'clone: --update exits 0' 0 "$status"
assert_contains 'clone: --update checks out the release tag' "Checking out release v$NEW_VERSION" "$out"
assert_release_code 'clone: the checkout holds the release' "$source_dir"
assert_release_code 'clone: the installed copy holds the release' "$cfg/cortado"
assert_line 'clone: after the update'
assert_only_release_requests 'clone'

# ==============================================================================
echo "=== reinstalls and updates: uninstall still restores what was there before Cortado ==="
# older_install: a user's settings.json (as jq writes it, so a restore can be
# compared byte for byte) and a hand-made statusline, in the current config dir.
older_install() {
    mkdir -p "$cfg/cortado" || exit 1
    jq -n '{model: "opus", statusLine: {type: "command", command: "~/.claude/cortado.sh", padding: 1},
        permissions: {allow: ["Bash(ls:*)"]}}' > "$cfg/settings.json"
    printf '%s\n' '#!/bin/sh' 'echo older single file' > "$cfg/cortado.sh"
    printf '%s\n' '#!/bin/sh' 'echo older directory' > "$cfg/cortado/cortado.sh"
    printf '%s\n' 'my notes' > "$cfg/cortado/notes"
    chmod +x "$cfg/cortado.sh" "$cfg/cortado/cortado.sh"
    keep_settings
    older=$(fingerprint "$cfg/cortado.sh" "$cfg/cortado")
}

# keep_settings: remember settings.json as what an uninstall must bring back.
keep_settings() { cp "$cfg/settings.json" "$user/settings.before" || exit 1; }

# uninstall_as <answers>: the installed copy's own uninstall.
uninstall_as() {
    out=$(printf '%b' "$1" | as_user "$home/.local/bin/cortado" uninstall)
    status=$?
}

assert_settings_restored() {
    assert_rc "$1: settings.json is back byte for byte" 0 cmp "$user/settings.before" "$cfg/settings.json"
}

# try_uninstall <label>: uninstall with restore from here, check that the older
# install is back, then return to the installed state for the next step.
try_uninstall() {
    cp -pR "$home" "$user/home.kept" || exit 1
    uninstall_as '1\ny\n'
    assert_eq "$1: uninstall exits 0" 0 "$status"
    assert_contains "$1: uninstall offers the restore" "1) Restore previous statusline from backup" "$out"
    assert_settings_restored "$1"
    assert_eq "$1: the older files are back, file for file" "$older" "$(fingerprint "$cfg/cortado.sh" "$cfg/cortado")"
    assert_eq "$1: nothing else is left" "cortado cortado.sh settings.json " "$(listing "$cfg")"
    rm -rf "$home" && mv "$user/home.kept" "$home" || exit 1
}

new_user again .claude
older_install
run "$source_dir/install.sh" --defaults
try_uninstall 'installed once'
# What the user changed in the installed copy: a shipped module, and new files.
printf '%s\n' '# my edit' >> "$cfg/cortado/modules/git.sh"
printf '%s\n' '# my module' > "$cfg/cortado/modules/mine.sh"
printf '%s\n' '# my library' > "$cfg/cortado/lib/mine.sh"
printf '%s\n' 'my notes' > "$cfg/cortado/notes"
cp -R "$cfg/cortado" "$user/replaced" || exit 1
first_snapshot=$(ls -d "$cfg"/.cortado-backup/snapshot.*)
point=$(fingerprint "$cfg/.cortado-backup/manifest.json" "$first_snapshot")
run "$source_dir/install.sh" --defaults
assert_eq 'the second install exits 0' 0 "$status"
assert_eq 'the second install leaves the restore point as it was' "$point" \
    "$(fingerprint "$cfg/.cortado-backup/manifest.json" "$first_snapshot")"
snapshot=$(find "$cfg/.cortado-backup" -name 'snapshot.*' ! -path "$first_snapshot")
assert_empty 'the second install keeps every file of the copy it replaces' \
    "$(diff -r "$user/replaced" "$snapshot/cortado" 2>&1)"
assert_contains 'the second install says where that copy is' "is in ${snapshot:-nowhere}" "$out"
assert_contains 'the second install says the earlier statusline is still saved' \
    "Your earlier statusline is still backed up." "$out"
assert_not_contains 'the second install does not claim a new backup' "Your previous statusline was backed up" "$out"
assert_not_contains 'the second install does not say it backs up this copy' "will be backed up" "$out"
try_uninstall 'installed twice'
run "$source_dir/install.sh" --minimal
printf '%s\n' "$NEW_VERSION" > "$user/latest"
run "$home/.local/bin/cortado" update
assert_eq 'cortado update after three installs updates the copy' "$NEW_VERSION" "$(version_of "$cfg/cortado")"
try_uninstall 'after cortado update'
run "$source_dir/install.sh" --update
assert_eq '--update after three installs updates the source' "$NEW_VERSION" "$(version_of "$source_dir")"
run "$source_dir/install.sh" --defaults
assert_eq 'an install after the updates exits 0' 0 "$status"
try_uninstall 'installed again after the updates'

# Uninstalling with the backup kept, changing the older files, then installing
# again: the newest version of them is what the next uninstall brings back.
uninstall_as '1\nn\n'
printf '%s\n' 'newer notes' > "$cfg/cortado/notes"
older=$(fingerprint "$cfg/cortado.sh" "$cfg/cortado")
run "$source_dir/install.sh" --defaults
try_uninstall 'older files changed between an uninstall and an install'
assert_file_contains 'the older notes are still in the backup folder' 'my notes' \
    "$(grep -rlx 'my notes' "$cfg/.cortado-backup" | head -1)"
assert_empty 'reinstalls: no temporary files stay' "$(listing "$user/tmp")"

# ==============================================================================
echo "=== a statusline set since installing becomes the one to restore ==="
new_user newer .claude
older_install
run "$source_dir/install.sh" --defaults
printf '%s\n' '# my edit' >> "$cfg/cortado/cortado.conf"
jq '.statusLine = {type: "command", command: "echo NEWER", padding: 2}' "$cfg/settings.json" > "$user/new.json" &&
    mv "$user/new.json" "$cfg/settings.json"
keep_settings
run "$source_dir/install.sh" --defaults
assert_eq 'a newer line: the reinstall exits 0' 0 "$status"
assert_line 'a newer line: after the reinstall'
assert_contains 'a newer line: the reinstall says it was backed up' "Your previous statusline was backed up." "$out"
run "$source_dir/install.sh" --defaults
archived=$(ls "$cfg"/.cortado-backup/snapshot.*/earlier-manifest.json 2>/dev/null)
# shellcheck disable=SC2088 # The tilde is part of the command text.
assert_eq 'a newer line: the older one stays on disk' '~/.claude/cortado.sh' \
    "$(jq -r .settings_statusline.command "$archived" 2>/dev/null)"
assert_eq "a newer line: the older one's files are where its record says" $'my notes\necho older single file' \
    "$(jq -r '.files[] | .backup' "$archived" 2>/dev/null | while IFS= read -r path; do
        if [ -d "$path" ]; then cat "$path/notes"; else tail -1 "$path"; fi
    done)"
assert_contains 'the settings edited in the replaced copy are still on disk' cortado.conf \
    "$(grep -rlx '# my edit' "$cfg/.cortado-backup")"
uninstall_as '1\nn\n'
assert_settings_restored 'a newer line'
assert_eq 'a newer line: uninstall leaves no Cortado behind' "settings.json .cortado-backup " "$(listing "$cfg")"
assert_rc 'a newer line: the older one is still there after the uninstall' 0 test -f "$archived"

# ==============================================================================
echo "=== the first install found no statusline: a reinstall makes none up ==="
new_user none .claude
mkdir "$cfg" && printf '%s\n' '{}' | jq . > "$cfg/settings.json"
keep_settings
run "$source_dir/install.sh" --defaults
run "$source_dir/install.sh" --defaults
assert_eq 'no earlier line: the reinstall exits 0' 0 "$status"
assert_not_contains 'no earlier line: the reinstall claims no backup' "backed up" "$out"
assert_rc 'no earlier line: the reinstall makes no restore point' 1 test -e "$cfg/.cortado-backup/manifest.json"
cp -pR "$home" "$user/home.kept" || exit 1
uninstall_as ''
assert_eq 'no earlier line: uninstall exits 0' 0 "$status"
assert_not_contains 'no earlier line: uninstall offers no restore' "Options:" "$out"
assert_settings_restored 'no earlier line'
assert_eq 'no earlier line: uninstall keeps the copies unless told otherwise' "settings.json .cortado-backup " "$(listing "$cfg")"
assert_contains 'no earlier line: uninstall says where the copies are' "$cfg/.cortado-backup" "$out"
rm -rf "$home" && mv "$user/home.kept" "$home" || exit 1
uninstall_as 'y\n'
assert_settings_restored 'no earlier line, copies removed'
assert_eq 'no earlier line: uninstall leaves only settings.json when told to' "settings.json " "$(listing "$cfg")"

# ==============================================================================
echo "=== a line of the user's own that calls Cortado ==="
new_user wrapped .claude
older_install
run "$source_dir/install.sh" --defaults
jq --arg c "timeout 5 $cfg/cortado/cortado.sh" '.statusLine.command = $c' "$cfg/settings.json" > "$user/new.json" &&
    mv "$user/new.json" "$cfg/settings.json"
run "$source_dir/install.sh" --defaults
assert_contains 'a line that calls Cortado: it is still on disk after a reinstall' snapshot. \
    "$(grep -rl "timeout 5 $cfg/cortado/cortado.sh" "$cfg/.cortado-backup")"
saved=$(grep -rl "timeout 5 $cfg/cortado/cortado.sh" "$cfg/.cortado-backup" | head -1)
saved="${saved%/manifest.json}"
assert_contains 'a line that calls Cortado: the installer says where' "is in ${saved:-nowhere}" "$out"
try_uninstall 'a line that calls Cortado'

# ==============================================================================
echo "=== a backup that v2.2.0 overwrote: uninstall removes Cortado and says why ==="
# v2.2.0 and older saved Cortado's own line over the restore point on a
# reinstall. Pinned: the newest release is not always one that did.
if git -C "$REPO_ROOT" rev-parse -q --verify 'v2.2.0^{commit}' >/dev/null 2>&1; then
    for had in a-line nothing; do
        new_user "overwritten-$had" .claude
        old_source="$user/published"
        mkdir "$old_source" "$cfg" &&
            git -C "$REPO_ROOT" archive --format=tar v2.2.0 | tar -xf - -C "$old_source" || exit 1
        printf '2.2.0\n' > "$user/latest"
        printf '%s\n' '{"model": "opus"}' | jq . > "$cfg/settings.json"
        keep_settings
        [ "$had" = nothing ] ||
            printf '%s\n' '{"model": "opus", "statusLine": {"type": "command", "command": "MY-ORIGINAL"}}' > "$cfg/settings.json"
        run "$old_source/install.sh" --defaults
        # A file the user added does not make that copy one of their own.
        [ "$had" = a-line ] || : > "$cfg/cortado/README.md"
        run "$old_source/install.sh" --defaults
        assert_contains "overwritten ($had): v2.2.0 saved Cortado's own line" "$cfg/cortado/cortado.sh" \
            "$(jq -r .settings_statusline.command "$cfg/.cortado-backup/manifest.json")"
        printf '%s\n' "$NEW_VERSION" > "$user/latest"
        run "$home/.local/bin/cortado" update
        assert_eq "overwritten ($had): the update installs this tree" "$NEW_VERSION" "$(version_of "$cfg/cortado")"
        if [ "$had" = a-line ]; then
            run "$source_dir/install.sh" --defaults --skip-update-check
            assert_not_contains "overwritten ($had): a reinstall promises no restore" "still backed up" "$out"
        fi
        cp -pR "$home" "$user/home.kept" || exit 1
        for answers in '1\nn\n' '2\n' '1\ny\n'; do
            uninstall_as "$answers"
            what="overwritten ($had, ${answers%%\\*})"
            assert_eq "$what: uninstall exits 0" 0 "$status"
            assert_contains "$what: uninstall says there is no earlier line to restore" "No earlier statusline can be restored" "$out"
            assert_contains "$what: it says a reinstall overwrote one, if there was one" \
                "If you had another one before Cortado, reinstalling an earlier version overwrote it." "$out"
            assert_not_contains "$what: it offers no restore" "Restore previous statusline" "$out"
            assert_not_contains "$what: it claims no restore" "Restored" "$out"
            assert_rc "$what: the installed copy is gone" 1 test -e "$cfg/cortado"
            assert_settings_restored "$what"
            [ "$answers" = '1\ny\n' ] || { rm -rf "$home" && cp -pR "$user/home.kept" "$home"; } || exit 1
        done
        assert_eq "overwritten ($had): the backup goes when told to" "settings.json " "$(listing "$cfg")"
    done
elif [ -n "${CI:-}" ]; then
    fail 'overwritten: v2.2.0 is not in this checkout'
else
    echo "  SKIP: v2.2.0 is not in this checkout (git fetch --tags)"
fi

# ==============================================================================
echo "=== a user on the newest published release: its own updater installs this tree ==="
# The updates above run this tree's installer. A user's update runs the installer
# they already have, and the released ones copy lib/*.sh and nothing below it.
# describe names only tags in this history; a clone may hold unrelated ones.
published=$(git -C "$REPO_ROOT" describe --tags --abbrev=0 --match 'v[0-9]*' HEAD 2>/dev/null)
if [ -n "$published" ]; then
    new_user upgraded .claude
    source_dir="$user/published"
    mkdir "$source_dir" "$cfg" &&
        git -C "$REPO_ROOT" archive --format=tar "$published" | tar -xf - -C "$source_dir" || exit 1
    printf '%s\n' "${published#v}" > "$user/latest"
    printf '%s\n' '{"model": "opus", "statusLine": {"type": "command", "command": "my-own-line"}}' > "$cfg/settings.json"
    jq -S . "$cfg/settings.json" > "$user/settings.before"

    run "$source_dir/install.sh" --defaults
    assert_eq "upgrade: the $published installer exits 0" 0 "$status"
    assert_empty "upgrade: the installed copy is $published's own code" \
        "$(for part in cortado.sh install.sh VERSION lib modules; do
            diff -rq "$source_dir/$part" "$cfg/cortado/$part" 2>&1
        done)"

    printf '%s\n' "$NEW_VERSION" > "$user/latest"
    run "$home/.local/bin/cortado" update
    assert_eq "upgrade: $published's cortado update exits 0" 0 "$status"
    assert_not_contains 'upgrade: the new installer finds its libraries' "cannot load" "$out"
    assert_contains 'upgrade: the new installer finishes the update' "Already up to date ($NEW_VERSION)" "$out"
    assert_release_code 'upgrade: the installed copy holds the whole release' "$cfg/cortado"
    assert_line 'upgrade: after the update'

    run /usr/bin/env PATH="$home/.local/bin:$shim:/usr/bin:/bin" cortado doctor
    assert_eq 'upgrade: cortado doctor exits 0' 0 "$status"
    assert_contains 'upgrade: cortado doctor finds nothing wrong' " checks passed." "$out"

    out=$(printf '1\ny\n' | as_user "$home/.local/bin/cortado" uninstall)
    status=$?
    assert_eq 'upgrade: cortado uninstall exits 0' 0 "$status"
    assert_eq "upgrade: cortado uninstall restores the statusLine from before $published" \
        "$(cat "$user/settings.before")" "$(jq -S . "$cfg/settings.json")"
    assert_eq 'upgrade: cortado uninstall leaves only settings.json' "settings.json " "$(listing "$cfg")"
    assert_empty 'upgrade: cortado uninstall removes the cortado command' "$(listing "$home/.local/bin")"
    assert_empty 'upgrade: no temporary files stay' "$(listing "$user/tmp")"
    assert_only_release_requests 'upgrade'
elif [ -n "${CI:-}" ]; then
    # CI checks out the full history with its tags, so a missing one is a mistake.
    fail 'upgrade: no release tag in this checkout to upgrade from'
else
    echo "  SKIP: no release tag in this checkout to upgrade from (git fetch --tags)"
fi

printf '\nResults: %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
